import AetherEngine
import CoreGraphics
import CoreText
import Foundation
import SwiftUI
import UIKit

// MARK: - ASS / SSA Data Model

struct ASSColor: Sendable, Equatable {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let a: CGFloat

    static let white = ASSColor(r: 1, g: 1, b: 1, a: 1)
    static let black = ASSColor(r: 0, g: 0, b: 0, a: 1)
    static let clear = ASSColor(r: 0, g: 0, b: 0, a: 0)

    var cgColor: CGColor {
        CGColor(red: r, green: g, blue: b, alpha: a)
    }

    func withAlpha(_ alpha: CGFloat) -> ASSColor {
        ASSColor(r: r, g: g, b: b, a: min(max(alpha, 0), 1))
    }

    init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    init(subtitleColor: SubtitleColor, alpha: CGFloat = 1) {
        self.r = CGFloat(subtitleColor.r) / 255.0
        self.g = CGFloat(subtitleColor.g) / 255.0
        self.b = CGFloat(subtitleColor.b) / 255.0
        self.a = alpha
    }

    /// Parses ASS style colors (`&HAABBGGRR`, `&HBBGGRR`, or signed/unsigned decimal BGR/ABGR).
    /// In ASS, alpha 0x00 is fully opaque and 0xFF is fully transparent.
    static func parseASS(_ raw: String) -> ASSColor? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let value: UInt32
        var hasAlpha = false
        if trimmed.hasPrefix("&H") || trimmed.hasPrefix("&h") {
            let hex = trimmed.dropFirst(2).trimmingCharacters(in: CharacterSet(charactersIn: "&"))
            guard !hex.isEmpty, let parsed = UInt32(hex, radix: 16) else { return nil }
            value = parsed
            hasAlpha = hex.count > 6
        } else if let signed = Int64(trimmed) {
            value = UInt32(truncatingIfNeeded: signed)
            hasAlpha = (value >> 24) != 0
        } else {
            return nil
        }

        let r = CGFloat(value & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat((value >> 16) & 0xFF) / 255.0
        let assAlpha = hasAlpha ? CGFloat((value >> 24) & 0xFF) / 255.0 : 0.0
        return ASSColor(r: r, g: g, b: b, a: 1.0 - assAlpha)
    }

    /// Parses an ASS override alpha value (`&HAA&`, `AA`, or decimal 0...255) into CG opacity (1 = opaque).
    static func parseASSAlpha(_ raw: String) -> CGFloat? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let byte: UInt32
        if trimmed.hasPrefix("&H") || trimmed.hasPrefix("&h") {
            let hex = trimmed.dropFirst(2).trimmingCharacters(in: CharacterSet(charactersIn: "&"))
            guard !hex.isEmpty, let parsed = UInt32(hex, radix: 16) else { return nil }
            byte = min(parsed, 255)
        } else if let parsed = UInt32(trimmed, radix: 10) {
            byte = min(parsed, 255)
        } else {
            return nil
        }
        return 1.0 - CGFloat(byte) / 255.0
    }
}

struct ASSStyle: Sendable, Equatable {
    var name: String
    var fontName: String
    var fontSize: CGFloat
    var primaryColor: ASSColor
    var outlineColor: ASSColor
    var backColor: ASSColor
    var bold: Bool
    var italic: Bool
    var underline: Bool
    var strikeOut: Bool
    var scaleX: CGFloat
    var scaleY: CGFloat
    var spacing: CGFloat
    /// 1 = outline + drop shadow, 3 = opaque box.
    var borderStyle: Int
    var outline: CGFloat
    var shadow: CGFloat
    /// Numpad alignment (1...9, default 2 = bottom-center).
    var alignment: Int
    var marginL: CGFloat
    var marginR: CGFloat
    var marginV: CGFloat

    static let defaultStyle = ASSStyle(
        name: "Default",
        fontName: "Helvetica Neue",
        fontSize: 20,
        primaryColor: .white,
        outlineColor: .black,
        backColor: ASSColor(r: 0, g: 0, b: 0, a: 0.55),
        bold: false,
        italic: false,
        underline: false,
        strikeOut: false,
        scaleX: 100,
        scaleY: 100,
        spacing: 0,
        borderStyle: 1,
        outline: 1.8,
        shadow: 1.0,
        alignment: 2,
        marginL: 16,
        marginR: 16,
        marginV: 14
    )

    /// Converts legacy SSA v4 alignment values (1,2,3, 5,6,7, 9,10,11) into ASS v4+ numpad alignment (1...9).
    static func numpadAlignment(fromLegacySSA value: Int) -> Int {
        switch value {
        case 1: return 1
        case 2: return 2
        case 3: return 3
        case 5: return 7
        case 6: return 8
        case 7: return 9
        case 9: return 4
        case 10: return 5
        case 11: return 6
        default: return 2
        }
    }
}

struct ASSStyleSheet: Sendable, Equatable {
    let rawHeader: String
    let playRes: CGSize
    let scaledBorderAndShadow: Bool
    private let styles: [String: ASSStyle]
    private let fallbackStyle: ASSStyle

    init(header: String) {
        let cleaned = header.replacingOccurrences(of: "\0", with: "")
        self.rawHeader = cleaned

        var playResX: CGFloat = 384
        var playResY: CGFloat = 288
        var scaledBorder = true
        var parsedStyles: [String: ASSStyle] = [:]
        var firstStyle: ASSStyle?

        enum Section { case none, scriptInfo, stylesV4Plus, stylesV4 }
        var section: Section = .none
        var formatColumns: [String] = []

        for rawLine in cleaned.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix(";") { continue }

            if line.hasPrefix("[") {
                let lower = line.lowercased()
                if lower.hasPrefix("[script info]") {
                    section = .scriptInfo
                } else if lower.hasPrefix("[v4+ styles]") {
                    section = .stylesV4Plus
                    formatColumns = []
                } else if lower.hasPrefix("[v4 styles]") {
                    section = .stylesV4
                    formatColumns = []
                } else {
                    section = .none
                }
                continue
            }

            switch section {
            case .scriptInfo:
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if key == "playresx", let x = Double(value), x > 0, x.isFinite {
                    playResX = CGFloat(x)
                } else if key == "playresy", let y = Double(value), y > 0, y.isFinite {
                    playResY = CGFloat(y)
                } else if key == "scaledborderandshadow" {
                    let lower = value.lowercased()
                    scaledBorder = lower == "yes" || lower == "1" || lower == "true"
                }

            case .stylesV4Plus, .stylesV4:
                let lower = line.lowercased()
                if lower.hasPrefix("format:") {
                    formatColumns = line.dropFirst("format:".count)
                        .split(separator: ",", omittingEmptySubsequences: false)
                        .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                } else if lower.hasPrefix("style:") {
                    let cols = formatColumns.isEmpty
                        ? Self.defaultFormat(isV4Plus: section == .stylesV4Plus)
                        : formatColumns
                    let rawFields = line.dropFirst("style:".count)
                        .split(separator: ",", maxSplits: max(cols.count - 1, 0), omittingEmptySubsequences: false)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                    if let style = Self.parseStyle(
                        columns: cols, fields: rawFields, isV4Plus: section == .stylesV4Plus)
                    {
                        let key = Self.normalizedStyleKey(style.name)
                        parsedStyles[key] = style
                        if style.name.hasPrefix("*") {
                            parsedStyles[Self.normalizedStyleKey(String(style.name.dropFirst()))] = style
                        }
                        if firstStyle == nil { firstStyle = style }
                    }
                }

            case .none:
                break
            }
        }

