import AetherEngine
import CoreGraphics
import Foundation

/// Straight sRGB + alpha (0 = transparent, 255 = opaque) parsed from ASS/SSA or rich subtitle runs.
struct ASSColor: Sendable, Equatable, Hashable {
    var r: UInt8
    var g: UInt8
    var b: UInt8
    var a: UInt8 = 255

    static let white = ASSColor(r: 255, g: 255, b: 255, a: 255)
    static let black = ASSColor(r: 0, g: 0, b: 0, a: 255)
    static let defaultShadow = ASSColor(r: 0, g: 0, b: 0, a: 160)

    init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    init(_ color: SubtitleColor, a: UInt8 = 255) {
        self.r = color.r
        self.g = color.g
        self.b = color.b
        self.a = a
    }

    var cgColor: CGColor {
        CGColor(
            red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255,
            alpha: CGFloat(a) / 255)
    }

    /// Parses ASS hex (`&HAABBGGRR&`, `&HBBGGRR&`, `&HBBGGRR`) or SSA signed/unsigned decimal BGR.
    /// ASS alpha bytes are inverted (`00` = opaque, `FF` = transparent).
    static func parseASS(_ raw: Substring, preserveAlpha: Bool = true) -> ASSColor? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()
        if upper.hasPrefix("&H") || upper.hasPrefix("H") {
            var hex = upper.hasPrefix("&H") ? upper.dropFirst(2) : upper.dropFirst(1)
            if hex.hasSuffix("&") { hex = hex.dropLast() }
            guard !hex.isEmpty, hex.count <= 8, let value = UInt32(hex, radix: 16) else { return nil }
            let r = UInt8(value & 0xFF)
            let g = UInt8((value >> 8) & 0xFF)
            let b = UInt8((value >> 16) & 0xFF)
            let a: UInt8
            if preserveAlpha, hex.count > 6 {
                let assAlpha = UInt8((value >> 24) & 0xFF)
                a = 255 &- assAlpha
            } else {
                a = 255
            }
            return ASSColor(r: r, g: g, b: b, a: a)
        }
        // Legacy SSA decimal color (may be negative 32-bit signed integer).
        if let signed = Int64(trimmed) {
            let value = UInt32(truncatingIfNeeded: signed)
            let r = UInt8(value & 0xFF)
            let g = UInt8((value >> 8) & 0xFF)
            let b = UInt8((value >> 16) & 0xFF)
            let assAlpha = UInt8((value >> 24) & 0xFF)
            return ASSColor(r: r, g: g, b: b, a: preserveAlpha ? (255 &- assAlpha) : 255)
        }
        return nil
    }

    /// Parses an ASS alpha override (`&HAA&` or `&HAA`) into standard opacity (`0` = transparent, `255` = opaque).
    static func parseASSAlpha(_ raw: Substring) -> UInt8? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmed.isEmpty else { return nil }
        var hex = trimmed[...]
        if hex.hasPrefix("&H") { hex = hex.dropFirst(2) }
        else if hex.hasPrefix("H") { hex = hex.dropFirst(1) }
        if hex.hasSuffix("&") { hex = hex.dropLast() }
        guard !hex.isEmpty, hex.count <= 2, let assAlpha = UInt8(hex, radix: 16) else { return nil }
        return 255 &- assAlpha
    }
}

/// One named style from an ASS `[V4+ Styles]` or SSA `[V4 Styles]` header.
struct ASSStyle: Sendable, Equatable {
    var name: String = "Default"
    var fontName: String? = nil
    var fontSize: CGFloat = 18
    var primaryColor: ASSColor = .white
    var outlineColor: ASSColor = .black
    var backColor: ASSColor = .defaultShadow
    var isBold = false
    var isItalic = false
    var isUnderlined = false
    var isStruckThrough = false
    var scaleX: CGFloat = 100
    var scaleY: CGFloat = 100
    var spacing: CGFloat = 0
    var angle: CGFloat = 0
    /// `1` = outline + drop shadow; `3` = opaque box behind text.
    var borderStyle: Int = 1
    var outline: CGFloat = 1.6
    var shadow: CGFloat = 1.0
    /// Numpad alignment `1...9` (`2` = bottom-center).
    var alignment: Int = 2
    var marginL: CGFloat = 10
    var marginR: CGFloat = 10
    var marginV: CGFloat = 10

    /// Clean cinema default for non-ASS tracks (SRT, WebVTT, mov_text, DVB Teletext) in Original style.
    static let sourceFallback = ASSStyle(
        name: "Default",
        fontName: nil,
        fontSize: 16,
        primaryColor: .white,
        outlineColor: .black,
        backColor: ASSColor(r: 0, g: 0, b: 0, a: 170),
        isBold: false,
        isItalic: false,
        isUnderlined: false,
        isStruckThrough: false,
        scaleX: 100,
        scaleY: 100,
        spacing: 0,
        angle: 0,
        borderStyle: 1,
        outline: 1.35,
        shadow: 0.9,
        alignment: 2,
        marginL: 16,
        marginR: 16,
        marginV: 14
    )
}

