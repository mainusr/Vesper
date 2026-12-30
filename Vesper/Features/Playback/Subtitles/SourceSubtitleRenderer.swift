import AetherEngine
import CoreGraphics
import CoreText
import Foundation
import SwiftUI
import UIKit

/// Registers embedded MKV font attachments for the active playback session and cleans them up on close.
@MainActor
final class SubtitleFontRegistry {
    private(set) var revision = 0
    private var directory: URL?
    private var registeredURLs: [URL] = []
    private var registeredKeys: Set<String> = []
    /// Case-insensitive family / PostScript name -> registered CoreText font name.
    private var nameMap: [String: String] = [:]

    isolated deinit {
        clear()
    }

    func register(_ attachments: [FontAttachment]) {
        guard !attachments.isEmpty else { return }
        var addedAny = false
        let folder = ensureDirectory()
        for attachment in attachments {
            let key = "\(attachment.filename)|\(attachment.data.count)"
            guard !registeredKeys.contains(key), !attachment.data.isEmpty else { continue }
            registeredKeys.insert(key)

            let safeName = attachment.filename
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "\\", with: "_")
            let fileURL = folder.appendingPathComponent("\(registeredURLs.count)-\(safeName)")
            do {
                try attachment.data.write(to: fileURL, options: .atomic)
            } catch {
                continue
            }

            // Register for this process only; ignore already-registered errors when duplicate fonts appear.
            _ = CTFontManagerRegisterFontsForURL(fileURL as CFURL, .process, nil)
            registeredURLs.append(fileURL)
            indexDescriptors(at: fileURL)
            addedAny = true
        }
        if addedAny { revision += 1 }
    }

    /// Resolves a requested ASS/SRT font name against embedded MKV fonts first, then system fonts.
    func resolvedFontName(for requested: String?) -> String? {
        guard let requested else { return nil }
        let trimmed = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()
        if let mapped = nameMap[lowered] { return mapped }
        // ASS scripts sometimes prefix `@` for vertical CJK variants; strip it for horizontal layout.
        if lowered.hasPrefix("@"), let mapped = nameMap[String(lowered.dropFirst())] { return mapped }
        return trimmed
    }

    func clear() {
        for url in registeredURLs {
            _ = CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
        }
        registeredURLs.removeAll()
        registeredKeys.removeAll()
        nameMap.removeAll()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
            self.directory = nil
        }
    }

    private func ensureDirectory() -> URL {
        if let directory { return directory }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-fonts-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        directory = folder
        return folder
    }

    private func indexDescriptors(at url: URL) {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else {
            return
        }
        for descriptor in descriptors {
            let psName = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String
            let family = CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String
            let display = CTFontDescriptorCopyAttribute(descriptor, kCTFontDisplayNameAttribute) as? String
            let canonical = psName ?? family
            guard let canonical, !canonical.isEmpty else { continue }
            if let family, !family.isEmpty { nameMap[family.lowercased()] = family }
            if let psName, !psName.isEmpty { nameMap[psName.lowercased()] = psName }
            if let display, !display.isEmpty { nameMap[display.lowercased()] = canonical }
        }
    }
}

/// CoreText-backed renderer for ASS/SSA and rich-text source subtitle blocks with true outer strokes,
/// directional drop shadows, opaque boxes, and embedded MKV font support.
enum SourceSubtitleRenderer {
    struct RenderedBlock {
        let image: CGImage
        /// Logical size in points (excluding displayScale).
        let size: CGSize
        /// Inset around text content reserved for stroke/shadow so anchor placement stays accurate.
        let bleed: CGFloat
    }