        self.playRes = CGSize(width: playResX, height: playResY)
        self.scaledBorderAndShadow = scaledBorder
        self.styles = parsedStyles
        self.fallbackStyle = parsedStyles["default"] ?? firstStyle ?? .defaultStyle
    }

    func style(named name: String) -> ASSStyle {
        let key = Self.normalizedStyleKey(name)
        if let exact = styles[key] { return exact }
        if key.hasPrefix("*"), let stripped = styles[String(key.dropFirst())] { return stripped }
        return fallbackStyle
    }

    private static func normalizedStyleKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func defaultFormat(isV4Plus: Bool) -> [String] {
        if isV4Plus {
            return [
                "name", "fontname", "fontsize", "primarycolour", "secondarycolour",
                "outlinecolour", "backcolour", "bold", "italic", "underline", "strikeout",
                "scalex", "scaley", "spacing", "angle", "borderstyle", "outline", "shadow",
                "alignment", "marginl", "marginr", "marginv", "encoding",
            ]
        }
        return [
            "name", "fontname", "fontsize", "primarycolour", "secondarycolour",
            "tertiarycolour", "backcolour", "bold", "italic", "borderstyle", "outline",
            "shadow", "alignment", "marginl", "marginr", "marginv", "alphalevel", "encoding",
        ]
    }

    private static func parseStyle(
        columns: [String], fields: [String], isV4Plus: Bool
    ) -> ASSStyle? {
        guard !fields.isEmpty else { return nil }
        func value(_ col: String) -> String? {
            guard let idx = columns.firstIndex(of: col), idx < fields.count else { return nil }
            return fields[idx]
        }
        func cgFloat(_ col: String, default fallback: CGFloat) -> CGFloat {
            guard let raw = value(col), let d = Double(raw), d.isFinite else { return fallback }
            return CGFloat(d)
        }
        func boolFlag(_ col: String) -> Bool {
            guard let raw = value(col), let i = Int(raw) else { return false }
            return i != 0
        }

        var style = ASSStyle.defaultStyle
        if let name = value("name"), !name.isEmpty { style.name = name }
        if let font = value("fontname"), !font.isEmpty {
            style.fontName = font.hasPrefix("@") ? String(font.dropFirst()) : font
        }
        let size = cgFloat("fontsize", default: style.fontSize)
        if size > 0 { style.fontSize = size }
        if let raw = value("primarycolour"), let c = ASSColor.parseASS(raw) { style.primaryColor = c }
        if let raw = value("outlinecolour") ?? value("tertiarycolour"), let c = ASSColor.parseASS(raw) {
            style.outlineColor = c
        }
        if let raw = value("backcolour"), let c = ASSColor.parseASS(raw) { style.backColor = c }
        style.bold = boolFlag("bold")
        style.italic = boolFlag("italic")
        style.underline = boolFlag("underline")
        style.strikeOut = boolFlag("strikeout")
        style.scaleX = max(10, cgFloat("scalex", default: 100))
        style.scaleY = max(10, cgFloat("scaley", default: 100))
        style.spacing = cgFloat("spacing", default: 0)
        if let raw = value("borderstyle"), let bs = Int(raw) { style.borderStyle = bs }
        style.outline = max(0, cgFloat("outline", default: 2))
        style.shadow = max(0, cgFloat("shadow", default: 2))
        if let raw = value("alignment"), let a = Int(raw) {
            style.alignment = isV4Plus
                ? ((1...9).contains(a) ? a : 2)
                : ASSStyle.numpadAlignment(fromLegacySSA: a)
        }
        style.marginL = max(0, cgFloat("marginl", default: 10))
        style.marginR = max(0, cgFloat("marginr", default: 10))
        style.marginV = max(0, cgFloat("marginv", default: 10))
        return style
    }
}

// MARK: - Embedded MKV Font Registration

struct EmbeddedFontFace: Sendable, Equatable {
    let postScriptName: String
    let familyLower: String
    let displayLower: String
    let isBold: Bool
    let isItalic: Bool
}

@MainActor
final class EmbeddedFontRegistry {
    private var tempDirectory: URL?
    private var registeredURLs: [URL] = []
    private var registeredKeys: Set<String> = []
    private var faces: [EmbeddedFontFace] = []
    var registeredFacesSnapshot: [EmbeddedFontFace] { faces }
    private var fontCache: [FontCacheKey: CTFont] = [:]

    private struct FontCacheKey: Hashable {
        let name: String
        let sizeTenths: Int
        let bold: Bool
        let italic: Bool
    }