/// Parsed `[Script Info]` and `[V4+ Styles]` / `[V4 Styles]` from an ASS/SSA track header.
struct ASSHeader: Sendable, Equatable {
    static let defaultPlayRes = CGSize(width: 384, height: 288)

    let playRes: CGSize
    let scaledBorderAndShadow: Bool
    let styles: [String: ASSStyle]
    let defaultStyle: ASSStyle

    func style(named rawName: String) -> ASSStyle {
        let normalized = Self.normalizeStyleName(rawName)
        return styles[normalized] ?? defaultStyle
    }

    static func normalizeStyleName(_ name: String) -> String {
        var trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("*") { trimmed.removeFirst() }
        return trimmed.lowercased()
    }
}

/// One contiguous styled text span inside a source subtitle cue.
struct SourceSubtitleRun: Sendable, Equatable {
    var text: String
    var fontName: String?
    /// Size in `playRes` points (scaled against video height during rendering).
    var fontSize: CGFloat
    var primaryColor: ASSColor
    var outlineColor: ASSColor
    var backColor: ASSColor
    var isBold: Bool
    var isItalic: Bool
    var isUnderlined: Bool
    var isStruckThrough: Bool
    var borderStyle: Int
    var outline: CGFloat
    var shadowX: CGFloat
    var shadowY: CGFloat
    var spacing: CGFloat
    var scaleX: CGFloat
    var scaleY: CGFloat
}

/// One parsed source subtitle cue ready to be positioned and rendered over the video frame.
struct SourceSubtitleBlock: Identifiable, Sendable, Equatable {
    let id: String
    let layer: Int
    let runs: [SourceSubtitleRun]
    /// ASS numpad alignment `1...9`.
    let alignment: Int
    /// Optional explicit anchor normalized `[0, 1]` in the video frame (top-left origin).
    let position: CGPoint?
    let marginL: CGFloat
    let marginR: CGFloat
    let marginV: CGFloat
    let playRes: CGSize
    let scaledBorderAndShadow: Bool
    /// Counter-clockwise rotation in degrees (`\frz` / style `Angle`).
    let rotationZ: CGFloat
    /// True when the cue uses non-bottom alignment or an explicit `\pos` / `\move` coordinate.
    var isFixedPlacement: Bool {
        position != nil || alignment > 3
    }
}

/// Parses ASS/SSA headers and raw event lines, plus rich-text cues from SRT, WebVTT, mov_text, and Teletext.
enum SourceSubtitleParser {
    private static let maxEventBytes = 64 * 1024

    /// True when `text` starts with libavcodec's raw ASS event format (`ReadOrder,Layer,Style,...,Text`).
    static func isRawASSEventLine(_ text: String) -> Bool {
        let firstLine = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first ?? text[...]
        var candidate = firstLine
        if candidate.hasPrefix("Dialogue: ") { candidate = candidate.dropFirst("Dialogue: ".count) }
        let fields = candidate.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
        return fields.count == 9 && Int(fields[0].trimmingCharacters(in: .whitespaces)) != nil
    }

    /// Parses an ASS/SSA track header (`TrackInfo.assHeader` or `AetherEngine.sidecarASSHeader`).
    static func parseHeader(_ raw: String?) -> ASSHeader {
        guard let raw, !raw.isEmpty else {
            return ASSHeader(
                playRes: ASSHeader.defaultPlayRes, scaledBorderAndShadow: true,
                styles: [:], defaultStyle: .sourceFallback)
        }
        let cleaned = raw.replacingOccurrences(of: "\0", with: "")
        var playResX: CGFloat?
        var playResY: CGFloat?
        var scaledBorderAndShadow = true
        var section = ""
        var formatColumns: [String] = []
        var styles: [String: ASSStyle] = [:]
        var firstStyle: ASSStyle?

        for rawLine in cleaned.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix(";") else { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                section = line.lowercased()
                formatColumns = []
                continue
            }
            if section == "[script info]" {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                switch key {
                case "playresx":
                    if let n = Double(value), n.isFinite, n > 0 { playResX = CGFloat(n) }
                case "playresy":
                    if let n = Double(value), n.isFinite, n > 0 { playResY = CGFloat(n) }
                case "scaledborderandshadow":
                    let low = value.lowercased()
                    scaledBorderAndShadow = !(low == "no" || low == "0" || low == "false")
                default:
                    break
                }
            } else if section == "[v4+ styles]" || section == "[v4 styles]" {
                let isLegacyV4 = section == "[v4 styles]"
                if line.lowercased().hasPrefix("format:") {
                    let body = line.dropFirst("format:".count)
                    formatColumns = body.split(separator: ",", omittingEmptySubsequences: false)
                        .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                } else if line.lowercased().hasPrefix("style:") {
                    let body = line.dropFirst("style:".count)
                    if let parsed = parseStyleLine(body, format: formatColumns, legacyV4: isLegacyV4) {
                        let key = ASSHeader.normalizeStyleName(parsed.name)
                        styles[key] = parsed
                        if firstStyle == nil { firstStyle = parsed }
                    }
                }
            }
        }

