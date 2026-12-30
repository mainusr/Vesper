import AetherEngine
import MediaAccessibility
import Observation
import SwiftUI

/// One of iOS's built-in or user-created caption styles from Settings › Accessibility › Subtitles & Captioning.
struct CaptionStyleProfile: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

/// Reads and switches iOS's system caption style profiles via MediaAccessibility.
enum SystemCaptionAppearance {
    static var profiles: [CaptionStyleProfile] {
        let ids = (MACaptionAppearanceCopyProfileIDs() as? [String]) ?? []
        return ids.map { id in
            let name = MACaptionAppearanceCopyProfileName(id as CFString) as String
            return CaptionStyleProfile(id: id, name: name)
        }
    }

    static var activeProfileID: String {
        MACaptionAppearanceCopyActiveProfileID() as String
    }

    static func selectProfile(_ id: String) {
        MACaptionAppearanceSetActiveProfileID(id as CFString)
    }
}

/// Persists whether Vesper renders subtitles using source styling (ASS/SRT/VTT/Teletext) or iOS caption styles.
enum SubtitleAppearancePreference {
    static let key = "useSourceSubtitleStyle"
    static let didChangeNotification = Notification.Name("VesperSubtitleAppearanceDidChange")

    static var usesSourceStyle: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set {
            guard UserDefaults.standard.bool(forKey: key) != newValue else { return }
            UserDefaults.standard.set(newValue, forKey: key)
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }
}

/// Publishes the active subtitle style (iOS system caption profile or Original source style) and updates live.
@MainActor @Observable
final class CaptionStyleObserver {
    static let sourceStyleID = "com.vesper.subtitleStyle.source"

    private(set) var style: SubtitleCaptionStyle
    private(set) var activeProfileID: String
    private(set) var profiles: [CaptionStyleProfile]
    private(set) var usesSourceStyle: Bool
    @ObservationIgnored private var observation: SubtitleCaptionStyle.Observation?
    @ObservationIgnored private var preferenceToken: NSObjectProtocol?

    var selectedStyleID: String { usesSourceStyle ? Self.sourceStyleID : activeProfileID }

