import AetherEngine
import SwiftUI
import UIKit

struct AetherVideoSurface: View {
    let controller: AetherPlaybackController
    /// The view on an external screen, which the external display binds itself. Nil on this device.
    var externalSurface: AetherPlayerView?
    /// How much of the bottom the player's controls cover. Subtitles shift above this bar while visible.
    var controlsHeight: CGFloat = 0
    /// Where written subtitles always sit, above the bottom.
    var subtitleBottom: CGFloat = 28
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
                    ForEach(cues) { cue in
                        if case .image(let subtitle) = cue.body {
                            let rect = subtitleRect(subtitle, size: geometry.size)
                            let maxBottom = geometry.size.height - controlsHeight
                            let lift = controlsHeight > 0 && rect.maxY > maxBottom
                                ? rect.maxY - maxBottom : 0
                            let adjustedMidY = max(rect.height / 2 + 8, rect.midY - lift)
                            Image(decorative: subtitle.cgImage, scale: 1).resizable()
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: adjustedMidY)
                        }
                    }
                    if controller.usesStyledSubtitles {
                        StyledSubtitleOverlay(
                            cues: cues,
                            styleSheet: controller.activeASSStyleSheet,
                            fontRegistry: controller.fontRegistry,
                            fontGeneration: controller.embeddedFontGeneration,
                            videoAspect: controller.videoAspect,
                            fillsScreen: controller.fillsScreen,
                            controlsHeight: controlsHeight,
                            subtitleBottom: subtitleBottom,
                            isExternalDisplay: externalSurface != nil
                        )
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    } else {
                        let text = plainSubtitleText(from: cues, isASS: controller.activeASSStyleSheet != nil)
                        if !text.isEmpty {
                            VStack {
                                Spacer()
                                // A TV is seen from across the room, so its text grows with the screen.
                                let size: CGFloat =
                                    externalSurface == nil ? 22 : max(22, geometry.size.height * 0.045)
                                Text(text).font(.system(size: size, weight: .medium)).multilineTextAlignment(
                                    .center
                                )
                                .foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                                .padding(.horizontal, 42)
                                .padding(.bottom, max(subtitleBottom, controlsHeight))
                            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }.allowsHitTesting(false)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: controlsHeight)
            }
        }
    }

    private func plainSubtitleText(from cues: [SubtitleCue], isASS: Bool) -> String {
        cues.compactMap { cue -> String? in
            guard let raw = cue.text else { return nil }
            return isASS ? ASSEventParser.plainText(fromRawEventText: raw) : raw
        }.joined(separator: "\n")
    }

    private func subtitleRect(_ subtitle: SubtitleImage, size: CGSize) -> CGRect {
        let ratio = controller.videoAspect > 0 ? controller.videoAspect : 16 / 9
        let scale =
            controller.fillsScreen
            ? max(size.width / ratio, size.height) : min(size.width / ratio, size.height)
        let video = CGSize(width: scale * ratio, height: scale)
        let canvasHeight =
            subtitle.canvasSize.width > 0
            ? video.width * subtitle.canvasSize.height / subtitle.canvasSize.width : video.height
        return CGRect(
            x: (size.width - video.width) / 2 + subtitle.position.minX * video.width,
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