        let playRes: CGSize
        if let x = playResX, let y = playResY {
            playRes = CGSize(width: x, height: y)
        } else if let y = playResY {
            playRes = CGSize(width: (y * 16 / 9).rounded(), height: y)
        } else if let x = playResX {
            playRes = CGSize(width: x, height: (x * 9 / 16).rounded())
        } else {
            playRes = ASSHeader.defaultPlayRes
        }

        let fallback = styles["default"] ?? firstStyle ?? .sourceFallback
        return ASSHeader(
            playRes: playRes,
            scaledBorderAndShadow: scaledBorderAndShadow,
            styles: styles,
            defaultStyle: fallback
        )
    }

    /// Parses all active text/rich-text/ASS cues into positioned, styled blocks ordered by ASS layer.
    static func parse(cues: [SubtitleCue], header: ASSHeader?) -> [SourceSubtitleBlock] {
        let resolvedHeader = header ?? parseHeader(nil)
        var blocks: [(order: Int, block: SourceSubtitleBlock)] = []
        var order = 0

        for cue in cues {
            switch cue.body {
            case .image:
                continue
            case .text(let value):
                guard !value.isEmpty else { continue }
                if isRawASSEventLine(value) {
                    let sublines = value.split(separator: "\n", omittingEmptySubsequences: true)
                    for (subIndex, subline) in sublines.enumerated() {
                        if let block = parseRawASSEvent(
                            String(subline),
                            id: "\(cue.id)-\(subIndex)",
                            header: resolvedHeader)
                        {
                            blocks.append((order, block))
                            order += 1
                        }
                    }
                } else {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let fallback = ASSStyle.sourceFallback
                    let run = makeRun(text: trimmed, from: fallback)
                    let alignment = cue.placement?.alignment ?? fallback.alignment
                    blocks.append((
                        order,
                        SourceSubtitleBlock(
                            id: "\(cue.id)",
                            layer: 0,
                            runs: [run],
                            alignment: alignment,
                            position: cue.placement?.position,
                            marginL: fallback.marginL,
                            marginR: fallback.marginR,
                            marginV: fallback.marginV,
                            playRes: ASSHeader.defaultPlayRes,
                            scaledBorderAndShadow: true,
                            rotationZ: 0)
                    ))
                    order += 1
                }
            case .richText(let richRuns):
                let fallback = ASSStyle.sourceFallback
                let converted: [SourceSubtitleRun] = richRuns.compactMap { run in
                    guard !run.text.isEmpty else { return nil }
                    let size = run.fontSize.map { CGFloat($0) } ?? fallback.fontSize
                    return SourceSubtitleRun(
                        text: run.text,
                        fontName: run.fontName,
                        fontSize: max(8, size),
                        primaryColor: run.color.map { ASSColor($0) } ?? fallback.primaryColor,
                        outlineColor: fallback.outlineColor,
                        backColor: fallback.backColor,
                        isBold: run.isBold,
                        isItalic: run.isItalic,
                        isUnderlined: run.isUnderlined,
                        isStruckThrough: run.isStruckThrough,
                        borderStyle: fallback.borderStyle,
                        outline: fallback.outline,
                        shadowX: fallback.shadow,
                        shadowY: fallback.shadow,
                        spacing: 0,
                        scaleX: 100,
                        scaleY: 100
                    )
                }
                guard !converted.isEmpty else { continue }
                let alignment = cue.placement?.alignment ?? fallback.alignment
                blocks.append((
                    order,
                    SourceSubtitleBlock(
                        id: "\(cue.id)",
                        layer: 0,
                        runs: converted,
                        alignment: alignment,
                        position: cue.placement?.position,
                        marginL: fallback.marginL,
                        marginR: fallback.marginR,
                        marginV: fallback.marginV,
                        playRes: ASSHeader.defaultPlayRes,
                        scaledBorderAndShadow: true,
                        rotationZ: 0)
                ))
                order += 1
            }
        }

        return blocks
            .sorted { ($0.block.layer, $0.order) < ($1.block.layer, $1.order) }
            .map(\.block)
    }

    /// Extracts clean `SubtitleTextRun`s from a raw ASS event line (or newline-joined event lines) so
    /// native iOS MediaAccessibility styles can render ASS tracks immediately without reloading the stream.
    static func plainRuns(fromRawASSEventLine raw: String) -> [SubtitleTextRun] {
        var result: [SubtitleTextRun] = []
        let sublines = raw.split(separator: "\n", omittingEmptySubsequences: true)
        for subline in sublines {
            guard let parsed = parseRawASSEvent(String(subline), id: "plain", header: nil, plainMode: true) else {
                continue
            }
            if !result.isEmpty {
                result.append(SubtitleTextRun(text: "\n", color: nil))
            }
            for run in parsed.runs where !run.text.isEmpty {
                let color: SubtitleColor? =
                    run.primaryColor == .white
                    ? nil
                    : SubtitleColor(r: run.primaryColor.r, g: run.primaryColor.g, b: run.primaryColor.b)
                result.append(
                    SubtitleTextRun(
                        text: run.text,
                        color: color,
                        isBold: run.isBold,
                        isItalic: run.isItalic,
                        isUnderlined: run.isUnderlined,
                        isStruckThrough: run.isStruckThrough,
                        fontName: run.fontName,
                        fontSize: nil
                    ))
            }
        }
        return result
    }

    // MARK: - Style & Event Parsing

    private static func parseStyleLine(
        _ rawBody: Substring, format: [String], legacyV4: Bool
    ) -> ASSStyle? {
        let columns =
            format.isEmpty
            ? (legacyV4
                ? [
                    "name", "fontname", "fontsize", "primarycolour", "secondarycolour",
                    "tertiarycolour", "backcolour", "bold", "italic", "borderstyle",
                    "outline", "shadow", "alignment", "marginl", "marginr", "marginv",
                    "alphalevel", "encoding",
                ]
                : [
                    "name", "fontname", "fontsize", "primarycolour", "secondarycolour",
                    "outlinecolour", "backcolour", "bold", "italic", "underline", "strikeout",
                    "scalex", "scaley", "spacing", "angle", "borderstyle", "outline", "shadow",
                    "alignment", "marginl", "marginr", "marginv", "encoding",
                ])
            : format
        let values = rawBody.split(separator: ",", maxSplits: max(0, columns.count - 1), omittingEmptySubsequences: false)
        guard !values.isEmpty else { return nil }

        var style = ASSStyle()
        var legacyAlpha: UInt8?

        for (index, column) in columns.enumerated() where index < values.count {
            let value = values[index].trimmingCharacters(in: .whitespacesAndNewlines)
            switch column {
            case "name":
                if !value.isEmpty { style.name = value }
            case "fontname":
                style.fontName = value.isEmpty ? nil : value
            case "fontsize":
                if let n = Double(value), n.isFinite, n > 0 { style.fontSize = CGFloat(n) }
            case "primarycolour":
                if let c = ASSColor.parseASS(value[...]) { style.primaryColor = c }
            case "outlinecolour", "tertiarycolour":
                if let c = ASSColor.parseASS(value[...]) { style.outlineColor = c }
            case "backcolour":
                if let c = ASSColor.parseASS(value[...]) { style.backColor = c }
            case "bold":
                if let n = Int(value) { style.isBold = n != 0 && (n < 0 || n == 1 || n >= 600) }
            case "italic":
                if let n = Int(value) { style.isItalic = n != 0 }
            case "underline":
                if let n = Int(value) { style.isUnderlined = n != 0 }
            case "strikeout":
                if let n = Int(value) { style.isStruckThrough = n != 0 }
            case "scalex":
                if let n = Double(value), n.isFinite, n > 0 { style.scaleX = CGFloat(n) }
            case "scaley":
                if let n = Double(value), n.isFinite, n > 0 { style.scaleY = CGFloat(n) }
            case "spacing":
                if let n = Double(value), n.isFinite { style.spacing = CGFloat(n) }
            case "angle":
                if let n = Double(value), n.isFinite { style.angle = CGFloat(n) }
            case "borderstyle":
                if let n = Int(value) { style.borderStyle = n }
            case "outline":
                if let n = Double(value), n.isFinite, n >= 0 { style.outline = CGFloat(n) }
            case "shadow":
                if let n = Double(value), n.isFinite, n >= 0 { style.shadow = CGFloat(n) }
            case "alignment":
                if let n = Int(value) {
                    style.alignment = legacyV4 ? legacyAlignmentToNumpad(n) : clampAlignment(n)
                }
            case "marginl":
                if let n = Double(value), n.isFinite, n >= 0 { style.marginL = CGFloat(n) }
            case "marginr":
                if let n = Double(value), n.isFinite, n >= 0 { style.marginR = CGFloat(n) }
            case "marginv":
                if let n = Double(value), n.isFinite, n >= 0 { style.marginV = CGFloat(n) }
            case "alphalevel":
                if let n = Int(value), (0...255).contains(n) {
                    legacyAlpha = UInt8(255 - n)
                }
            default:
                break
            }
        }

        if let legacyAlpha {
            style.primaryColor.a = legacyAlpha
        }
        return style
    }

    private struct InlineState: Equatable {
        var fontName: String?
        var fontSize: CGFloat
        var primaryColor: ASSColor
        var outlineColor: ASSColor
        var backColor: ASSColor
        var isBold: Bool
        var isItalic: Bool
        var isUnderlined: Bool
        var isStruckThrough: Bool
        var borderStyle: Int
        var outline: CGFloat
        var shadowX: CGFloat
        var shadowY: CGFloat
        var spacing: CGFloat
        var scaleX: CGFloat
        var scaleY: CGFloat

        init(style: ASSStyle) {
            fontName = style.fontName
            fontSize = style.fontSize
            primaryColor = style.primaryColor
            outlineColor = style.outlineColor
            backColor = style.backColor
            isBold = style.isBold
            isItalic = style.isItalic
            isUnderlined = style.isUnderlined
            isStruckThrough = style.isStruckThrough
            borderStyle = style.borderStyle
            outline = style.outline
            shadowX = style.shadow
            shadowY = style.shadow
            spacing = style.spacing
            scaleX = style.scaleX
            scaleY = style.scaleY
        }

        func makeRun(_ text: String) -> SourceSubtitleRun {
            SourceSubtitleRun(
                text: text,
                fontName: fontName,
                fontSize: fontSize,
                primaryColor: primaryColor,
                outlineColor: outlineColor,
                backColor: backColor,
                isBold: isBold,
                isItalic: isItalic,
                isUnderlined: isUnderlined,
                isStruckThrough: isStruckThrough,
                borderStyle: borderStyle,
                outline: outline,
                shadowX: shadowX,
                shadowY: shadowY,
                spacing: spacing,
                scaleX: scaleX,
                scaleY: scaleY
            )
        }
    }

    private static func parseRawASSEvent(
        _ rawLine: String, id: String, header: ASSHeader?, plainMode: Bool = false
    ) -> SourceSubtitleBlock? {
        var line = capped(rawLine)
        if line.hasPrefix("Dialogue: ") { line.removeFirst("Dialogue: ".count) }
        let fields = line.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
        guard fields.count == 9, Int(fields[0].trimmingCharacters(in: .whitespaces)) != nil else {
            return nil
        }

        let layer = Int(fields[1].trimmingCharacters(in: .whitespaces)) ?? 0
        let styleName = String(fields[2]).trimmingCharacters(in: .whitespaces)
        let eventMarginL = Double(fields[4].trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? CGFloat($0) : nil }
        let eventMarginR = Double(fields[5].trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? CGFloat($0) : nil }
        let eventMarginV = Double(fields[6].trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? CGFloat($0) : nil }
        let textBody = String(fields[8])

        let baseStyle = plainMode ? ASSStyle.sourceFallback : (header?.style(named: styleName) ?? .sourceFallback)
        let playRes = header?.playRes ?? ASSHeader.defaultPlayRes

        var state = InlineState(style: baseStyle)
        var alignment = baseStyle.alignment
        var position: CGPoint?
        var rotationZ = baseStyle.angle
        var drawing = false

        var pieces: [(state: InlineState, text: String)] = []
        var buffer = ""

        func flush() {
            guard !buffer.isEmpty else { return }
            if let last = pieces.indices.last, pieces[last].state == state {
                pieces[last].text += buffer
            } else {
                pieces.append((state, buffer))
            }
            buffer = ""
        }

        let scalars = Array(textBody)
        var index = 0
        while index < scalars.count {
            let ch = scalars[index]
            if ch == "\\", index + 1 < scalars.count {
                let next = scalars[index + 1]
                if next == "N" || next == "n" {
                    if !drawing { buffer.append("\n") }
                    index += 2
                    continue
                }
                if next == "h" {
                    if !drawing { buffer.append("\u{00A0}") }
                    index += 2
                    continue
                }
            }
            if ch == "{" {
                var close = index + 1
                while close < scalars.count, scalars[close] != "}" { close += 1 }
                if close < scalars.count {
                    let block = String(scalars[(index + 1)..<close])
                    var nextState = state
                    applyOverrideBlock(
                        block,
                        state: &nextState,
                        baseStyle: baseStyle,
                        header: plainMode ? nil : header,
                        playRes: playRes,
                        alignment: &alignment,
                        position: &position,
                        rotationZ: &rotationZ,
                        drawing: &drawing)
                    if nextState != state {
                        flush()
                        state = nextState
                    }
                    index = close + 1
                    continue
                }
            }
            if !drawing { buffer.append(ch) }
            index += 1
        }
        flush()

        let runs = trimEdges(pieces.map { $0.state.makeRun($0.text) })
        guard !runs.isEmpty else { return nil }

        return SourceSubtitleBlock(
            id: id,
            layer: layer,
            runs: runs,
            alignment: alignment,
            position: position,
            marginL: eventMarginL ?? baseStyle.marginL,
            marginR: eventMarginR ?? baseStyle.marginR,
            marginV: eventMarginV ?? baseStyle.marginV,
            playRes: playRes,
            scaledBorderAndShadow: header?.scaledBorderAndShadow ?? true,
            rotationZ: rotationZ
        )
    }

    private static func applyOverrideBlock(
        _ block: String,
        state: inout InlineState,
        baseStyle: ASSStyle,
        header: ASSHeader?,
        playRes: CGSize,
        alignment: inout Int,
        position: inout CGPoint?,
        rotationZ: inout CGFloat,
        drawing: inout Bool
    ) {
        let tags = splitOverrideTags(block)
        for rawTag in tags {
            let tag = rawTag.trimmingCharacters(in: .whitespaces)
            guard !tag.isEmpty else { continue }

            // Reset style: `\r` or `\rStyleName`
            if tag == "r" || (tag.hasPrefix("r") && !tag.hasPrefix("rnd")) {
                let targetName = String(tag.dropFirst(1)).trimmingCharacters(in: .whitespaces)
                let target = targetName.isEmpty ? baseStyle : (header?.style(named: targetName) ?? baseStyle)
                state = InlineState(style: target)
                continue
            }

            // Drawing mode: `\p<n>` (skip `\pos` and `\pbo`)
            if tag.hasPrefix("p"), !tag.hasPrefix("pos"), !tag.hasPrefix("pbo") {
                let rest = tag.dropFirst(1).trimmingCharacters(in: .whitespaces)
                if rest.isEmpty {
                    drawing = false
                } else if let n = parseLeadingInt(rest) {
                    drawing = n > 0
                }
                continue
            }

            // Positioning: `\pos(x,y)` or `\move(x1,y1,x2,y2[,t1,t2])`
            if tag.hasPrefix("pos(") {
                if let point = parseCoordPair(tag.dropFirst(4), playRes: playRes) { position = point }
                continue
            }
            if tag.hasPrefix("move(") {
                if let point = parseCoordPair(tag.dropFirst(5), playRes: playRes) { position = point }
                continue
            }

            // Alignment: `\an<1..9>` and legacy `\a<1..11>`
            if let value = parseExactInt(tag, prefix: "an"), (1...9).contains(value) {
                alignment = value
                continue
            }
            if let value = parseExactInt(tag, prefix: "a"), (1...11).contains(value) {
                alignment = legacyAlignmentToNumpad(value)
                continue
            }

            // Colors: `\c`, `\1c`, `\3c`, `\4c`
            if tag.hasPrefix("1c") || (tag.hasPrefix("c") && !tag.hasPrefix("clip")) {
                let rest = tag.hasPrefix("1c") ? tag.dropFirst(2) : tag.dropFirst(1)
                if rest.isEmpty {
                    state.primaryColor = ASSColor(
                        r: baseStyle.primaryColor.r, g: baseStyle.primaryColor.g,
                        b: baseStyle.primaryColor.b, a: state.primaryColor.a)
                } else if let parsed = ASSColor.parseASS(rest, preserveAlpha: false) {
                    state.primaryColor = ASSColor(r: parsed.r, g: parsed.g, b: parsed.b, a: state.primaryColor.a)
                }
                continue
            }
            if tag.hasPrefix("3c") {
                let rest = tag.dropFirst(2)
                if rest.isEmpty {
                    state.outlineColor = ASSColor(
                        r: baseStyle.outlineColor.r, g: baseStyle.outlineColor.g,
                        b: baseStyle.outlineColor.b, a: state.outlineColor.a)
                } else if let parsed = ASSColor.parseASS(rest, preserveAlpha: false) {
                    state.outlineColor = ASSColor(r: parsed.r, g: parsed.g, b: parsed.b, a: state.outlineColor.a)
                }
                continue
            }
            if tag.hasPrefix("4c") {
                let rest = tag.dropFirst(2)
                if rest.isEmpty {
                    state.backColor = ASSColor(
                        r: baseStyle.backColor.r, g: baseStyle.backColor.g,
                        b: baseStyle.backColor.b, a: state.backColor.a)
                } else if let parsed = ASSColor.parseASS(rest, preserveAlpha: false) {
                    state.backColor = ASSColor(r: parsed.r, g: parsed.g, b: parsed.b, a: state.backColor.a)
                }
                continue
            }

            // Alphas: `\alpha`, `\1a`, `\3a`, `\4a`
            if tag.hasPrefix("alpha") {
                let rest = tag.dropFirst(5)
                if rest.isEmpty {
                    state.primaryColor.a = baseStyle.primaryColor.a
                    state.outlineColor.a = baseStyle.outlineColor.a
                    state.backColor.a = baseStyle.backColor.a
                } else if let a = ASSColor.parseASSAlpha(rest) {
                    state.primaryColor.a = a
                    state.outlineColor.a = a
                    state.backColor.a = a
                }
                continue
            }
            if tag.hasPrefix("1a") {
                let rest = tag.dropFirst(2)
                state.primaryColor.a = rest.isEmpty ? baseStyle.primaryColor.a : (ASSColor.parseASSAlpha(rest) ?? state.primaryColor.a)
                continue
            }
            if tag.hasPrefix("3a") {
                let rest = tag.dropFirst(2)
                state.outlineColor.a = rest.isEmpty ? baseStyle.outlineColor.a : (ASSColor.parseASSAlpha(rest) ?? state.outlineColor.a)
                continue
            }
            if tag.hasPrefix("4a") {
                let rest = tag.dropFirst(2)
                state.backColor.a = rest.isEmpty ? baseStyle.backColor.a : (ASSColor.parseASSAlpha(rest) ?? state.backColor.a)
                continue
            }

            // Font name, size, scale, spacing, rotation
            if tag.hasPrefix("fn") {
                let name = String(tag.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                state.fontName = name.isEmpty ? baseStyle.fontName : name
                continue
            }
            if tag.hasPrefix("fscx") {
                let rest = tag.dropFirst(4)
                state.scaleX = rest.isEmpty ? baseStyle.scaleX : (parseDouble(rest).filter { $0 > 0 } ?? state.scaleX)
                continue
            }
            if tag.hasPrefix("fscy") {
                let rest = tag.dropFirst(4)
                state.scaleY = rest.isEmpty ? baseStyle.scaleY : (parseDouble(rest).filter { $0 > 0 } ?? state.scaleY)
                continue
            }
            if tag.hasPrefix("fsp") {
                let rest = tag.dropFirst(3)
                state.spacing = rest.isEmpty ? baseStyle.spacing : (parseDouble(rest) ?? state.spacing)
                continue
            }
            if tag.hasPrefix("fs") {
                let rest = tag.dropFirst(2)
                state.fontSize = rest.isEmpty ? baseStyle.fontSize : (parseDouble(rest).filter { $0 > 0 } ?? state.fontSize)
                continue
            }
            if tag.hasPrefix("frz") || (tag.hasPrefix("fr") && !tag.hasPrefix("frx") && !tag.hasPrefix("fry")) {
                let rest = tag.hasPrefix("frz") ? tag.dropFirst(3) : tag.dropFirst(2)
                rotationZ = rest.isEmpty ? baseStyle.angle : (parseDouble(rest) ?? rotationZ)
                continue
            }

            // Border & shadow
            if tag.hasPrefix("bord") {
                let rest = tag.dropFirst(4)
                state.outline = rest.isEmpty ? baseStyle.outline : (parseDouble(rest).filter { $0 >= 0 } ?? state.outline)
                continue
            }
            if tag.hasPrefix("xbord") || tag.hasPrefix("ybord") {
                let rest = tag.dropFirst(5)
                if let value = parseDouble(rest), value >= 0 { state.outline = value }
                continue
            }
            if tag.hasPrefix("shad") {
                let rest = tag.dropFirst(4)
                if rest.isEmpty {
                    state.shadowX = baseStyle.shadow
                    state.shadowY = baseStyle.shadow
                } else if let value = parseDouble(rest), value >= 0 {
                    state.shadowX = value
                    state.shadowY = value
                }
                continue
            }
            if tag.hasPrefix("xshad") {
                let rest = tag.dropFirst(5)
                state.shadowX = rest.isEmpty ? baseStyle.shadow : (parseDouble(rest) ?? state.shadowX)
                continue
            }
            if tag.hasPrefix("yshad") {
                let rest = tag.dropFirst(5)
                state.shadowY = rest.isEmpty ? baseStyle.shadow : (parseDouble(rest) ?? state.shadowY)
                continue
            }

            // Bold, italic, underline, strikeout
            if tag == "b" {
                state.isBold = baseStyle.isBold
            } else if let v = parseExactInt(tag, prefix: "b") {
                state.isBold = v != 0 && (v == 1 || v >= 600)
            } else if tag == "i" {
                state.isItalic = baseStyle.isItalic
            } else if let v = parseExactInt(tag, prefix: "i") {
                state.isItalic = v != 0
            } else if tag == "u" {
                state.isUnderlined = baseStyle.isUnderlined
            } else if let v = parseExactInt(tag, prefix: "u") {
                state.isUnderlined = v != 0
            } else if tag == "s" {
                state.isStruckThrough = baseStyle.isStruckThrough
            } else if let v = parseExactInt(tag, prefix: "s") {
                state.isStruckThrough = v != 0
            }
        }
    }

    /// Splits a `{...}` block on top-level `\` separators while respecting nested `(...)` groups
    /// (so `\t(\c&H00FF00&)` does not leak inner animation targets as static overrides).
    private static func splitOverrideTags(_ block: String) -> [String] {
        var tags: [String] = []
        var current = ""
        var depth = 0
        var started = false
        for ch in block {
            if ch == "(", started { depth += 1 }
            else if ch == ")", depth > 0 { depth -= 1 }
            else if ch == "\\", depth == 0 {
                if started, !current.isEmpty { tags.append(current) }
                current = ""
                started = true
                continue
            }
            if started { current.append(ch) }
        }
        if started, !current.isEmpty { tags.append(current) }
        return tags
    }

    private static func parseCoordPair(_ afterOpenParen: Substring, playRes: CGSize) -> CGPoint? {
        guard playRes.width > 0, playRes.height > 0,
            let close = afterOpenParen.firstIndex(of: ")")
        else { return nil }
        let parts = afterOpenParen[..<close].split(separator: ",")
        guard parts.count >= 2,
            let x = Double(parts[0].trimmingCharacters(in: .whitespaces)),
            let y = Double(parts[1].trimmingCharacters(in: .whitespaces)),
            x.isFinite, y.isFinite
        else { return nil }
        return CGPoint(x: x / playRes.width, y: y / playRes.height)
    }

    private static func parseExactInt(_ tag: String, prefix: String) -> Int? {
        guard tag.hasPrefix(prefix) else { return nil }
        let rest = tag.dropFirst(prefix.count)
        guard !rest.isEmpty, rest.allSatisfy(\.isNumber) else { return nil }
        return Int(rest)
    }

    private static func parseLeadingInt(_ raw: String) -> Int? {
        var slice = raw[...]
        var sign = 1
        if slice.first == "-" { sign = -1; slice = slice.dropFirst() }
        else if slice.first == "+" { slice = slice.dropFirst() }
        let digits = slice.prefix(while: \.isNumber)
        guard !digits.isEmpty, let value = Int(digits) else { return nil }
        return sign * value
    }

    private static func parseDouble(_ raw: Substring) -> CGFloat? {
        guard let value = Double(raw.trimmingCharacters(in: .whitespaces)), value.isFinite else { return nil }
        return CGFloat(value)
    }

    private static func clampAlignment(_ value: Int) -> Int {
        (1...9).contains(value) ? value : 2
    }

    /// Maps legacy SSA v4 alignment (`1..3` bottom, `5..7` top, `9..11` middle) to ASS numpad `1..9`.
    private static func legacyAlignmentToNumpad(_ legacy: Int) -> Int {
        switch legacy {
        case 1, 2, 3: return legacy
        case 5, 6, 7: return legacy + 2
        case 9, 10, 11: return legacy - 5
        default: return 2
        }
    }

    private static func makeRun(text: String, from style: ASSStyle) -> SourceSubtitleRun {
        SourceSubtitleRun(
            text: text,
            fontName: style.fontName,
            fontSize: style.fontSize,
            primaryColor: style.primaryColor,
            outlineColor: style.outlineColor,
            backColor: style.backColor,
            isBold: style.isBold,
            isItalic: style.isItalic,
            isUnderlined: style.isUnderlined,
            isStruckThrough: style.isStruckThrough,
            borderStyle: style.borderStyle,
            outline: style.outline,
            shadowX: style.shadow,
            shadowY: style.shadow,
            spacing: style.spacing,
            scaleX: style.scaleX,
            scaleY: style.scaleY
        )
    }

    private static func trimEdges(_ runs: [SourceSubtitleRun]) -> [SourceSubtitleRun] {
        var cleaned = runs.filter { !$0.text.isEmpty }
        while let first = cleaned.first {
            let trimmed = String(first.text.drop(while: { $0.isNewline || $0 == " " || $0 == "\t" }))
            if trimmed.isEmpty {
                cleaned.removeFirst()
            } else {
                cleaned[0].text = trimmed
                break
            }
        }
        while let last = cleaned.last {
            var text = last.text
            while let ch = text.last, ch.isNewline || ch == " " || ch == "\t" { text.removeLast() }
            if text.isEmpty {
                cleaned.removeLast()
            } else {
                cleaned[cleaned.count - 1].text = text
                break
            }
        }
        return cleaned
    }

    private static func capped(_ text: String) -> String {
        guard text.utf8.count > maxEventBytes else { return text }
        var end = text.unicodeScalars.startIndex
        var used = 0
        for scalar in text.unicodeScalars {
            let next = used + UTF8.width(scalar)
            if next > maxEventBytes { break }
            used = next
            end = text.unicodeScalars.index(after: end)
        }
        return String(text[..<end])
    }
}

private extension Optional where Wrapped == CGFloat {
    func filter(_ predicate: (CGFloat) -> Bool) -> CGFloat? {
        guard let self, predicate(self) else { return nil }
        return self
    }
}