    /// Renders a single parsed subtitle block into a Retina CGImage.
    static func render(
        block: SourceSubtitleBlock,
        videoSize: CGSize,
        maxWidth: CGFloat,
        displayScale: CGFloat,
        resolveFont: (String?) -> String?
    ) -> RenderedBlock? {
        guard videoSize.width > 0, videoSize.height > 0, maxWidth > 20 else { return nil }
        let playResHeight = max(1, block.playRes.height)
        let resScale = videoSize.height / playResHeight
        // ASS Fontsize measures full em/line height; 0.88 matches libass visual glyph sizing in CoreText.
        let fontScale = resScale * 0.88
        let borderScale: CGFloat = block.scaledBorderAndShadow ? resScale : 1
        let scale = max(1, displayScale)

        let paragraphs = splitParagraphs(block.runs)
        guard !paragraphs.isEmpty else { return nil }

        var maxOutline: CGFloat = 0
        var maxShadow: CGFloat = 0
        var usesOpaqueBox = false
        for run in block.runs {
            if run.borderStyle == 3 { usesOpaqueBox = true }
            maxOutline = max(maxOutline, min(14, run.outline * borderScale))
            maxShadow = max(
                maxShadow,
                min(16, max(abs(run.shadowX), abs(run.shadowY)) * borderScale))
        }

        let boxPadX: CGFloat = usesOpaqueBox ? max(8, maxOutline * 1.4) : 0
        let boxPadY: CGFloat = usesOpaqueBox ? max(4, maxOutline * 0.7) : 0
        let bleed = ceil(maxOutline + maxShadow + max(boxPadX, boxPadY) + 3)
        let wrapWidth = max(24, maxWidth - bleed * 2)

        struct VisualLine {
            let fillLine: CTLine
            let strokeLine: CTLine?
            let shadowLine: CTLine?
            let runs: [SourceSubtitleRun]
            let ascent: CGFloat
            let descent: CGFloat
            let leading: CGFloat
            let width: CGFloat
            let opaqueBoxColor: CGColor?
            let shadowOffset: CGSize
        }

        var visualLines: [VisualLine] = []
        for paragraph in paragraphs {
            guard
                let fillAttr = makeAttributedString(
                    paragraph, mode: .fill, fontScale: fontScale, borderScale: borderScale, resolveFont: resolveFont),
                CFAttributedStringGetLength(fillAttr) > 0
            else { continue }
            let typesetter = CTTypesetterCreateWithAttributedString(fillAttr)
            let totalLength = CFAttributedStringGetLength(fillAttr)

            let hasStroke = paragraph.contains { $0.borderStyle == 1 && $0.outline > 0 && $0.outlineColor.a > 0 }
            let hasShadow = paragraph.contains {
                $0.borderStyle == 1 && ($0.shadowX != 0 || $0.shadowY != 0) && $0.backColor.a > 0
            }
            let strokeAttr = hasStroke
                ? makeAttributedString(
                    paragraph, mode: .stroke, fontScale: fontScale, borderScale: borderScale, resolveFont: resolveFont)
                : nil
            let shadowAttr = hasShadow
                ? makeAttributedString(
                    paragraph, mode: .shadow, fontScale: fontScale, borderScale: borderScale, resolveFont: resolveFont)
                : nil

            let strokeTypesetter = strokeAttr.map { CTTypesetterCreateWithAttributedString($0) }
            let shadowTypesetter = shadowAttr.map { CTTypesetterCreateWithAttributedString($0) }

            let opaqueBoxColor: CGColor? = {
                guard let boxRun = paragraph.first(where: { $0.borderStyle == 3 }) else { return nil }
                if boxRun.outlineColor.a > 0 { return boxRun.outlineColor.cgColor }
                if boxRun.backColor.a > 0 { return boxRun.backColor.cgColor }
                return nil
            }()
            let shadowRun = paragraph.first(where: { $0.shadowX != 0 || $0.shadowY != 0 })
            let shadowOffset = shadowRun.map {
                CGSize(
                    width: min(16, max(-16, $0.shadowX * borderScale)),
                    height: min(16, max(-16, $0.shadowY * borderScale)))
            } ?? .zero

            var start = 0
            while start < totalLength {
                let count = CTTypesetterSuggestLineBreak(typesetter, start, Double(wrapWidth))
                guard count > 0 else { break }
                let range = CFRange(location: start, length: count)
                let fillLine = CTTypesetterCreateLine(typesetter, range)
                let strokeLine = strokeTypesetter.map { CTTypesetterCreateLine($0, range) }
                let shadowLine = shadowTypesetter.map { CTTypesetterCreateLine($0, range) }
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                var leading: CGFloat = 0
                let width = CGFloat(CTLineGetTypographicBounds(fillLine, &ascent, &descent, &leading))
                let lineRuns = sliceRuns(paragraph, utf16Start: start, utf16Length: count)
                visualLines.append(
                    VisualLine(
                        fillLine: fillLine,
                        strokeLine: strokeLine,
                        shadowLine: shadowLine,
                        runs: lineRuns,
                        ascent: ascent,
                        descent: descent,
                        leading: max(leading, (ascent + descent) * 0.12),
                        width: width,
                        opaqueBoxColor: opaqueBoxColor,
                        shadowOffset: shadowOffset
                    ))
                start += count
            }
        }

        guard !visualLines.isEmpty else { return nil }

        let contentWidth = visualLines.map(\.width).max() ?? 0
        let contentHeight = visualLines.enumerated().reduce(CGFloat(0)) { total, entry in
            let lineHeight = entry.element.ascent + entry.element.descent
            let spacing = entry.offset < visualLines.count - 1 ? entry.element.leading : 0
            return total + lineHeight + spacing
        }
        let logicalWidth = ceil(contentWidth + bleed * 2)
        let logicalHeight = ceil(contentHeight + bleed * 2)
        let pixelWidth = max(1, Int((logicalWidth * scale).rounded(.up)))
        let pixelHeight = max(1, Int((logicalHeight * scale).rounded(.up)))

        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.scaleBy(x: scale, y: scale)
        ctx.setShouldAntialias(true)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldSmoothFonts(false)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)