    /// Registers any newly arrived MKV font attachments in-process with CoreText.
    /// Returns true if at least one new font was registered.
    @discardableResult
    func register(_ attachments: [FontAttachment]) -> Bool {
        guard !attachments.isEmpty else { return false }
        let dir: URL
        if let existing = tempDirectory {
            dir = existing
        } else {
            let created = FileManager.default.temporaryDirectory
                .appendingPathComponent("vesper-sub-fonts-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: created, withIntermediateDirectories: true)
            tempDirectory = created
            dir = created
        }

        var addedAny = false
        for (index, attachment) in attachments.enumerated() {
            let key = "\(attachment.filename)|\(attachment.data.count)"
            guard !registeredKeys.contains(key), !attachment.data.isEmpty else { continue }
            registeredKeys.insert(key)

            let ext = (attachment.filename as NSString).pathExtension
            let safeExt = ext.isEmpty ? "ttf" : ext
            let fileURL = dir.appendingPathComponent("font_\(registeredURLs.count)_\(index).\(safeExt)")
            do {
                try attachment.data.write(to: fileURL, options: .atomic)
            } catch {
                continue
            }

            CTFontManagerRegisterFontsForURL(fileURL as CFURL, .process, nil)
            registeredURLs.append(fileURL)

            if let descriptors = CTFontManagerCreateFontDescriptorsFromURL(fileURL as CFURL) as? [CTFontDescriptor] {
                for descriptor in descriptors {
                    guard let psName = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String else {
                        continue
                    }
                    let family = (CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String)
                        ?? psName
                    let display = (CTFontDescriptorCopyAttribute(descriptor, kCTFontDisplayNameAttribute) as? String)
                        ?? family
                    let traitsDict = CTFontDescriptorCopyAttribute(descriptor, kCTFontTraitsAttribute) as? [CFString: Any]
                    let symbolicRaw = (traitsDict?[kCTFontSymbolicTrait] as? NSNumber)?.uint32Value ?? 0
                    let symbolic = CTFontSymbolicTraits(rawValue: symbolicRaw)
                    faces.append(EmbeddedFontFace(
                        postScriptName: psName,
                        familyLower: family.lowercased(),
                        displayLower: display.lowercased(),
                        isBold: symbolic.contains(.traitBold),
                        isItalic: symbolic.contains(.traitItalic)
                    ))
                    addedAny = true
                }
            }
        }

        if addedAny { fontCache.removeAll() }
        return addedAny
    }

    func unregisterAll() {
        for url in registeredURLs {
            CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
        }
        registeredURLs.removeAll()
        registeredKeys.removeAll()
        faces.removeAll()
        fontCache.removeAll()
        if let dir = tempDirectory {
            try? FileManager.default.removeItem(at: dir)
            tempDirectory = nil
        }
    }

    func font(named requestedName: String?, size: CGFloat, bold: Bool, italic: Bool) -> CTFont {
        let clampedSize = max(8, size)
        let normalizedName = (requestedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheKey = FontCacheKey(
            name: normalizedName.lowercased(),
            sizeTenths: Int((clampedSize * 10).rounded()),
            bold: bold,
            italic: italic
        )
        if let cached = fontCache[cacheKey] { return cached }

        let resolved = resolveFont(named: normalizedName, size: clampedSize, bold: bold, italic: italic)
        if fontCache.count > 128 { fontCache.removeAll(keepingCapacity: true) }
        fontCache[cacheKey] = resolved
        return resolved
    }

    private func resolveFont(named name: String, size: CGFloat, bold: Bool, italic: Bool) -> CTFont {
        let cleanName = name.hasPrefix("@") ? String(name.dropFirst()) : name
        let lower = cleanName.lowercased()

        // 1. Prefer an embedded MKV font matching display name, family name, or PostScript name.
        if !lower.isEmpty {
            let candidates = faces.filter {
                $0.displayLower == lower || $0.familyLower == lower || $0.postScriptName.lowercased() == lower
            }
            if let best = bestMatchingFace(in: candidates, bold: bold, italic: italic) {
                let base = CTFontCreateWithName(best.postScriptName as CFString, size, nil)
                return applyMissingTraits(to: base, size: size, wantBold: bold, wantItalic: italic,
                                          hasBold: best.isBold, hasItalic: best.isItalic)
            }

            // 2. Try installed iOS / UIKit font by exact name or family name.
            if let uiFont = UIFont(name: cleanName, size: size) {
                return applyTraits(to: uiFont as CTFont, size: size, bold: bold, italic: italic)
            }
            let descriptor = UIFontDescriptor(fontAttributes: [.family: cleanName])
            let matched = CTFontCreateWithFontDescriptor(descriptor as CTFontDescriptor, size, nil)
            let actualFamily = (CTFontCopyFamilyName(matched) as String).lowercased()
            if actualFamily == lower || actualFamily.contains(lower) {
                return applyTraits(to: matched, size: size, bold: bold, italic: italic)
            }
        }

        // 3. Fallback to clean system sans-serif.
        let fallbackWeight: UIFont.Weight = bold ? .bold : .semibold
        let base = UIFont.systemFont(ofSize: size, weight: fallbackWeight) as CTFont
        return applyTraits(to: base, size: size, bold: bold, italic: italic)
    }

    private func bestMatchingFace(in candidates: [EmbeddedFontFace], bold: Bool, italic: Bool) -> EmbeddedFontFace? {
        guard !candidates.isEmpty else { return nil }
        if let exact = candidates.first(where: { $0.isBold == bold && $0.isItalic == italic }) {
            return exact
        }
        if let boldMatch = candidates.first(where: { $0.isBold == bold }) {
            return boldMatch
        }
        return candidates.first
    }

    private func applyMissingTraits(
        to font: CTFont, size: CGFloat, wantBold: Bool, wantItalic: Bool, hasBold: Bool, hasItalic: Bool
    ) -> CTFont {
        var traits: CTFontSymbolicTraits = []
        if wantBold && !hasBold { traits.insert(.traitBold) }
        if wantItalic && !hasItalic { traits.insert(.traitItalic) }
        guard !traits.isEmpty else { return font }
        return CTFontCreateCopyWithSymbolicTraits(font, size, nil, traits, traits) ?? font
    }

    private func applyTraits(to font: CTFont, size: CGFloat, bold: Bool, italic: Bool) -> CTFont {
        var traits: CTFontSymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        guard !traits.isEmpty else { return font }
        return CTFontCreateCopyWithSymbolicTraits(font, size, nil, traits, traits) ?? font
    }
}

// MARK: - Styled Event Model & ASS Event Parser

struct StyledSubtitleRun: Sendable, Equatable {
    let text: String
    let fontName: String?
    let fontSize: CGFloat
    let primaryColor: ASSColor
    let outlineColor: ASSColor
    let backColor: ASSColor
    let bold: Bool
    let italic: Bool
    let underline: Bool
    let strikeOut: Bool
    let spacing: CGFloat
    let outlineWidth: CGFloat
    let shadowDepth: CGFloat
    let borderStyle: Int
}

struct StyledSubtitleEvent: Sendable, Equatable {
    let layer: Int
    let runs: [StyledSubtitleRun]
    /// Numpad alignment (1...9).
    let alignment: Int
    /// Normalized anchor in [0, 1] against `playRes` (top-left origin), if `\pos` / `\move` was set.
    let position: CGPoint?
    let marginL: CGFloat
    let marginR: CGFloat
    let marginV: CGFloat
    let playRes: CGSize
    let scaledBorderAndShadow: Bool
    let isASS: Bool
}

enum ASSEventParser {
    private struct RunState: Equatable {
        var fontName: String?
        var fontSize: CGFloat
        var primaryColor: ASSColor
        var outlineColor: ASSColor
        var backColor: ASSColor
        var bold: Bool
        var italic: Bool
        var underline: Bool
        var strikeOut: Bool
        var spacing: CGFloat
        var outlineWidth: CGFloat
        var shadowDepth: CGFloat
        var borderStyle: Int

        init(style: ASSStyle) {
            self.fontName = style.fontName
            self.fontSize = style.fontSize
            self.primaryColor = style.primaryColor
            self.outlineColor = style.outlineColor
            self.backColor = style.backColor
            self.bold = style.bold
            self.italic = style.italic
            self.underline = style.underline
            self.strikeOut = style.strikeOut
            self.spacing = style.spacing
            self.outlineWidth = style.outline
            self.shadowDepth = style.shadow
            self.borderStyle = style.borderStyle
        }

        func makeRun(_ text: String) -> StyledSubtitleRun {
            StyledSubtitleRun(
                text: text, fontName: fontName, fontSize: fontSize,
                primaryColor: primaryColor, outlineColor: outlineColor, backColor: backColor,
                bold: bold, italic: italic, underline: underline, strikeOut: strikeOut,
                spacing: spacing, outlineWidth: outlineWidth, shadowDepth: shadowDepth,
                borderStyle: borderStyle
            )
        }
    }

    /// Parses one raw ASS cue payload (which may contain multiple newline-separated event lines)
    /// against `styleSheet` into renderable `StyledSubtitleEvent` values.
    static func parse(rawEventText: String, styleSheet: ASSStyleSheet) -> [StyledSubtitleEvent] {
        var output: [StyledSubtitleEvent] = []
        for rawLine in rawEventText.split(separator: "\n", omittingEmptySubsequences: true) {
            if let event = parseSingleLine(String(rawLine), styleSheet: styleSheet) {
                output.append(event)
            }
        }
        return output
    }

    /// Strips ASS event header fields, override blocks, and vector drawings so plain-text fallback
    /// mode never displays raw ASS markup.
    static func plainText(fromRawEventText raw: String) -> String? {
        var lines: [String] = []
        for rawLine in raw.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = String(rawLine)
            if line.hasPrefix("Dialogue: ") { line.removeFirst("Dialogue: ".count) }
            let fields = line.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
            let body: String = (fields.count == 9 && Int(fields[0]) != nil) ? String(fields[8]) : line
            let cleaned = stripASSMarkup(body)
            if !cleaned.isEmpty { lines.append(cleaned) }
        }
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    private static func stripASSMarkup(_ body: String) -> String {
        var out = ""
        out.reserveCapacity(body.count)
        let chars = Array(body)
        var i = 0
        var drawing = false
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count {
                let n = chars[i + 1]
                if n == "N" || n == "n" { if !drawing { out.append("\n") }; i += 2; continue }
                if n == "h" { if !drawing { out.append(" ") }; i += 2; continue }
            }
            if c == "{" {
                var j = i + 1
                var block = ""
                while j < chars.count, chars[j] != "}" { block.append(chars[j]); j += 1 }
                if let pScale = drawingScale(in: block) { drawing = pScale > 0 }
                i = (j < chars.count) ? j + 1 : j
                continue
            }
            if !drawing { out.append(c) }
            i += 1
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseSingleLine(_ rawLine: String, styleSheet: ASSStyleSheet) -> StyledSubtitleEvent? {
        var line = rawLine
        if line.hasPrefix("Dialogue: ") { line.removeFirst("Dialogue: ".count) }

        let fields = line.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
        let layer: Int
        let baseStyle: ASSStyle
        let marginL: CGFloat
        let marginR: CGFloat
        let marginV: CGFloat
        let body: String

        if fields.count == 9, Int(fields[0]) != nil {
            layer = Int(fields[1].trimmingCharacters(in: .whitespaces)) ?? 0
            baseStyle = styleSheet.style(named: String(fields[2]))
            let ml = Double(fields[4].trimmingCharacters(in: .whitespaces)).map { CGFloat($0) } ?? 0
            let mr = Double(fields[5].trimmingCharacters(in: .whitespaces)).map { CGFloat($0) } ?? 0
            let mv = Double(fields[6].trimmingCharacters(in: .whitespaces)).map { CGFloat($0) } ?? 0
            marginL = ml > 0 ? ml : baseStyle.marginL
            marginR = mr > 0 ? mr : baseStyle.marginR
            marginV = mv > 0 ? mv : baseStyle.marginV
            body = String(fields[8])
        } else {
            layer = 0
            baseStyle = styleSheet.style(named: "Default")
            marginL = baseStyle.marginL
            marginR = baseStyle.marginR
            marginV = baseStyle.marginV
            body = line
        }

        var state = RunState(style: baseStyle)
        var alignment = baseStyle.alignment
        var position: CGPoint?
        var drawing = false

        var pieces: [(state: RunState, text: String)] = []
        var buffer = ""
        func flush() {
            guard !buffer.isEmpty else { return }
            if let lastIdx = pieces.indices.last, pieces[lastIdx].state == state {
                pieces[lastIdx].text += buffer
            } else {
                pieces.append((state, buffer))
            }
            buffer = ""
        }

        let chars = Array(body)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count {
                let n = chars[i + 1]
                if n == "N" || n == "n" {
                    if !drawing { buffer.append("\n") }
                    i += 2
                    continue
                }
                if n == "h" {
                    if !drawing { buffer.append("\u{00A0}") }
                    i += 2
                    continue
                }
            }
            if c == "{" {
                var j = i + 1
                var block = ""
                while j < chars.count, chars[j] != "}" {
                    block.append(chars[j])
                    j += 1
                }
                var nextState = state
                applyOverrideBlock(
                    block,
                    to: &nextState,
                    baseStyle: baseStyle,
                    styleSheet: styleSheet,
                    alignment: &alignment,
                    position: &position,
                    drawing: &drawing
                )
                if nextState != state {
                    flush()
                    state = nextState
                }
                i = (j < chars.count) ? j + 1 : j
                continue
            }
            if !drawing { buffer.append(c) }
            i += 1
        }
        flush()

        let runs = pieces.map { $0.state.makeRun($0.text) }
        guard runs.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return nil
        }

        return StyledSubtitleEvent(
            layer: layer,
            runs: runs,
            alignment: alignment,
            position: position,
            marginL: marginL,
            marginR: marginR,
            marginV: marginV,
            playRes: styleSheet.playRes,
            scaledBorderAndShadow: styleSheet.scaledBorderAndShadow,
            isASS: true
        )
    }

    private static func applyOverrideBlock(
        _ block: String,
        to state: inout RunState,
        baseStyle: ASSStyle,
        styleSheet: ASSStyleSheet,
        alignment: inout Int,
        position: inout CGPoint?,
        drawing: inout Bool
    ) {
        for rawTag in splitTags(block) {
            let tag = rawTag.trimmingCharacters(in: .whitespaces)
            guard !tag.isEmpty else { continue }

            // Reset: \r or \rStyleName (must not match \rnd...)
            if tag == "r" || (tag.hasPrefix("r") && !tag.hasPrefix("rnd")) {
                let targetName = String(tag.dropFirst())
                let resetStyle = targetName.isEmpty ? baseStyle : styleSheet.style(named: targetName)
                state = RunState(style: resetStyle)
                continue
            }

            // Drawing mode: \p<n> (must not match \pos or \pbo)
            if tag.hasPrefix("p"), !tag.hasPrefix("pos"), !tag.hasPrefix("pbo") {
                let rest = tag.dropFirst().trimmingCharacters(in: .whitespaces)
                if rest.isEmpty {
                    drawing = false
                } else if let n = Int(rest.prefix(while: { $0.isNumber || $0 == "-" || $0 == "+" })) {
                    drawing = n > 0
                }
                continue
            }

            // Position: \pos(x,y) or \move(x1,y1,x2,y2,...)
            if tag.hasPrefix("pos(") || tag.hasPrefix("move(") {
                if let pt = parsePoint(tag: tag, playRes: styleSheet.playRes) {
                    position = pt
                }
                continue
            }

            // Alignment: \an<1..9> or legacy \a<n>
            if let an = intValue(tag, prefix: "an"), (1...9).contains(an) {
                alignment = an
                continue
            }
            if let a = intValue(tag, prefix: "a") {
                alignment = ASSStyle.numpadAlignment(fromLegacySSA: a)
                continue
            }

            // Font name: \fn<name>
            if tag.hasPrefix("fn") {
                let name = String(tag.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                state.fontName = name.isEmpty ? baseStyle.fontName : name
                continue
            }

            // Font size: \fs<num> (must not match \fscx, \fscy, \fsp)
            if let fs = floatValue(tag, prefix: "fs") {
                state.fontSize = fs > 0 ? fs : baseStyle.fontSize
                continue
            }
            if tag == "fs" {
                state.fontSize = baseStyle.fontSize
                continue
            }

            // Letter spacing: \fsp<num>
            if let fsp = floatValue(tag, prefix: "fsp") {
                state.spacing = fsp
                continue
            }

            // Primary color: \c or \1c
            if tag == "c" || tag == "1c" {
                state.primaryColor = baseStyle.primaryColor
                continue
            }
            if tag.hasPrefix("1c"), let color = ASSColor.parseASS(String(tag.dropFirst(2))) {
                state.primaryColor = color.withAlpha(state.primaryColor.a)
                continue
            }
            if tag.hasPrefix("c"), tag.dropFirst().hasPrefix("&") {
                if let color = ASSColor.parseASS(String(tag.dropFirst())) {
                    state.primaryColor = color.withAlpha(state.primaryColor.a)
                }
                continue
            }

            // Outline color: \3c
            if tag == "3c" {
                state.outlineColor = baseStyle.outlineColor
                continue
            }
            if tag.hasPrefix("3c"), let color = ASSColor.parseASS(String(tag.dropFirst(2))) {
                state.outlineColor = color.withAlpha(state.outlineColor.a)
                continue
            }

            // Shadow / Back color: \4c
            if tag == "4c" {
                state.backColor = baseStyle.backColor
                continue
            }
            if tag.hasPrefix("4c"), let color = ASSColor.parseASS(String(tag.dropFirst(2))) {
                state.backColor = color.withAlpha(state.backColor.a)
                continue
            }

            // Alpha tags: \alpha, \1a, \3a, \4a
            if tag.hasPrefix("alpha") {
                if let alpha = ASSColor.parseASSAlpha(String(tag.dropFirst(5))) {
                    state.primaryColor = state.primaryColor.withAlpha(alpha)
                    state.outlineColor = state.outlineColor.withAlpha(alpha)
                    state.backColor = state.backColor.withAlpha(alpha)
                }
                continue
            }
            if tag.hasPrefix("1a"), let alpha = ASSColor.parseASSAlpha(String(tag.dropFirst(2))) {
                state.primaryColor = state.primaryColor.withAlpha(alpha)
                continue
            }
            if tag.hasPrefix("3a"), let alpha = ASSColor.parseASSAlpha(String(tag.dropFirst(2))) {
                state.outlineColor = state.outlineColor.withAlpha(alpha)
                continue
            }
            if tag.hasPrefix("4a"), let alpha = ASSColor.parseASSAlpha(String(tag.dropFirst(2))) {
                state.backColor = state.backColor.withAlpha(alpha)
                continue
            }

            // Bold, Italic, Underline, Strikeout
            if let b = intValue(tag, prefix: "b") {
                state.bold = b == 1 || b >= 600
                continue
            }
            if let iVal = intValue(tag, prefix: "i") {
                state.italic = iVal != 0
                continue
            }
            if let u = intValue(tag, prefix: "u") {
                state.underline = u != 0
                continue
            }
            if let s = intValue(tag, prefix: "s") {
                state.strikeOut = s != 0
                continue
            }

            // Outline & Shadow
            if let bord = floatValue(tag, prefix: "bord") ?? floatValue(tag, prefix: "xbord") ?? floatValue(tag, prefix: "ybord") {
                state.outlineWidth = max(0, bord)
                continue
            }
            if let shad = floatValue(tag, prefix: "shad") ?? floatValue(tag, prefix: "xshad") ?? floatValue(tag, prefix: "yshad") {
                state.shadowDepth = max(0, abs(shad))
                continue
            }
        }
    }

    private static func splitTags(_ block: String) -> [String] {
        var result: [String] = []
        var current = ""
        var depth = 0
        var insideTag = false
        for ch in block {
            if ch == "\\", depth == 0 {
                if insideTag, !current.isEmpty { result.append(current) }
                current = ""
                insideTag = true
                continue
            }
            if ch == "(" { depth += 1 }
            if ch == ")" { depth = max(0, depth - 1) }
            if insideTag { current.append(ch) }
        }
        if insideTag, !current.isEmpty { result.append(current) }
        return result
    }

    private static func drawingScale(in block: String) -> Int? {
        var result: Int?
        for rawTag in splitTags(block) {
            let tag = rawTag.trimmingCharacters(in: .whitespaces)
            guard tag.hasPrefix("p"), !tag.hasPrefix("pos"), !tag.hasPrefix("pbo") else { continue }
            let rest = tag.dropFirst().trimmingCharacters(in: .whitespaces)
            if rest.isEmpty {
                result = 0
            } else if let n = Int(rest.prefix(while: { $0.isNumber || $0 == "-" || $0 == "+" })) {
                result = max(0, n)
            }
        }
        return result
    }

    private static func intValue(_ tag: String, prefix: String) -> Int? {
        guard tag.hasPrefix(prefix) else { return nil }
        let rest = tag.dropFirst(prefix.count)
        guard !rest.isEmpty, rest.allSatisfy({ $0.isNumber || $0 == "-" }) else { return nil }
        return Int(rest)
    }

    private static func floatValue(_ tag: String, prefix: String) -> CGFloat? {
        guard tag.hasPrefix(prefix) else { return nil }
        let rest = tag.dropFirst(prefix.count)
        guard !rest.isEmpty, let first = rest.first, first.isNumber || first == "-" || first == "." else {
            return nil
        }
        guard let value = Double(rest), value.isFinite else { return nil }
        return CGFloat(value)
    }

    private static func parsePoint(tag: String, playRes: CGSize) -> CGPoint? {
        guard let open = tag.firstIndex(of: "("), let close = tag.lastIndex(of: ")"), open < close,
              playRes.width > 0, playRes.height > 0
        else { return nil }
        let inner = tag[tag.index(after: open)..<close]
        let parts = inner.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 2, let x = parts[0], let y = parts[1], x.isFinite, y.isFinite else {
            return nil
        }
        return CGPoint(x: x / playRes.width, y: y / playRes.height)
    }
}

// MARK: - CoreText Styled Subtitle Overlay

struct StyledSubtitleOverlay: UIViewRepresentable {
    let cues: [SubtitleCue]
    let styleSheet: ASSStyleSheet?
    let fontRegistry: EmbeddedFontRegistry
    let fontGeneration: Int
    let videoAspect: CGFloat
    let fillsScreen: Bool
    let controlsHeight: CGFloat
    let subtitleBottom: CGFloat
    let isExternalDisplay: Bool

    func makeUIView(context: Context) -> StyledSubtitleOverlayView {
        let view = StyledSubtitleOverlayView()
        view.isOpaque = false
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.contentMode = .redraw
        return view
    }

    func updateUIView(_ uiView: StyledSubtitleOverlayView, context: Context) {
        uiView.update(
            cues: cues,
            styleSheet: styleSheet,
            fontRegistry: fontRegistry,
            fontGeneration: fontGeneration,
            videoAspect: videoAspect,
            fillsScreen: fillsScreen,
            controlsHeight: controlsHeight,
            subtitleBottom: subtitleBottom,
            isExternalDisplay: isExternalDisplay
        )
    }
}

final class StyledSubtitleOverlayView: UIView {
    private var cues: [SubtitleCue] = []
    private var styleSheet: ASSStyleSheet?
    private var fontRegistry: EmbeddedFontRegistry?
    private var fontGeneration: Int = 0
    private var videoAspect: CGFloat = 16 / 9
    private var fillsScreen: Bool = false
    private var controlsHeight: CGFloat = 0
    private var subtitleBottom: CGFloat = 28
    private var isExternalDisplay: Bool = false

    private var cachedEvents: [StyledSubtitleEvent] = []
    private var lastCueSignature: [String] = []
    private var lastStyleHeader: String?

    func update(
        cues: [SubtitleCue],
        styleSheet: ASSStyleSheet?,
        fontRegistry: EmbeddedFontRegistry,
        fontGeneration: Int,
        videoAspect: CGFloat,
        fillsScreen: Bool,
        controlsHeight: CGFloat,
        subtitleBottom: CGFloat,
        isExternalDisplay: Bool
    ) {
        let cueSignature = cues.map { "\($0.id)|\($0.startTime)|\($0.text ?? "")" }
        let styleHeader = styleSheet?.rawHeader
        let contentChanged = cueSignature != lastCueSignature || styleHeader != lastStyleHeader
        let visualChanged =
            contentChanged
            || fontGeneration != self.fontGeneration
            || videoAspect != self.videoAspect
            || fillsScreen != self.fillsScreen
            || controlsHeight != self.controlsHeight
            || subtitleBottom != self.subtitleBottom
            || isExternalDisplay != self.isExternalDisplay

        guard visualChanged else { return }

        self.cues = cues
        self.styleSheet = styleSheet
        self.fontRegistry = fontRegistry
        self.fontGeneration = fontGeneration
        self.videoAspect = videoAspect
        self.fillsScreen = fillsScreen
        self.controlsHeight = controlsHeight
        self.subtitleBottom = subtitleBottom
        self.isExternalDisplay = isExternalDisplay

        if contentChanged {
            self.lastCueSignature = cueSignature
            self.lastStyleHeader = styleHeader
            self.cachedEvents = buildEvents(from: cues, styleSheet: styleSheet)
        }

        setNeedsDisplay()
    }

    private func buildEvents(from cues: [SubtitleCue], styleSheet: ASSStyleSheet?) -> [StyledSubtitleEvent] {
        var events: [StyledSubtitleEvent] = []
        for cue in cues {
            switch cue.body {
            case .image:
                continue
            case .text(let text):
                if let styleSheet {
                    events.append(contentsOf: ASSEventParser.parse(rawEventText: text, styleSheet: styleSheet))
                } else {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let run = StyledSubtitleRun(
                        text: trimmed, fontName: nil, fontSize: 22,
                        primaryColor: .white, outlineColor: .black,
                        backColor: ASSColor(r: 0, g: 0, b: 0, a: 0.65),
                        bold: false, italic: false, underline: false, strikeOut: false,
                        spacing: 0, outlineWidth: 1.6, shadowDepth: 1.2, borderStyle: 1
                    )
                    events.append(StyledSubtitleEvent(
                        layer: 0, runs: [run],
                        alignment: cue.placement?.alignment ?? 2,
                        position: cue.placement?.position,
                        marginL: 36, marginR: 36, marginV: 24,
                        playRes: .zero, scaledBorderAndShadow: true, isASS: false
                    ))
                }
            case .richText(let richRuns):
                let styledRuns = richRuns.map { run -> StyledSubtitleRun in
                    let baseSize: CGFloat = 22
                    let size = run.fontSize.map { baseSize * CGFloat($0) / 16.0 } ?? baseSize
                    let color = run.color.map { ASSColor(subtitleColor: $0) } ?? .white
                    return StyledSubtitleRun(
                        text: run.text, fontName: run.fontName, fontSize: size,
                        primaryColor: color, outlineColor: .black,
                        backColor: ASSColor(r: 0, g: 0, b: 0, a: 0.65),
                        bold: run.isBold, italic: run.isItalic,
                        underline: run.isUnderlined, strikeOut: run.isStruckThrough,
                        spacing: 0, outlineWidth: 1.6, shadowDepth: 1.2, borderStyle: 1
                    )
                }
                guard !styledRuns.isEmpty else { continue }
                events.append(StyledSubtitleEvent(
                    layer: 0, runs: styledRuns,
                    alignment: cue.placement?.alignment ?? 2,
                    position: cue.placement?.position,
                    marginL: 36, marginR: 36, marginV: 24,
                    playRes: .zero, scaledBorderAndShadow: true, isASS: false
                ))
            }
        }
        return events.sorted { $0.layer < $1.layer }
    }

    override func draw(_ rect: CGRect) {
        guard !cachedEvents.isEmpty, let ctx = UIGraphicsGetCurrentContext(), let fontRegistry else { return }

        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }

        let videoRect = displayedVideoRect(in: size)
        // Track stacked vertical offsets for non-positioned cues per alignment band (1...9).
        var stackOffsets: [Int: CGFloat] = [:]

        for event in cachedEvents {
            draw(
                event: event,
                in: ctx,
                viewSize: size,
                videoRect: videoRect,
                fontRegistry: fontRegistry,
                stackOffsets: &stackOffsets
            )
        }
    }

    private func displayedVideoRect(in size: CGSize) -> CGRect {
        let ratio = videoAspect > 0 ? videoAspect : 16 / 9
        let scale = fillsScreen
            ? max(size.width / ratio, size.height)
            : min(size.width / ratio, size.height)
        let videoSize = CGSize(width: scale * ratio, height: scale)
        return CGRect(
            x: (size.width - videoSize.width) / 2,
            y: (size.height - videoSize.height) / 2,
            width: videoSize.width,
            height: videoSize.height
        )
    }

    private struct BuiltLine {
        let ctLine: CTLine
        let ascent: CGFloat
        let descent: CGFloat
        let leading: CGFloat
        let width: CGFloat
        let maxOutline: CGFloat
        let maxShadow: CGFloat
        let borderStyle: Int
        let outlineColor: ASSColor
        let backColor: ASSColor
        let runs: [(range: NSRange, run: StyledSubtitleRun, font: CTFont)]

        var height: CGFloat { ascent + descent + leading }
    }

    private func draw(
        event: StyledSubtitleEvent,
        in ctx: CGContext,
        viewSize: CGSize,
        videoRect: CGRect,
        fontRegistry: EmbeddedFontRegistry,
        stackOffsets: inout [Int: CGFloat]
    ) {
        let scaleY: CGFloat
        let scaleX: CGFloat
        let borderScale: CGFloat
        if event.isASS, event.playRes.height > 0, event.playRes.width > 0 {
            scaleY = videoRect.height / event.playRes.height
            scaleX = videoRect.width / event.playRes.width
            borderScale = event.scaledBorderAndShadow ? scaleY : 1.0
        } else {
            let base: CGFloat =
                isExternalDisplay
                ? max(22, viewSize.height * 0.045)
                : (viewSize.height < 260 ? max(11, viewSize.height * 0.085) : 22)
            scaleY = base / 22.0
            scaleX = scaleY
            borderScale = scaleY
        }

        let compactWindow = viewSize.height < 260
        let marginL = event.isASS ? event.marginL * scaleX : (compactWindow ? 12 : 42)
        let marginR = event.isASS ? event.marginR * scaleX : (compactWindow ? 12 : 42)
        let marginV = event.isASS
            ? max(event.marginV * scaleY, subtitleBottom > 28 ? 16 : 12)
            : subtitleBottom

        let maxLineWidth = max(60, videoRect.width - marginL - marginR)

        // Build wrapped CoreText lines preserving per-run font, color, outline, and traits.
        let attributed = buildAttributedString(
            for: event, fontScale: scaleY, fontRegistry: fontRegistry)
        guard attributed.length > 0 else { return }

        let builtLines = layoutLines(
            from: attributed,
            event: event,
            maxWidth: maxLineWidth,
            borderScale: borderScale
        )
        guard !builtLines.isEmpty else { return }

        let lineSpacing: CGFloat = 2
        let blockWidth = builtLines.map(\.width).max() ?? 0
        let blockHeight = builtLines.reduce(0) { $0 + $1.height }
            + lineSpacing * CGFloat(max(0, builtLines.count - 1))

        // Determine block top-left in UIKit coordinates (y grows downward).
        let an = (1...9).contains(event.alignment) ? event.alignment : 2
        let column = (an - 1) % 3   // 0 = left, 1 = center, 2 = right
        let row = (an - 1) / 3      // 0 = bottom, 1 = middle, 2 = top

        let blockOrigin: CGPoint
        if let normPos = event.position {
            let anchorX = videoRect.minX + normPos.x * videoRect.width
            let anchorY = videoRect.minY + normPos.y * videoRect.height
            let x: CGFloat = column == 0 ? anchorX
                : column == 1 ? anchorX - blockWidth / 2
                : anchorX - blockWidth
            let y: CGFloat = row == 0 ? anchorY - blockHeight
                : row == 1 ? anchorY - blockHeight / 2
                : anchorY
            blockOrigin = CGPoint(x: x, y: y)
        } else {
            let x: CGFloat = column == 0 ? videoRect.minX + marginL
                : column == 1 ? videoRect.midX - blockWidth / 2
                : videoRect.maxX - marginR - blockWidth

            let existingStack = stackOffsets[an] ?? 0
            let y: CGFloat
            if row == 0 {
                // Bottom-aligned: stack upward from bottom margin, lifting above player controls when visible.
                let bottomLimit = event.isASS
                    ? max(videoRect.maxY - marginV, viewSize.height - subtitleBottom)
                    : viewSize.height - subtitleBottom
                let baseBottom = min(videoRect.maxY - marginV, bottomLimit)
                let effectiveBottom = controlsHeight > 0
                    ? min(baseBottom, viewSize.height - controlsHeight)
                    : baseBottom
                y = max(8, effectiveBottom - blockHeight - existingStack)
                stackOffsets[an] = existingStack + blockHeight + 6
            } else if row == 2 {
                // Top-aligned: stack downward from top margin.
                y = videoRect.minY + marginV + existingStack
                stackOffsets[an] = existingStack + blockHeight + 6
            } else {
                // Middle-aligned: center vertically, stacking slightly upward.
                y = videoRect.midY - blockHeight / 2 - existingStack
                stackOffsets[an] = existingStack + blockHeight + 6
            }
            blockOrigin = CGPoint(x: x, y: y)
        }

        // Lift any cue that would overlap the bottom player controls instead of hiding it.
        var adjustedOrigin = blockOrigin
        if controlsHeight > 0 {
            let maxBottom = viewSize.height - controlsHeight
            let blockBottom = adjustedOrigin.y + blockHeight
            if blockBottom > maxBottom {
                adjustedOrigin.y = max(8, adjustedOrigin.y - (blockBottom - maxBottom))
            }
        }

        // Render each line using CoreText in flipped (Cartesian) coordinates for CTLineDraw.
        var cursorY = adjustedOrigin.y
        for line in builtLines {
            let lineX: CGFloat = column == 0 ? adjustedOrigin.x
                : column == 1 ? adjustedOrigin.x + (blockWidth - line.width) / 2
                : adjustedOrigin.x + (blockWidth - line.width)
            let baselineY = cursorY + line.ascent

            // 1. Opaque box ONLY when ASS BorderStyle == 3.
            if line.borderStyle == 3, line.backColor.a > 0.01 {
                let padX = max(6, line.maxOutline * 1.5)
                let padY = max(3, line.maxOutline * 0.75)
                let boxRect = CGRect(
                    x: lineX - padX,
                    y: cursorY - padY,
                    width: line.width + padX * 2,
                    height: line.height + padY * 2
                )
                ctx.saveGState()
                ctx.setFillColor(line.backColor.cgColor)
                let path = UIBezierPath(roundedRect: boxRect, cornerRadius: 4)
                ctx.addPath(path.cgPath)
                ctx.fillPath()
                ctx.restoreGState()
            }

            // Flip coordinate system locally for CTLineDraw (which expects y-up).
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.translateBy(x: 0, y: viewSize.height)
            ctx.scaleBy(x: 1, y: -1)
            let cgBaselineY = viewSize.height - baselineY

            // 2. Drop shadow pass (BorderStyle 1 with shadow > 0).
            if line.borderStyle != 3, line.maxShadow > 0.1, line.backColor.a > 0.01 {
                ctx.saveGState()
                let offset = line.maxShadow
                ctx.setShadow(
                    offset: CGSize(width: offset, height: -offset),
                    blur: max(1.0, offset * 0.6),
                    color: line.backColor.cgColor
                )
                if line.maxOutline > 0.1 {
                    ctx.setLineWidth(line.maxOutline * 2)
                    ctx.setLineJoin(.round)
                    ctx.setLineCap(.round)
                    ctx.setStrokeColor(line.outlineColor.cgColor)
                    ctx.setTextDrawingMode(.stroke)
                } else {
                    ctx.setTextDrawingMode(.fill)
                }
                ctx.textPosition = CGPoint(x: lineX, y: cgBaselineY)
                CTLineDraw(line.ctLine, ctx)
                ctx.restoreGState()
            }

            // 3. Crisp outline stroke pass behind fill (BorderStyle 1 with outline > 0).
            if line.borderStyle != 3, line.maxOutline > 0.1, line.outlineColor.a > 0.01 {
                ctx.saveGState()
                ctx.setLineWidth(line.maxOutline * 2)
                ctx.setLineJoin(.round)
                ctx.setLineCap(.round)
                ctx.setStrokeColor(line.outlineColor.cgColor)
                ctx.setTextDrawingMode(.stroke)
                ctx.textPosition = CGPoint(x: lineX, y: cgBaselineY)
                CTLineDraw(line.ctLine, ctx)
                ctx.restoreGState()
            }

            // 4. Foreground fill pass (uses per-run kCTForegroundColorAttributeName).
            ctx.saveGState()
            ctx.setTextDrawingMode(.fill)
            ctx.textPosition = CGPoint(x: lineX, y: cgBaselineY)
            CTLineDraw(line.ctLine, ctx)
            ctx.restoreGState()

            // 5. Strikethrough pass (CoreText has no built-in strikethrough attribute).
            for runInfo in line.runs where runInfo.run.strikeOut && runInfo.range.length > 0 {
                let startX = CTLineGetOffsetForStringIndex(line.ctLine, runInfo.range.location, nil)
                let endX = CTLineGetOffsetForStringIndex(
                    line.ctLine, runInfo.range.location + runInfo.range.length, nil)
                let fontSize = CTFontGetSize(runInfo.font)
                ctx.saveGState()
                ctx.setStrokeColor(runInfo.run.primaryColor.cgColor)
                ctx.setLineWidth(max(1, fontSize * 0.06))
                let strikeY = cgBaselineY + fontSize * 0.28
                ctx.move(to: CGPoint(x: lineX + startX, y: strikeY))
                ctx.addLine(to: CGPoint(x: lineX + endX, y: strikeY))
                ctx.strokePath()
                ctx.restoreGState()
            }

            ctx.restoreGState()
            cursorY += line.height + lineSpacing
        }
    }

    private static let runMetadataKey = NSAttributedString.Key("VesperStyledSubtitleRun")

    private func buildAttributedString(
        for event: StyledSubtitleEvent,
        fontScale: CGFloat,
        fontRegistry: EmbeddedFontRegistry
    ) -> NSMutableAttributedString {
        let attributed = NSMutableAttributedString()
        for run in event.runs {
            guard !run.text.isEmpty else { continue }
            // ASS font sizes in PlayRes are slightly larger than CoreText point metrics; 0.85 matches libass visual height closely.
            let scaledSize = event.isASS ? max(10, run.fontSize * fontScale * 0.85) : max(12, run.fontSize * fontScale)
            let ctFont = fontRegistry.font(
                named: run.fontName, size: scaledSize, bold: run.bold, italic: run.italic)

            var attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): run.primaryColor.cgColor,
                Self.runMetadataKey: run,
            ]
            if run.underline {
                attrs[NSAttributedString.Key(kCTUnderlineStyleAttributeName as String)] =
                    CTUnderlineStyle.single.rawValue
            }
            if run.spacing != 0 {
                attrs[NSAttributedString.Key(kCTKernAttributeName as String)] = run.spacing * fontScale
            }
            attributed.append(NSAttributedString(string: run.text, attributes: attrs))
        }
        return attributed
    }

    private func layoutLines(
        from attributed: NSAttributedString,
        event: StyledSubtitleEvent,
        maxWidth: CGFloat,
        borderScale: CGFloat
    ) -> [BuiltLine] {
        let fullString = attributed.string as NSString
        var results: [BuiltLine] = []

        // Split on explicit newlines first, then soft-wrap each paragraph via CTTypesetter.
        var paragraphStart = 0
        while paragraphStart <= fullString.length {
            let newlineRange = fullString.range(
                of: "\n", options: [],
                range: NSRange(location: paragraphStart, length: fullString.length - paragraphStart))
            let paragraphEnd = newlineRange.location == NSNotFound ? fullString.length : newlineRange.location
            let paragraphRange = NSRange(location: paragraphStart, length: paragraphEnd - paragraphStart)

            if paragraphRange.length > 0 {
                let sub = attributed.attributedSubstring(from: paragraphRange)
                let typesetter = CTTypesetterCreateWithAttributedString(sub)
                var offset = 0
                let length = sub.length
                while offset < length {
                    let suggested = CTTypesetterSuggestLineBreak(typesetter, offset, Double(maxWidth))
                    let count = max(1, suggested)
                    let lineRange = NSRange(location: offset, length: min(count, length - offset))
                    let ctLine = CTTypesetterCreateLine(
                        typesetter, CFRange(location: lineRange.location, length: lineRange.length))
                    results.append(makeBuiltLine(ctLine: ctLine, in: sub, range: lineRange, borderScale: borderScale))
                    offset += lineRange.length
                }
            }

            if newlineRange.location == NSNotFound { break }
            paragraphStart = newlineRange.location + newlineRange.length
        }

        return results
    }

    private func makeBuiltLine(
        ctLine: CTLine, in attributed: NSAttributedString, range: NSRange, borderScale: CGFloat
    ) -> BuiltLine {
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))

        var maxOutline: CGFloat = 0
        var maxShadow: CGFloat = 0
        var borderStyle = 1
        var outlineColor: ASSColor = .black
        var backColor = ASSColor(r: 0, g: 0, b: 0, a: 0.6)
        var runs: [(range: NSRange, run: StyledSubtitleRun, font: CTFont)] = []

        attributed.enumerateAttributes(in: range, options: []) { attrs, subRange, _ in
            guard let run = attrs[Self.runMetadataKey] as? StyledSubtitleRun else { return }
            let scaledOutline = run.outlineWidth * borderScale
            let scaledShadow = run.shadowDepth * borderScale
            if scaledOutline >= maxOutline {
                maxOutline = scaledOutline
                outlineColor = run.outlineColor
            }
            if scaledShadow >= maxShadow {
                maxShadow = scaledShadow
                backColor = run.backColor
            }
            if run.borderStyle == 3 {
                borderStyle = 3
                backColor = run.backColor
            }
            if let uiFont = attrs[NSAttributedString.Key(kCTFontAttributeName as String)] as? UIFont {
                runs.append((range: subRange, run: run, font: uiFont as CTFont))
            }
        }

        return BuiltLine(
            ctLine: ctLine,
            ascent: ascent,
            descent: descent,
            leading: leading,
            width: width,
            maxOutline: maxOutline,
            maxShadow: maxShadow,
            borderStyle: borderStyle,
            outlineColor: outlineColor,
            backColor: backColor,
            runs: runs
        )
    }
}