    init() {
        style = .current()
        activeProfileID = SystemCaptionAppearance.activeProfileID
        profiles = SystemCaptionAppearance.profiles
        usesSourceStyle = SubtitleAppearancePreference.usesSourceStyle
        observation = SubtitleCaptionStyle.observeChanges { [weak self] newStyle in
            Task { @MainActor [weak self] in
                self?.refresh(style: newStyle)
            }
        }
        preferenceToken = NotificationCenter.default.addObserver(
            forName: SubtitleAppearancePreference.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    isolated deinit {
        if let preferenceToken { NotificationCenter.default.removeObserver(preferenceToken) }
    }

    func refresh(style updatedStyle: SubtitleCaptionStyle? = nil) {
        let nextStyle = updatedStyle ?? .current()
        let nextProfileID = SystemCaptionAppearance.activeProfileID
        let nextProfiles = SystemCaptionAppearance.profiles
        let nextSource = SubtitleAppearancePreference.usesSourceStyle
        if style != nextStyle { style = nextStyle }
        if activeProfileID != nextProfileID { activeProfileID = nextProfileID }
        if profiles != nextProfiles { profiles = nextProfiles }
        if usesSourceStyle != nextSource { usesSourceStyle = nextSource }
    }

    func selectSourceStyle() {
        SubtitleAppearancePreference.usesSourceStyle = true
        refresh()
    }

    func selectProfile(_ id: String) {
        SubtitleAppearancePreference.usesSourceStyle = false
        SystemCaptionAppearance.selectProfile(id)
        refresh()
    }
}

/// Renders `SubtitleCaptionStyle` consistently in SwiftUI, matching iOS system captions and PiP.
extension SubtitleCaptionStyle {
    /// Default pill opacity when the user hasn't customized caption background opacity.
    static let defaultPillOpacity = 0.5

    var resolvedBackgroundColor: Color? {
        let opacity = backgroundOpacity?.value ?? Self.defaultPillOpacity
        guard opacity > 0 else { return nil }
        return Self.swiftUIColor(backgroundColor?.value ?? SubtitleColor(r: 0, g: 0, b: 0), opacity: opacity)
    }

    var resolvedWindowColor: Color? {
        guard let opacity = windowOpacity?.value, opacity > 0 else { return nil }
        return Self.swiftUIColor(windowColor?.value ?? SubtitleColor(r: 0, g: 0, b: 0), opacity: opacity)
    }

    var resolvedEdgeStyle: EdgeStyle {
        edgeStyle?.value ?? (resolvedBackgroundColor == nil ? .dropShadow : .none)
    }

    func resolvedTextColor(cue: SubtitleColor? = nil) -> Color {
        let color = textColor?.resolved(cue: cue) ?? cue ?? SubtitleColor(r: 255, g: 255, b: 255)
        return Self.swiftUIColor(color, opacity: textOpacity?.value ?? 1)
    }

    func resolvedFont(
        baseSize: CGFloat, cueFont: String? = nil, bold: Bool = false, italic: Bool = false
    ) -> Font {
        let scale = sizeScale.isFinite && sizeScale > 0 ? CGFloat(sizeScale) : 1
        let size = max(10, baseSize * scale)
        let family = fontName?.resolved(cue: cueFont) ?? cueFont
        var font: Font
        if let family, !family.isEmpty {
            font = .custom(family, fixedSize: size)
            if bold { font = font.bold() }
        } else {
            font = .system(size: size, weight: bold ? .bold : .medium)
        }
        if italic { font = font.italic() }
        return font
    }

    /// Combines active text, rich-text, and raw ASS cues into a styled `AttributedString`.
    func attributedText(for cues: [SubtitleCue], baseFontSize: CGFloat) -> AttributedString {
        var combined = AttributedString()
        var wroteAny = false
        for cue in cues {
            switch cue.body {
            case .text(let value):
                guard !value.isEmpty else { continue }
                if SourceSubtitleParser.isRawASSEventLine(value) {
                    let runs = SourceSubtitleParser.plainRuns(fromRawASSEventLine: value)
                    appendRichRuns(runs, baseFontSize: baseFontSize, to: &combined, wroteAny: &wroteAny)
                    continue
                }
                if wroteAny { combined.append(AttributedString("\n")) }
                var segment = AttributedString(value)
                segment.font = resolvedFont(baseSize: baseFontSize)
                segment.foregroundColor = resolvedTextColor()
                combined.append(segment)
                wroteAny = true
            case .richText(let runs):
                appendRichRuns(runs, baseFontSize: baseFontSize, to: &combined, wroteAny: &wroteAny)
            case .image:
                continue
            }
        }
        return combined
    }

    private func appendRichRuns(
        _ runs: [SubtitleTextRun], baseFontSize: CGFloat,
        to combined: inout AttributedString, wroteAny: inout Bool
    ) {
        let hasContent = runs.contains { !$0.text.isEmpty }
        guard hasContent else { return }
        if wroteAny { combined.append(AttributedString("\n")) }
        for run in runs where !run.text.isEmpty {
            var segment = AttributedString(run.text)
            segment.font = resolvedFont(
                baseSize: baseFontSize, cueFont: run.fontName,
                bold: run.isBold, italic: run.isItalic)
            segment.foregroundColor = resolvedTextColor(cue: run.color)
            if run.isUnderlined { segment.underlineStyle = .single }
            if run.isStruckThrough { segment.strikethroughStyle = .single }
            combined.append(segment)
        }
        wroteAny = true
    }

    private static func swiftUIColor(_ color: SubtitleColor, opacity: Double) -> Color {
        Color(
            red: Double(color.r) / 255, green: Double(color.g) / 255, blue: Double(color.b) / 255,
            opacity: min(max(opacity, 0), 1))
    }
}

/// Applies the user's caption edge style, line background, and optional caption window to rendered text.
struct StyledCaptionBlock: View {
    let text: AttributedString
    let style: SubtitleCaptionStyle

    var body: some View {
        let block = styledText
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background {
                if let background = style.resolvedBackgroundColor {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(background)
                }
            }
        if let window = style.resolvedWindowColor {
            block
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(window, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            block
        }
    }

    @ViewBuilder private var styledText: some View {
        let base = Text(text)
        switch style.resolvedEdgeStyle {
        case .none:
            base
        case .dropShadow:
            base.shadow(color: .black.opacity(0.85), radius: 2.5, x: 1, y: 1.5)
        case .raised:
            base.shadow(color: .black.opacity(0.85), radius: 0.5, x: 0, y: 1.5)
                .shadow(color: .black.opacity(0.5), radius: 1.5, x: 1, y: 2)
        case .depressed:
            base.shadow(color: .black.opacity(0.85), radius: 0.5, x: 0, y: -1.5)
        case .uniform:
            base.shadow(color: .black.opacity(0.95), radius: 0.6, x: 1, y: 1)
                .shadow(color: .black.opacity(0.95), radius: 0.6, x: -1, y: -1)
                .shadow(color: .black.opacity(0.95), radius: 0.6, x: 1, y: -1)
                .shadow(color: .black.opacity(0.95), radius: 0.6, x: -1, y: 1)
        }
    }
}