        let column = (block.alignment - 1) % 3  // 0 left, 1 center, 2 right

        // Draw top-to-bottom in CG's bottom-up coordinate system.
        var cursorTop = logicalHeight - bleed
        for (index, line) in visualLines.enumerated() {
            let lineHeight = line.ascent + line.descent
            let x: CGFloat =
                switch column {
                case 0: bleed
                case 2: logicalWidth - bleed - line.width
                default: (logicalWidth - line.width) / 2
                }
            let baseline = cursorTop - line.ascent

            if let boxColor = line.opaqueBoxColor {
                let rect = CGRect(
                    x: x - boxPadX,
                    y: baseline - line.descent - boxPadY,
                    width: line.width + boxPadX * 2,
                    height: lineHeight + boxPadY * 2)
                ctx.saveGState()
                ctx.setFillColor(boxColor)
                let path = CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.restoreGState()
            }

            // Shadow pass behind stroke and fill.
            if let shadowLine = line.shadowLine, line.shadowOffset != .zero {
                ctx.saveGState()
                ctx.textPosition = CGPoint(
                    x: x + line.shadowOffset.width,
                    y: baseline - line.shadowOffset.height)
                CTLineDraw(shadowLine, ctx)
                ctx.restoreGState()
            }

            // Outline + fill pass. A transparency layer with `.copy` prevents semi-transparent fill
            // glyphs from revealing the inner half of the outer stroke.
            if let strokeLine = line.strokeLine {
                ctx.saveGState()
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                ctx.textPosition = CGPoint(x: x, y: baseline)
                CTLineDraw(strokeLine, ctx)
                ctx.setBlendMode(.copy)
                ctx.textPosition = CGPoint(x: x, y: baseline)
                CTLineDraw(line.fillLine, ctx)
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            } else {
                ctx.saveGState()
                ctx.textPosition = CGPoint(x: x, y: baseline)
                CTLineDraw(line.fillLine, ctx)
                ctx.restoreGState()
            }

            drawStrikethrough(
                line.runs, on: line.fillLine, in: ctx, origin: CGPoint(x: x, y: baseline),
                fontScale: fontScale)

            cursorTop -= lineHeight + (index < visualLines.count - 1 ? line.leading : 0)
        }