// MARK: - Thread-Safe Offscreen Styled Renderer for Software PiP

enum StyledSubtitlePiPRenderer {
    private static let runMetadataKey = NSAttributedString.Key("VesperPiPStyledSubtitleRun")

    private struct BuiltLine {
        let ctLine: CTLine
        let ascent: CGFloat
        let descent: CGFloat
        let leading: CGFloat
        let width: CGFloat
        let maxOutline: CGFloat
        let maxShadow: CGFloat
        let borderStyle: Int
        let outlineColor: ASSColor
        let backColor: ASSColor
        let runs: [(range: NSRange, run: StyledSubtitleRun, font: CTFont)]
        var height: CGFloat { ascent + descent + leading }
    }

    /// Renders active text/ASS cues into a transparent RGBA CGImage sized to the video frame so
    /// AetherEngine's built-in PiP frame compositor can cache and composite it natively.
    /// Returns nil when only bitmap `.image` cues are present so the engine's bitmap drawer handles them.
    nonisolated static func renderImage(
        cues: [SubtitleCue],
        styleSheet: ASSStyleSheet?,
        registeredFaces: [EmbeddedFontFace],
        frameWidth: CGFloat,
        frameHeight: CGFloat
    ) -> CGImage? {
        guard frameWidth > 0, frameHeight > 0 else { return nil }
        let events = buildEvents(from: cues, styleSheet: styleSheet)
        guard !events.isEmpty else { return nil }

        guard let ctx = CGContext(
            data: nil,
            width: Int(frameWidth),
            height: Int(frameHeight),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        for cue in cues {
            if case .image(let image) = cue.body {
                let rectTopLeft: CGRect
                if image.canvasSize != .zero, image.canvasSize.width > 0 {
                    let px = image.position.minX * image.canvasSize.width
                    let py = image.position.minY * image.canvasSize.height
                    let scale = frameWidth / image.canvasSize.width
                    let y = frameHeight / 2 + (py - image.canvasSize.height / 2) * scale
                    rectTopLeft = CGRect(
                        x: px * scale, y: y,
                        width: image.position.width * image.canvasSize.width * scale,
                        height: image.position.height * image.canvasSize.height * scale
                    )
                } else {
                    rectTopLeft = CGRect(
                        x: image.position.minX * frameWidth,
                        y: image.position.minY * frameHeight,
                        width: image.position.width * frameWidth,
                        height: image.position.height * frameHeight
                    )
                }
                let cgRect = CGRect(
                    x: rectTopLeft.minX,
                    y: frameHeight - rectTopLeft.maxY,
                    width: rectTopLeft.width,
                    height: rectTopLeft.height
                )
                ctx.draw(image.cgImage, in: cgRect)
            }
        }

        let videoRect = CGRect(x: 0, y: 0, width: frameWidth, height: frameHeight)
        var stackOffsets: [Int: CGFloat] = [:]
        for event in events {
            draw(
                event: event, in: ctx, videoRect: videoRect,
                registeredFaces: registeredFaces, stackOffsets: &stackOffsets
            )
        }
        return ctx.makeImage()
    }

    private nonisolated static func buildEvents(
        from cues: [SubtitleCue], styleSheet: ASSStyleSheet?
    ) -> [StyledSubtitleEvent] {
        var events: [StyledSubtitleEvent] = []
        for cue in cues {
            switch cue.body {
            case .image:
                continue
            case .text(let text):
                if let styleSheet {
                    events.append(contentsOf: ASSEventParser.parse(rawEventText: text, styleSheet: styleSheet))
                } else {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let run = StyledSubtitleRun(
                        text: trimmed, fontName: nil, fontSize: 22,
                        primaryColor: .white, outlineColor: .black,
                        backColor: ASSColor(r: 0, g: 0, b: 0, a: 0.65),
                        bold: false, italic: false, underline: false, strikeOut: false,
                        spacing: 0, outlineWidth: 1.6, shadowDepth: 1.2, borderStyle: 1
                    )
                    events.append(StyledSubtitleEvent(
                        layer: 0, runs: [run],
                        alignment: cue.placement?.alignment ?? 2,
                        position: cue.placement?.position,
                        marginL: 36, marginR: 36, marginV: 24,
                        playRes: .zero, scaledBorderAndShadow: true, isASS: false
                    ))
                }
            case .richText(let richRuns):
                let styledRuns = richRuns.map { run -> StyledSubtitleRun in
                    let baseSize: CGFloat = 22
                    let size = run.fontSize.map { baseSize * CGFloat($0) / 16.0 } ?? baseSize
                    let color = run.color.map { ASSColor(subtitleColor: $0) } ?? .white
                    return StyledSubtitleRun(
                        text: run.text, fontName: run.fontName, fontSize: size,
                        primaryColor: color, outlineColor: .black,
                        backColor: ASSColor(r: 0, g: 0, b: 0, a: 0.65),
                        bold: run.isBold, italic: run.isItalic,
                        underline: run.isUnderlined, strikeOut: run.isStruckThrough,
                        spacing: 0, outlineWidth: 1.6, shadowDepth: 1.2, borderStyle: 1
                    )
                }
                guard !styledRuns.isEmpty else { continue }
                events.append(StyledSubtitleEvent(
                    layer: 0, runs: styledRuns,
                    alignment: cue.placement?.alignment ?? 2,
                    position: cue.placement?.position,
                    marginL: 36, marginR: 36, marginV: 24,
                    playRes: .zero, scaledBorderAndShadow: true, isASS: false
                ))
            }
        }
        return events.sorted { $0.layer < $1.layer }
    }

    private nonisolated static func resolveFont(
        named requestedName: String?, size: CGFloat, bold: Bool, italic: Bool,
        registeredFaces: [EmbeddedFontFace]
    ) -> CTFont {
        let clampedSize = max(12, size)
        let raw = (requestedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = raw.hasPrefix("@") ? String(raw.dropFirst()) : raw
        let lower = cleanName.lowercased()

        if !lower.isEmpty {
            let candidates = registeredFaces.filter {
                $0.displayLower == lower || $0.familyLower == lower || $0.postScriptName.lowercased() == lower
            }
            if let best = candidates.first(where: { $0.isBold == bold && $0.isItalic == italic })
                ?? candidates.first(where: { $0.isBold == bold })
                ?? candidates.first
            {
                let base = CTFontCreateWithName(best.postScriptName as CFString, clampedSize, nil)
                var missing: CTFontSymbolicTraits = []
                if bold && !best.isBold { missing.insert(.traitBold) }
                if italic && !best.isItalic { missing.insert(.traitItalic) }
                return missing.isEmpty
                    ? base
                    : (CTFontCreateCopyWithSymbolicTraits(base, clampedSize, nil, missing, missing) ?? base)
            }

            let descriptor = CTFontDescriptorCreateWithAttributes(
                [kCTFontFamilyNameAttribute: cleanName] as CFDictionary)
            let matched = CTFontCreateWithFontDescriptor(descriptor, clampedSize, nil)
            let actualFamily = (CTFontCopyFamilyName(matched) as String).lowercased()
            if actualFamily == lower || actualFamily.contains(lower) {
                return applyTraits(to: matched, size: clampedSize, bold: bold, italic: italic)
            }
        }

        let fallback = CTFontCreateWithName(
            (bold ? "HelveticaNeue-Bold" : "HelveticaNeue-Medium") as CFString, clampedSize, nil)
        return applyTraits(to: fallback, size: clampedSize, bold: bold, italic: italic)
    }

    private nonisolated static func applyTraits(
        to font: CTFont, size: CGFloat, bold: Bool, italic: Bool
    ) -> CTFont {
        var traits: CTFontSymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        guard !traits.isEmpty else { return font }
        return CTFontCreateCopyWithSymbolicTraits(font, size, nil, traits, traits) ?? font
    }

    private nonisolated static func draw(
        event: StyledSubtitleEvent,
        in ctx: CGContext,
        videoRect: CGRect,
        registeredFaces: [EmbeddedFontFace],
        stackOffsets: inout [Int: CGFloat]
    ) {
        let scaleY: CGFloat
        let scaleX: CGFloat
        let borderScale: CGFloat
        if event.isASS, event.playRes.height > 0, event.playRes.width > 0 {
            scaleY = videoRect.height / event.playRes.height
            scaleX = videoRect.width / event.playRes.width
            borderScale = event.scaledBorderAndShadow ? scaleY : 1.0
        } else {
            let base = max(24, videoRect.height * 0.055)
            scaleY = base / 22.0
            scaleX = scaleY
            borderScale = scaleY
        }

        let marginL = event.isASS ? event.marginL * scaleX : videoRect.width * 0.05
        let marginR = event.isASS ? event.marginR * scaleX : videoRect.width * 0.05
        let marginV = event.isASS
            ? max(event.marginV * scaleY, videoRect.height * 0.03)
            : videoRect.height * 0.06
        let maxLineWidth = max(80, videoRect.width - marginL - marginR)

        let attributed = NSMutableAttributedString()
        for run in event.runs where !run.text.isEmpty {
            let scaledSize = event.isASS
                ? max(14, run.fontSize * scaleY * 0.85)
                : max(16, run.fontSize * scaleY)
            let ctFont = resolveFont(
                named: run.fontName, size: scaledSize, bold: run.bold, italic: run.italic,
                registeredFaces: registeredFaces)
            var attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): run.primaryColor.cgColor,
                Self.runMetadataKey: run,
            ]
            if run.underline {
                attrs[NSAttributedString.Key(kCTUnderlineStyleAttributeName as String)] =
                    CTUnderlineStyle.single.rawValue
            }
            if run.spacing != 0 {
                attrs[NSAttributedString.Key(kCTKernAttributeName as String)] = run.spacing * scaleY
            }
            attributed.append(NSAttributedString(string: run.text, attributes: attrs))
        }
        guard attributed.length > 0 else { return }

        let builtLines = layoutLines(from: attributed, maxWidth: maxLineWidth, borderScale: borderScale)
        guard !builtLines.isEmpty else { return }

        let lineSpacing = max(2, videoRect.height * 0.004)
        let blockWidth = builtLines.map(\.width).max() ?? 0
        let blockHeight = builtLines.reduce(0) { $0 + $1.height }
            + lineSpacing * CGFloat(max(0, builtLines.count - 1))

        let an = (1...9).contains(event.alignment) ? event.alignment : 2
        let column = (an - 1) % 3
        let row = (an - 1) / 3

        let blockOrigin: CGPoint
        if let normPos = event.position {
            let anchorX = normPos.x * videoRect.width
            let anchorY = normPos.y * videoRect.height
            let x: CGFloat = column == 0 ? anchorX
                : column == 1 ? anchorX - blockWidth / 2
                : anchorX - blockWidth
            let y: CGFloat = row == 0 ? anchorY - blockHeight
                : row == 1 ? anchorY - blockHeight / 2
                : anchorY
            blockOrigin = CGPoint(x: x, y: y)
        } else {
            let x: CGFloat = column == 0 ? marginL
                : column == 1 ? videoRect.midX - blockWidth / 2
                : videoRect.maxX - marginR - blockWidth
            let existingStack = stackOffsets[an] ?? 0
            let y: CGFloat
            if row == 0 {
                y = max(8, videoRect.height - marginV - blockHeight - existingStack)
                stackOffsets[an] = existingStack + blockHeight + max(6, videoRect.height * 0.01)
            } else if row == 2 {
                y = marginV + existingStack
                stackOffsets[an] = existingStack + blockHeight + max(6, videoRect.height * 0.01)
            } else {
                y = videoRect.midY - blockHeight / 2 - existingStack
                stackOffsets[an] = existingStack + blockHeight + max(6, videoRect.height * 0.01)
            }
            blockOrigin = CGPoint(x: x, y: y)
        }

        // CGContext is already y-up, so convert top-left UIKit coordinates directly via frameHeight - y.
        var cursorY = blockOrigin.y
        for line in builtLines {
            let lineX: CGFloat = column == 0 ? blockOrigin.x
                : column == 1 ? blockOrigin.x + (blockWidth - line.width) / 2
                : blockOrigin.x + (blockWidth - line.width)
            let baselineY = cursorY + line.ascent
            let cgBaselineY = videoRect.height - baselineY

            if line.borderStyle == 3, line.backColor.a > 0.01 {
                let padX = max(6, line.maxOutline * 1.5)
                let padY = max(3, line.maxOutline * 0.75)
                let cgBoxRect = CGRect(
                    x: lineX - padX,
                    y: videoRect.height - (cursorY + line.height + padY),
                    width: line.width + padX * 2,
                    height: line.height + padY * 2
                )
                ctx.saveGState()
                ctx.setFillColor(line.backColor.cgColor)
                let path = CGPath(roundedRect: cgBoxRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.restoreGState()
            }

            ctx.saveGState()
            ctx.textMatrix = .identity

            if line.borderStyle != 3, line.maxShadow > 0.1, line.backColor.a > 0.01 {
                ctx.saveGState()
                let offset = line.maxShadow
                ctx.setShadow(
                    offset: CGSize(width: offset, height: -offset),
                    blur: max(1.0, offset * 0.6),
                    color: line.backColor.cgColor
                )
                if line.maxOutline > 0.1 {
                    ctx.setLineWidth(line.maxOutline * 2)
                    ctx.setLineJoin(.round)
                    ctx.setLineCap(.round)
                    ctx.setStrokeColor(line.outlineColor.cgColor)
                    ctx.setTextDrawingMode(.stroke)
                } else {
                    ctx.setTextDrawingMode(.fill)
                }
                ctx.textPosition = CGPoint(x: lineX, y: cgBaselineY)
                CTLineDraw(line.ctLine, ctx)
                ctx.restoreGState()
            }

            if line.borderStyle != 3, line.maxOutline > 0.1, line.outlineColor.a > 0.01 {
                ctx.saveGState()
                ctx.setLineWidth(line.maxOutline * 2)
                ctx.setLineJoin(.round)
                ctx.setLineCap(.round)
                ctx.setStrokeColor(line.outlineColor.cgColor)
                ctx.setTextDrawingMode(.stroke)
                ctx.textPosition = CGPoint(x: lineX, y: cgBaselineY)
                CTLineDraw(line.ctLine, ctx)
                ctx.restoreGState()
            }

            ctx.saveGState()
            ctx.setTextDrawingMode(.fill)
            ctx.textPosition = CGPoint(x: lineX, y: cgBaselineY)
            CTLineDraw(line.ctLine, ctx)
            ctx.restoreGState()

            for runInfo in line.runs where runInfo.run.strikeOut && runInfo.range.length > 0 {
                let startX = CTLineGetOffsetForStringIndex(line.ctLine, runInfo.range.location, nil)
                let endX = CTLineGetOffsetForStringIndex(
                    line.ctLine, runInfo.range.location + runInfo.range.length, nil)
                let fontSize = CTFontGetSize(runInfo.font)
                ctx.saveGState()
                ctx.setStrokeColor(runInfo.run.primaryColor.cgColor)
                ctx.setLineWidth(max(1, fontSize * 0.06))
                let strikeY = cgBaselineY + fontSize * 0.28
                ctx.move(to: CGPoint(x: lineX + startX, y: strikeY))
                ctx.addLine(to: CGPoint(x: lineX + endX, y: strikeY))
                ctx.strokePath()
                ctx.restoreGState()
            }

            ctx.restoreGState()
            cursorY += line.height + lineSpacing
        }
    }

    private nonisolated static func layoutLines(
        from attributed: NSAttributedString, maxWidth: CGFloat, borderScale: CGFloat
    ) -> [BuiltLine] {
        let fullString = attributed.string as NSString
        var results: [BuiltLine] = []
        var paragraphStart = 0
        while paragraphStart <= fullString.length {
            let newlineRange = fullString.range(
                of: "\n", options: [],
                range: NSRange(location: paragraphStart, length: fullString.length - paragraphStart))
            let paragraphEnd = newlineRange.location == NSNotFound ? fullString.length : newlineRange.location
            let paragraphRange = NSRange(location: paragraphStart, length: paragraphEnd - paragraphStart)
            if paragraphRange.length > 0 {
                let sub = attributed.attributedSubstring(from: paragraphRange)
                let typesetter = CTTypesetterCreateWithAttributedString(sub)
                var offset = 0
                let length = sub.length
                while offset < length {
                    let suggested = CTTypesetterSuggestLineBreak(typesetter, offset, Double(maxWidth))
                    let count = max(1, suggested)
                    let lineRange = NSRange(location: offset, length: min(count, length - offset))
                    let ctLine = CTTypesetterCreateLine(
                        typesetter, CFRange(location: lineRange.location, length: lineRange.length))
                    results.append(makeBuiltLine(ctLine: ctLine, in: sub, range: lineRange, borderScale: borderScale))
                    offset += lineRange.length
                }
            }
            if newlineRange.location == NSNotFound { break }
            paragraphStart = newlineRange.location + newlineRange.length
        }
        return results
    }

    private nonisolated static func makeBuiltLine(
        ctLine: CTLine, in attributed: NSAttributedString, range: NSRange, borderScale: CGFloat
    ) -> BuiltLine {
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))
        var maxOutline: CGFloat = 0
        var maxShadow: CGFloat = 0
        var borderStyle = 1
        var outlineColor: ASSColor = .black
        var backColor = ASSColor(r: 0, g: 0, b: 0, a: 0.6)
        var runs: [(range: NSRange, run: StyledSubtitleRun, font: CTFont)] = []

        attributed.enumerateAttributes(in: range, options: []) { attrs, subRange, _ in
            guard let run = attrs[Self.runMetadataKey] as? StyledSubtitleRun else { return }
            let scaledOutline = run.outlineWidth * borderScale
            let scaledShadow = run.shadowDepth * borderScale
            if scaledOutline >= maxOutline {
                maxOutline = scaledOutline
                outlineColor = run.outlineColor
            }
            if scaledShadow >= maxShadow {
                maxShadow = scaledShadow
                backColor = run.backColor
            }
            if run.borderStyle == 3 {
                borderStyle = 3
                backColor = run.backColor
            }
            if let ctFont = attrs[NSAttributedString.Key(kCTFontAttributeName as String)] {
                runs.append((range: subRange, run: run, font: ctFont as! CTFont))
            }
        }

        return BuiltLine(
            ctLine: ctLine, ascent: ascent, descent: descent, leading: leading, width: width,
            maxOutline: maxOutline, maxShadow: maxShadow, borderStyle: borderStyle,
            outlineColor: outlineColor, backColor: backColor, runs: runs
        )
    }
}
