import AetherEngine
import SwiftUI
import UIKit

struct AetherVideoSurface: View {
    let controller: AetherPlaybackController
    /// The view on an external screen, which the external display binds itself. Nil on this device.
    var externalSurface: AetherPlayerView?
    /// Where written subtitles sit above the bottom edge.
    var subtitleBottom: CGFloat = 28
    /// Side padding keeping subtitles clear of the screen edges and player controls.
    var subtitleHorizontalInset: CGFloat = 42
    /// Maximum vertical height when controls are visible, keeping subtitles clear of Play/Pause.
    var subtitleMaxHeight: CGFloat? = nil
    /// Fades subtitles while a full bottom drawer (Info, Episodes, Cast, Related) covers the frame.
    var hidesSubtitles = false
    /// Distance from the bottom edge that bottom-anchored bitmap cues shift above while controls show.
    var bitmapBottomLimit: CGFloat = 0
    /// Distance from the bottom edge where the Play/Pause button begins, bounding upward bitmap shifts.
    var bitmapTopLimit: CGFloat? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Subtitles go wherever the picture is.
    private var showsSubtitles: Bool {
        externalSurface != nil || !controller.showsOnExternalDisplay
    }

    var body: some View {
        ZStack {
            if let externalSurface {
                ExternalRenderSurface(view: externalSurface)
            } else {
                AetherRenderSurface(controller: controller)
            }
            if !controller.pictureInPictureState.isPresented, showsSubtitles {
                GeometryReader { geometry in
                    let cues = controller.activeSubtitleCues
                    let frameRect = videoRect(in: geometry.size)
                    ForEach(cues) { cue in
                        if case .image(let subtitle) = cue.body {
                            let rect = adjustedBitmapRect(
                                subtitleRect(subtitle, video: frameRect, in: geometry.size), in: geometry.size)
                            Image(decorative: subtitle.cgImage, scale: 1).resizable()
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)
                                .opacity(hidesSubtitles ? 0 : 1)
                        }
                    }
                    if controller.usesSourceSubtitleStyle {
                        let blocks = SourceSubtitleParser.parse(cues: cues, header: controller.activeASSHeader)
                        if !blocks.isEmpty {
                            SourceSubtitleOverlay(
                                blocks: blocks,
                                videoRect: frameRect,
                                containerSize: geometry.size,
                                subtitleBottom: subtitleBottom,
                                subtitleHorizontalInset: subtitleHorizontalInset,
                                subtitleMaxHeight: subtitleMaxHeight,
                                hidesSubtitles: hidesSubtitles,
                                fontRegistry: controller.subtitleFontRegistry,
                                fontRevision: controller.subtitleFontRevision
                            )
                        }
                    } else {
                        let style = controller.captionStyle
                        // A TV is seen from across the room, so its text grows with the screen.
                        let baseSize: CGFloat =
                            externalSurface == nil ? 22 : max(22, geometry.size.height * 0.045)
                        let styledText = style.attributedText(for: cues, baseFontSize: baseSize)
                        if !styledText.characters.isEmpty {
                            VStack {
                                Spacer(minLength: 0)
                                StyledCaptionBlock(text: styledText, style: style)
                                    .minimumScaleFactor(0.75)
                                    .frame(maxHeight: subtitleMaxHeight, alignment: .bottom)
                                    .padding(.horizontal, subtitleHorizontalInset)
                                    .padding(.bottom, subtitleBottom)
                                    .opacity(hidesSubtitles ? 0 : 1)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
                .allowsHitTesting(false)
                .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: subtitleBottom)
                .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: subtitleHorizontalInset)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: hidesSubtitles)
            }
        }
    }

    /// Shifts bottom-region bitmap cues (PGS/VobSub) cleanly above the timeline bar while controls show,
    /// leaving top-anchored signs untouched.
    private func adjustedBitmapRect(_ rect: CGRect, in size: CGSize) -> CGRect {
        guard bitmapBottomLimit > 0 else { return rect }
        let maxAllowedY = size.height - bitmapBottomLimit
        guard rect.maxY > maxAllowedY else { return rect }
        var shifted = rect
        var targetMaxY = maxAllowedY
        if let bitmapTopLimit {
            let playButtonBottomY = size.height - bitmapTopLimit
            let available = maxAllowedY - playButtonBottomY
            if available > 12, shifted.height > available {
                let scale = available / shifted.height
                let newWidth = shifted.width * scale
                let newHeight = shifted.height * scale
                shifted = CGRect(
                    x: shifted.midX - newWidth / 2, y: targetMaxY - newHeight,
                    width: newWidth, height: newHeight)
                return shifted
            }
            targetMaxY = max(maxAllowedY, playButtonBottomY + shifted.height)
        }
        shifted.origin.y = max(12, targetMaxY - shifted.height)
        return shifted
    }

    private func videoRect(in size: CGSize) -> CGRect {
        let ratio = controller.videoAspect > 0 ? controller.videoAspect : 16 / 9
        let scale =
            controller.fillsScreen
            ? max(size.width / ratio, size.height) : min(size.width / ratio, size.height)
        let video = CGSize(width: scale * ratio, height: scale)
        return CGRect(
            x: (size.width - video.width) / 2,
            y: (size.height - video.height) / 2,
            width: video.width,
            height: video.height)
    }

    private func subtitleRect(_ subtitle: SubtitleImage, video: CGRect, in size: CGSize) -> CGRect {
        let canvasHeight =
            subtitle.canvasSize.width > 0
            ? video.width * subtitle.canvasSize.height / subtitle.canvasSize.width : video.height
        return CGRect(
            x: video.minX + subtitle.position.minX * video.width,
            y: (size.height - canvasHeight) / 2 + subtitle.position.minY * canvasHeight,
            width: subtitle.position.width * video.width, height: subtitle.position.height * canvasHeight)
    }
}

private struct AetherRenderSurface: UIViewRepresentable {
    let controller: AetherPlaybackController

    func makeUIView(context: Context) -> AetherPlayerView {
        let view = AetherPlayerView(frame: .zero)
        controller.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: AetherPlayerView, context: Context) {}
}

/// The external screen's view. ExternalDisplay binds it to the engine, so this only places it.
private struct ExternalRenderSurface: UIViewRepresentable {
    let view: AetherPlayerView

    func makeUIView(context: Context) -> AetherPlayerView { view }

    func updateUIView(_ uiView: AetherPlayerView, context: Context) {}
}