        guard let image = ctx.makeImage() else { return nil }
        return RenderedBlock(
            image: image,
            size: CGSize(width: logicalWidth, height: logicalHeight),
            bleed: bleed
        )
    }

    // MARK: - CoreText Helpers

    private enum RenderPass {
        case fill
        case stroke
        case shadow
    }

    private static func makeAttributedString(
        _ runs: [SourceSubtitleRun],
        mode: RenderPass,
        fontScale: CGFloat,
        borderScale: CGFloat,
        resolveFont: (String?) -> String?
    ) -> CFAttributedString? {
        guard let attributed = CFAttributedStringCreateMutable(kCFAllocatorDefault, 0) else { return nil }
        CFAttributedStringBeginEditing(attributed)
        for run in runs where !run.text.isEmpty {
            let pointSize = max(10, run.fontSize * fontScale)
            let font = makeFont(for: run, pointSize: pointSize, resolveFont: resolveFont)
            var attributes: [CFString: Any] = [kCTFontAttributeName: font]
            if run.spacing != 0 {
                attributes[kCTKernAttributeName] = run.spacing * fontScale
            }
            if run.isUnderlined, mode == .fill {
                attributes[kCTUnderlineStyleAttributeName] = CTUnderlineStyle.single.rawValue
            }

            switch mode {
            case .fill:
                attributes[kCTForegroundColorAttributeName] = run.primaryColor.cgColor
            case .stroke:
                if run.borderStyle == 1, run.outline > 0, run.outlineColor.a > 0 {
                    let strokePts = min(14, run.outline * borderScale) * 2
                    let strokePercent = (strokePts / pointSize) * 100
                    attributes[kCTStrokeWidthAttributeName] = strokePercent
                    attributes[kCTStrokeColorAttributeName] = run.outlineColor.cgColor
                    attributes[kCTForegroundColorAttributeName] = run.outlineColor.cgColor
                } else {
                    attributes[kCTForegroundColorAttributeName] = CGColor(gray: 0, alpha: 0)
                }
            case .shadow:
                if run.borderStyle == 1, (run.shadowX != 0 || run.shadowY != 0), run.backColor.a > 0 {
                    let color = run.backColor.cgColor
                    attributes[kCTForegroundColorAttributeName] = color
                    if run.outline > 0 {
                        // Negative stroke width draws both fill + outer stroke in the shadow color.
                        let strokePts = min(14, run.outline * borderScale) * 2
                        let strokePercent = -((strokePts / pointSize) * 100)
                        attributes[kCTStrokeWidthAttributeName] = strokePercent
                        attributes[kCTStrokeColorAttributeName] = color
                    }
                } else {
                    attributes[kCTForegroundColorAttributeName] = CGColor(gray: 0, alpha: 0)
                }
            }

            if let piece = CFAttributedStringCreate(
                kCFAllocatorDefault, run.text as CFString, attributes as CFDictionary)
            {
                CFAttributedStringReplaceAttributedString(
                    attributed,
                    CFRange(location: CFAttributedStringGetLength(attributed), length: 0),
                    piece)
            }
        }
        CFAttributedStringEndEditing(attributed)
        return attributed
    }

    private static func makeFont(
        for run: SourceSubtitleRun, pointSize: CGFloat, resolveFont: (String?) -> String?
    ) -> CTFont {
        let base: CTFont
        if let resolved = resolveFont(run.fontName), !resolved.isEmpty {
            let descriptor = CTFontDescriptorCreateWithAttributes(
                [kCTFontFamilyNameAttribute: resolved] as CFDictionary)
            let byFamily = CTFontCreateWithFontDescriptor(descriptor, pointSize, nil)
            let actualFamily = (CTFontCopyFamilyName(byFamily) as String).lowercased()
            let actualPS = (CTFontCopyPostScriptName(byFamily) as String).lowercased()
            let target = resolved.lowercased()
            if actualFamily == target || actualPS == target {
                base = byFamily
            } else {
                let byName = CTFontCreateWithName(resolved as CFString, pointSize, nil)
                let byNamePS = (CTFontCopyPostScriptName(byName) as String).lowercased()
                let byNameFamily = (CTFontCopyFamilyName(byName) as String).lowercased()
                if byNamePS == target || byNameFamily == target {
                    base = byName
                } else {
                    base = UIFont.systemFont(
                        ofSize: pointSize, weight: run.isBold ? .bold : .medium) as CTFont
                }
            }
        } else {
            base = UIFont.systemFont(
                ofSize: pointSize, weight: run.isBold ? .bold : .medium) as CTFont
        }

        var traits: CTFontSymbolicTraits = []
        if run.isBold { traits.insert(.traitBold) }
        if run.isItalic { traits.insert(.traitItalic) }
        guard !traits.isEmpty else { return base }
        if let styled = CTFontCreateCopyWithSymbolicTraits(base, pointSize, nil, traits, traits) {
            return styled
        }
        // Synthetic obliqueness when an embedded font lacks a native italic face.
        if run.isItalic {
            var slant = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
            let boldBase =
                run.isBold
                ? (CTFontCreateCopyWithSymbolicTraits(base, pointSize, nil, .traitBold, .traitBold) ?? base)
                : base
            return CTFontCreateCopyWithAttributes(boldBase, pointSize, &slant, nil)
        }
        return base
    }

    private static func drawStrikethrough(
        _ runs: [SourceSubtitleRun], on line: CTLine, in ctx: CGContext, origin: CGPoint, fontScale: CGFloat
    ) {
        var offset = 0
        for run in runs {
            let length = run.text.utf16.count
            defer { offset += length }
            guard run.isStruckThrough, length > 0 else { continue }
            let startX = CTLineGetOffsetForStringIndex(line, offset, nil)
            let endX = CTLineGetOffsetForStringIndex(line, offset + length, nil)
            let pointSize = max(10, run.fontSize * fontScale)
            ctx.saveGState()
            ctx.setStrokeColor(run.primaryColor.cgColor)
            ctx.setLineWidth(max(1, pointSize * 0.06))
            let y = origin.y + pointSize * 0.28
            ctx.move(to: CGPoint(x: origin.x + startX, y: y))
            ctx.addLine(to: CGPoint(x: origin.x + endX, y: y))
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    private static func splitParagraphs(_ runs: [SourceSubtitleRun]) -> [[SourceSubtitleRun]] {
        var paragraphs: [[SourceSubtitleRun]] = [[]]
        for run in runs {
            let parts = run.text.components(separatedBy: "\n")
            for (index, part) in parts.enumerated() {
                if index > 0 { paragraphs.append([]) }
                if !part.isEmpty {
                    var copy = run
                    copy.text = part
                    paragraphs[paragraphs.count - 1].append(copy)
                }
            }
        }
        return paragraphs.filter { !$0.isEmpty }
    }

    private static func sliceRuns(
        _ runs: [SourceSubtitleRun], utf16Start: Int, utf16Length: Int
    ) -> [SourceSubtitleRun] {
        let sliceEnd = utf16Start + utf16Length
        var cursor = 0
        var result: [SourceSubtitleRun] = []
        for run in runs {
            let len = run.text.utf16.count
            let runStart = cursor
            let runEnd = cursor + len
            cursor = runEnd
            let overlapStart = max(runStart, utf16Start)
            let overlapEnd = min(runEnd, sliceEnd)
            guard overlapEnd > overlapStart else { continue }
            let localStart = run.text.utf16.index(run.text.utf16.startIndex, offsetBy: overlapStart - runStart)
            let localEnd = run.text.utf16.index(run.text.utf16.startIndex, offsetBy: overlapEnd - runStart)
            var piece = run
            piece.text = String(run.text[localStart..<localEnd])
            if !piece.text.isEmpty { result.append(piece) }
        }
        return result
    }
}

/// Renders active ASS/SSA, SRT, WebVTT, mov_text, and DVB Teletext cues using their original source
/// styling and placement while smoothly lifting bottom dialogue clear of player controls.
struct SourceSubtitleOverlay: View {
    let blocks: [SourceSubtitleBlock]
    let videoRect: CGRect
    let containerSize: CGSize
    let subtitleBottom: CGFloat
    let subtitleHorizontalInset: CGFloat
    let subtitleMaxHeight: CGFloat?
    let hidesSubtitles: Bool
    let fontRegistry: SubtitleFontRegistry
    let fontRevision: Int
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let _ = fontRevision
        let bottomBlocks = blocks.filter { !$0.isFixedPlacement }
        let fixedBlocks = blocks.filter(\.isFixedPlacement)
        let videoBottomEdgeGap = max(0, containerSize.height - videoRect.maxY)

        ZStack {
            // Fixed-placement cues (`\pos`, `\move`, top `\an7..9`, middle `\an4..6`) anchor to the video frame.
            ForEach(fixedBlocks) { block in
                let maxWidth = max(
                    80,
                    videoRect.width
                        - (block.marginL + block.marginR) * (videoRect.width / max(1, block.playRes.width)))
                if let rendered = SourceSubtitleRenderer.render(
                    block: block,
                    videoSize: videoRect.size,
                    maxWidth: maxWidth,
                    displayScale: displayScale,
                    resolveFont: fontRegistry.resolvedFontName)
                {
                    let center = fixedCenter(for: block, rendered: rendered)
                    renderedView(block: block, rendered: rendered)
                        .position(x: center.x, y: center.y)
                        .opacity(hidesSubtitles ? 0 : 1)
                }
            }

            // Bottom-aligned dialogue cues (`\an1..3` without `\pos`) glide smoothly above the timeline bar.
            if !bottomBlocks.isEmpty {
                let effectiveBottom: CGFloat = {
                    if subtitleMaxHeight != nil { return subtitleBottom }
                    let firstMarginV = bottomBlocks.first.map {
                        $0.marginV * (videoRect.height / max(1, $0.playRes.height))
                    } ?? 0
                    return max(subtitleBottom, videoBottomEdgeGap + firstMarginV)
                }()
                let availableWidth = max(120, containerSize.width - subtitleHorizontalInset * 2)

                VStack(spacing: 2) {
                    Spacer(minLength: 0)
                    VStack(spacing: 4) {
                        ForEach(bottomBlocks) { block in
                            if let rendered = SourceSubtitleRenderer.render(
                                block: block,
                                videoSize: videoRect.size,
                                maxWidth: availableWidth,
                                displayScale: displayScale,
                                resolveFont: fontRegistry.resolvedFontName)
                            {
                                renderedView(block: block, rendered: rendered)
                                    .frame(
                                        maxWidth: .infinity,
                                        alignment: horizontalAlignment(for: block.alignment))
                            }
                        }
                    }
                    .frame(maxHeight: subtitleMaxHeight, alignment: .bottom)
                    .padding(.horizontal, subtitleHorizontalInset)
                    .padding(.bottom, effectiveBottom)
                    .opacity(hidesSubtitles ? 0 : 1)
                }
                .frame(width: containerSize.width, height: containerSize.height)
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
    }

    @ViewBuilder
    private func renderedView(
        block: SourceSubtitleBlock, rendered: SourceSubtitleRenderer.RenderedBlock
    ) -> some View {
        let scaleX = (block.runs.first?.scaleX ?? 100) / 100
        let scaleY = (block.runs.first?.scaleY ?? 100) / 100
        Image(decorative: rendered.image, scale: displayScale)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: rendered.size.width, maxHeight: rendered.size.height)
            .scaleEffect(x: max(0.25, min(4, scaleX)), y: max(0.25, min(4, scaleY)))
            .rotationEffect(.degrees(-Double(block.rotationZ)))
    }

    private func horizontalAlignment(for alignment: Int) -> Alignment {
        switch (alignment - 1) % 3 {
        case 0: return .leading
        case 2: return .trailing
        default: return .center
        }
    }

    private func fixedCenter(
        for block: SourceSubtitleBlock, rendered: SourceSubtitleRenderer.RenderedBlock
    ) -> CGPoint {
        let column = (block.alignment - 1) % 3  // 0 left, 1 center, 2 right
        let row = (block.alignment - 1) / 3     // 0 bottom, 1 middle, 2 top
        let contentW = max(1, rendered.size.width - rendered.bleed * 2)
        let contentH = max(1, rendered.size.height - rendered.bleed * 2)

        if let position = block.position {
            let anchorX = videoRect.minX + position.x * videoRect.width
            let anchorY = videoRect.minY + position.y * videoRect.height
            let centerX: CGFloat =
                switch column {
                case 0: anchorX + contentW / 2
                case 2: anchorX - contentW / 2
                default: anchorX
                }
            let centerY: CGFloat =
                switch row {
                case 0: anchorY - contentH / 2
                case 2: anchorY + contentH / 2
                default: anchorY
                }
            return CGPoint(x: centerX, y: centerY)
        }

        let scaleX = videoRect.width / max(1, block.playRes.width)
        let scaleY = videoRect.height / max(1, block.playRes.height)
        let marginL = block.marginL * scaleX
        let marginR = block.marginR * scaleX
        let marginV = block.marginV * scaleY

        let centerX: CGFloat =
            switch column {
            case 0: videoRect.minX + marginL + contentW / 2
            case 2: videoRect.maxX - marginR - contentW / 2
            default: videoRect.midX
            }
        let centerY: CGFloat =
            switch row {
            case 0: videoRect.maxY - marginV - contentH / 2
            case 2: videoRect.minY + marginV + contentH / 2
            default: videoRect.midY
            }
        return CGPoint(x: centerX, y: centerY)
    }
}

/// Live Settings preview demonstrating ASS & source subtitle styling (outline, shadow, inline color & italics).
struct SourceSubtitlePreviewBlock: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let block = SourceSubtitleBlock(
            id: "preview",
            layer: 0,
            runs: [
                SourceSubtitleRun(
                    text: "Subtitles ",
                    fontName: nil, fontSize: 18,
                    primaryColor: .white, outlineColor: .black, backColor: .defaultShadow,
                    isBold: true, isItalic: false, isUnderlined: false, isStruckThrough: false,
                    borderStyle: 1, outline: 1.5, shadowX: 1.1, shadowY: 1.1,
                    spacing: 0, scaleX: 100, scaleY: 100),
                SourceSubtitleRun(
                    text: "keep source",
                    fontName: nil, fontSize: 18,
                    primaryColor: ASSColor(r: 255, g: 224, b: 102), outlineColor: .black, backColor: .defaultShadow,
                    isBold: true, isItalic: true, isUnderlined: false, isStruckThrough: false,
                    borderStyle: 1, outline: 1.5, shadowX: 1.1, shadowY: 1.1,
                    spacing: 0, scaleX: 100, scaleY: 100),
                SourceSubtitleRun(
                    text: " styling.",
                    fontName: nil, fontSize: 18,
                    primaryColor: .white, outlineColor: .black, backColor: .defaultShadow,
                    isBold: true, isItalic: false, isUnderlined: false, isStruckThrough: false,
                    borderStyle: 1, outline: 1.5, shadowX: 1.1, shadowY: 1.1,
                    spacing: 0, scaleX: 100, scaleY: 100),
            ],
            alignment: 2,
            position: nil,
            marginL: 8, marginR: 8, marginV: 8,
            playRes: CGSize(width: 384, height: 288),
            scaledBorderAndShadow: true,
            rotationZ: 0)
        if let rendered = SourceSubtitleRenderer.render(
            block: block,
            videoSize: CGSize(width: 384, height: 320),
            maxWidth: 320,
            displayScale: displayScale,
            resolveFont: { $0 })
        {
            Image(decorative: rendered.image, scale: displayScale)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: rendered.size.width, maxHeight: rendered.size.height)
        }
    }
}
