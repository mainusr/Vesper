import SwiftUI
import UIKit
import VesperCore

/// An episode card's measurements: with the text size, and larger on a wide window, as posters are.
///
/// The caption's height is worked out rather than measured once drawn, so a card is drawn once and its
/// picture can be made before it scrolls in.
struct EpisodeCardLayout: Hashable {
    static let cornerRadius: CGFloat = 14
    static let outline: CGFloat = Design.cardBorderOpacity
    static let spacing: CGFloat = 12
    static let captionTop: CGFloat = 10
    /// The caption's room at the foot is for the buttons.
    static let captionBottom: CGFloat = 42
    static let captionHorizontalPadding: CGFloat = 12
    static let captionSpacing: CGFloat = 4
    static let overviewLines = 3
    static let overviewLineSpacing: CGFloat = 2

    let width: CGFloat
    let height: CGFloat
    private let textSize: UIContentSizeCategory
    private let baseCaptionHeight: CGFloat
    private let overviewLineHeight: CGFloat

    @MainActor private static var known: [Key: EpisodeCardLayout] = [:]
    private struct Key: Hashable {
        let isWide: Bool
        let textSize: UIContentSizeCategory
    }

    @MainActor static func fitting(posterWidth: CGFloat, textSize: UIContentSizeCategory) -> Self {
        let key = Key(isWide: posterWidth > Design.posterWidth, textSize: textSize)
        if let layout = known[key] { return layout }
        let layout = Self(isWide: key.isWide, textSize: textSize)
        known[key] = layout
        return layout
    }

    private init(isWide: Bool, textSize: UIContentSizeCategory) {
        self.textSize = textSize
        let traits = UITraitCollection(preferredContentSizeCategory: textSize)
        // Rounded by the system to whole pixels, so the cards grow in a few steps.
        let scale = UIFontMetrics(forTextStyle: .body).scaledValue(for: 1, compatibleWith: traits)
        // Landscape proportions keep 16:9 episode stills sharp instead of zooming into a portrait crop.
        width = ((isWide ? 340 : 292) * scale).rounded()
        height = ((isWide ? 224 : 196) * scale).rounded()
        func line(_ style: UIFont.TextStyle) -> CGFloat {
            UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).lineHeight
        }
        overviewLineHeight = line(.subheadline)
        baseCaptionHeight =
            Self.captionTop + line(.caption1) + Self.captionSpacing + line(.headline) + Self.captionBottom
    }

    /// How many lines `overview` actually takes inside this card, clamped to `0...overviewLines`.
    func overviewLineCount(for overview: String?) -> Int {
        guard let text = overview?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return 0
        }
        let traits = UITraitCollection(preferredContentSizeCategory: textSize)
        let font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = Self.overviewLineSpacing
        let maxWidth = max(1, width - Self.captionHorizontalPadding * 2)
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: paragraph],
            context: nil
        ).height
        let stride = font.lineHeight + Self.overviewLineSpacing
        let lines = Int(ceil((measured + Self.overviewLineSpacing - 0.5) / max(stride, 1)))
        return min(Self.overviewLines, max(1, lines))
    }

    func captionHeight(overviewLines: Int) -> CGFloat {
        let lines = min(Self.overviewLines, max(0, overviewLines))
        let overview: CGFloat =
            lines > 0
            ? overviewLineHeight * CGFloat(lines)
                + Self.overviewLineSpacing * CGFloat(lines - 1)
                + Self.captionSpacing
            : 0
        return baseCaptionHeight + overview
    }

    /// How the card's picture is drawn for an episode with `overviewLines` lines of description.
    func picture(scale: CGFloat, overviewLines: Int = 2) -> ArtworkDecodeSize? {
        let caption = captionHeight(overviewLines: overviewLines)
        return ArtworkDecodeSize(
            // The largest text sizes make cards far larger than a still is sharp.
            width: width, height: height, scale: min(scale, 960 / width),
            finish: .episode(
                corner: PictureFinish.thousandths(Self.cornerRadius, of: width),
                height: PictureFinish.thousandths(height, of: width),
                caption: PictureFinish.thousandths(caption, of: width)))
    }

    func picture(scale: CGFloat, overview: String?) -> ArtworkDecodeSize? {
        picture(scale: scale, overviewLines: overviewLineCount(for: overview))
    }
}

/// The layout for where a view is shown.
struct EpisodeCardMetrics: DynamicProperty {
    @Environment(\.posterWidth) private var posterWidth
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.displayScale) private var displayScale

    @MainActor var layout: EpisodeCardLayout {
        .fitting(posterWidth: posterWidth, textSize: UIContentSizeCategory(textSize))
    }
    @MainActor var picture: ArtworkDecodeSize? { layout.picture(scale: displayScale) }
    @MainActor func picture(for overview: String?) -> ArtworkDecodeSize? {
        layout.picture(scale: displayScale, overview: overview)
    }
}
