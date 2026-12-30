import CoreImage
import SwiftUI
import UIKit
import VesperCore

/// Cards' pictures drawn whole, corners, shading and outline included, away from the screen.
///
/// Clipped, shaded and outlined as they're shown, each card is several layers the graphics chip cuts and
/// blends on every frame, and an iPad shows some forty at once. Drawn beforehand, each is one picture
/// that only moves.
enum PictureFinish {
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// A length as `ArtworkFinish` keeps it, the same whatever size the picture is drawn at.
    static func thousandths(_ length: CGFloat, of width: CGFloat) -> Int {
        Int((length / max(width, 1) * 1000).rounded())
    }

    /// Nil when the size asks for a plain picture.
    static func draw(_ picture: UIImage, size: ArtworkDecodeSize) -> UIImage? {
        guard let finish = size.finish, let source = picture.cgImage else { return nil }
        let width = CGFloat(size.width)
        switch finish {
        case .poster(let corner): return poster(source, width: width, corner: corner)
        case .round: return round(source, width: width)
        case .episode(let corner, let height, let caption):
            return episode(
                source, size: CGSize(width: width, height: part(height, of: width).rounded()),
                corner: part(corner, of: width), caption: part(caption, of: width))
        }
    }

    private static func part(_ thousandths: Int, of width: CGFloat) -> CGFloat {
        width * CGFloat(thousandths) / 1000
    }

    private static func poster(_ source: CGImage, width: CGFloat, corner: Int) -> UIImage? {
        let radius = part(corner, of: width)
        let canvas = PictureCanvas(size: CGSize(width: width, height: width * 3 / 2))
        canvas?.clipped(to: canvas?.card(radius: radius)) { $0.fill(with: source) }
        canvas?.outline(
            radius: radius, pointsToPixels: radius / Design.posterCornerRadius, opacity: PosterFinish.outline)
        return canvas?.image
    }

    private static func round(_ source: CGImage, width: CGFloat) -> UIImage? {
        let canvas = PictureCanvas(size: CGSize(width: width, height: width))
        canvas?.clipped(to: canvas.map { CGPath(ellipseIn: $0.bounds, transform: nil) }) {
            $0.fill(with: source)
        }
        return canvas?.image
    }

    private static func episode(
        _ source: CGImage, size: CGSize, corner: CGFloat, caption: CGFloat
    ) -> UIImage? {
        let scale = corner / EpisodeCardLayout.cornerRadius
        let blurTop = min(size.height, caption + 10 * scale)
        // Aspect-fill at full card resolution first so the gradual blur operates on the exact crop.
        let fittedCanvas = PictureCanvas(size: size)
        fittedCanvas?.fill(with: source)
        let base = fittedCanvas?.cgImage.flatMap { gradualBottomBlur($0, upTo: blurTop, maxRadius: 8.5 * scale) }
        let canvas = PictureCanvas(size: size)
        canvas?.clipped(to: canvas?.card(radius: corner)) {
            $0.fill(with: base ?? source)
            $0.darkenFoot(upTo: blurTop, to: 0.44)
        }
        canvas?.outline(radius: corner, pointsToPixels: scale, opacity: EpisodeCardLayout.outline)
        return canvas?.image
    }

    /// Applies a smooth progressive blur that is strongest at the bottom edge and fades cleanly to
    /// zero at `height` (CoreImage bottom-up coordinates), leaving the upper still untouched.
    private static func gradualBottomBlur(
        _ source: CGImage, upTo height: CGFloat, maxRadius: CGFloat
    ) -> CGImage? {
        guard height > 1, maxRadius > 0.5 else { return source }
        let input = CIImage(cgImage: source)
        let extent = input.extent
        guard
            let gradient = CIFilter(
                name: "CISmoothLinearGradient",
                parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0),
                    "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: 1),
                    "inputPoint1": CIVector(x: 0, y: min(extent.height, height)),
                    "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 1),
                ]),
            let mask = gradient.outputImage?.cropped(to: extent),
            let blur = CIFilter(
                name: "CIMaskedVariableBlur",
                parameters: [
                    kCIInputImageKey: input.clampedToExtent(),
                    "inputMask": mask,
                    kCIInputRadiusKey: maxRadius,
                ]),
            let output = blur.outputImage?.cropped(to: extent)
        else { return source }
        return ciContext.createCGImage(output, from: extent)
    }
}

/// A bitmap in the screen's own layout, so it's shown without being converted first.
private struct PictureCanvas {
    let bounds: CGRect
    private let context: CGContext

    init?(size: CGSize) {
        guard
            let context = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        self.context = context
        bounds = CGRect(origin: .zero, size: size)
    }

    var cgImage: CGImage? { context.makeImage() }
    var image: UIImage? { cgImage.map { UIImage(cgImage: $0) } }

    func card(radius: CGFloat, inset: CGFloat = 0) -> CGPath {
        RoundedRectangle(cornerRadius: max(0, radius - inset), style: .continuous)
            .path(in: bounds.insetBy(dx: inset, dy: inset)).cgPath
    }

    func clipped(to shape: CGPath?, draw: (PictureCanvas) -> Void) {
        guard let shape else { return }
        context.saveGState()
        context.addPath(shape)
        context.clip()
        draw(self)
        context.restoreGState()
    }

    /// Covers the canvas with the picture, centred, as `scaledToFill` does.
    func fill(with picture: CGImage) {
        let width = CGFloat(picture.width), height = CGFloat(picture.height)
        let scale = max(bounds.width / width, bounds.height / height)
        let drawn = CGSize(width: width * scale, height: height * scale)
        context.draw(
            picture,
            in: CGRect(
                x: (bounds.width - drawn.width) / 2, y: (bounds.height - drawn.height) / 2,
                width: drawn.width, height: drawn.height))
    }

    /// Soft bottom-only scrim fading to completely clear at `height` (bitmap origin is at the foot).
    func darkenFoot(upTo height: CGFloat, to opacity: CGFloat) {
        let top = min(bounds.height, max(1, height))
        let colors = [
            UIColor(white: 0, alpha: 0).cgColor,
            UIColor(white: 0, alpha: opacity * 0.55).cgColor,
            UIColor(white: 0, alpha: opacity).cgColor,
        ]
        guard
            let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                locations: [0, 0.55, 1])
        else { return }
        context.drawLinearGradient(
            gradient, start: CGPoint(x: 0, y: top), end: .zero, options: [])
    }

    /// Half a point wide, just inside the edge.
    func outline(radius: CGFloat, pointsToPixels: CGFloat, opacity: CGFloat) {
        let line = max(1, pointsToPixels / 2)
        context.addPath(card(radius: radius, inset: line / 2))
        context.setStrokeColor(UIColor(white: 1, alpha: opacity).cgColor)
        context.setLineWidth(line)
        context.strokePath()
    }
}
