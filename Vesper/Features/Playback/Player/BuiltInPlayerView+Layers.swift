import SwiftUI
import VesperCore

/// The video and everything over it.
extension BuiltInPlayerView {
    /// Back to front.
    func layers(size: CGSize, videoCenter: CGPoint, bottomInset: CGFloat, horizontalInset: CGFloat) -> some View {
        let margins = margins(size)
        return ZStack {
            Color.black.ignoresSafeArea()
            hiddenHelpers
            video(
                size: size, videoCenter: videoCenter, margins: margins,
                bottomInset: bottomInset, horizontalInset: horizontalInset)
            // The first picture fades in from black.
            ZStack {
                if !controller.hasPicture { Color.black.transition(.opacity) }
            }
            .ignoresSafeArea().allowsHitTesting(false)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: controller.hasPicture)
            if let screen = controller.externalScreen, controller.error == nil {
                ExternalScreenNote(screen: screen).transition(.opacity)
            }
            if controlsVisible, controller.error == nil {
                Color.black.opacity(section == nil ? 0.2 : 0.65).ignoresSafeArea().allowsHitTesting(false)
                    .transition(.opacity)
            }
            if let error = controller.error {
                failure(error, margins: margins).transition(.opacity)
            } else if controlsVisible {
                controls(size: size, videoCenter: videoCenter).transition(.opacity)
            }
            if isWaiting, !controlsVisible, controller.error == nil {
                ProgressView().controlSize(.large).position(videoCenter)
                    .allowsHitTesting(false).transition(.opacity)
            }
            notes(margins)
            if controller.error == nil { levels(size: size, margins: margins) }
            VStack {
                if controller.isBoosting {
                    Text("2×").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .glassEffect(.regular, in: .capsule).transition(appearing(from: .top))
                }
                Spacer()
            }
            .padding(.top, margins.top + 60).allowsHitTesting(false)
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: controller.isBoosting)
        }
    }

    /// UIKit views that do their work without being seen. The system's volume slider has to stay on
    /// screen at a usable size, or iOS shows its own volume display instead.
    @ViewBuilder private var hiddenHelpers: some View {
        SystemVolumeAttachment(adjustments: adjustments)
            .frame(width: 160, height: 20)
            .allowsHitTesting(false).accessibilityHidden(true)
        adjustmentCapture.frame(width: 1, height: 1)
            .allowsHitTesting(false).accessibilityHidden(true)
        holdCapture.frame(width: 1, height: 1)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    /// Subtitles sit cleanly at the bottom while watching, then glide up right above the timeline bar
    /// when controls show, staying spaced from both the timeline and the Play/Pause button.
    private func video(
        size: CGSize, videoCenter: CGPoint, margins: PlayerMargins,
        bottomInset: CGFloat, horizontalInset: CGFloat
    ) -> some View {
        let showControls = controlsVisible && controller.error == nil
        let sectionOpen = showControls && section != nil
        let restingBottom = max(bottomInset, 16) + 12
        let timelineClearance = bottomInset + margins.aboveTimeline
        let subtitleBottom = showControls && !sectionOpen ? timelineClearance : restingBottom
        let subtitleSideInset =
            showControls && !sectionOpen
            ? max(42, horizontalInset + margins.side + 58)
            : max(42, horizontalInset + 16)
        // Distance from the full-screen bottom to the bottom edge of the 92pt Play/Pause button.
        let transportBottom =
            size.height + bottomInset - Self.transportCenter(for: size, videoCenter: videoCenter).y - 46
        let subtitleMaxHeight: CGFloat? =
            showControls && !sectionOpen
            ? max(28, transportBottom - timelineClearance - 8) : nil
        return AetherVideoSurface(
            controller: controller,
            subtitleBottom: subtitleBottom,
            subtitleHorizontalInset: subtitleSideInset,
            subtitleMaxHeight: subtitleMaxHeight,
            hidesSubtitles: sectionOpen,
            bitmapBottomLimit: showControls && !sectionOpen ? timelineClearance : 0,
            bitmapTopLimit: showControls && !sectionOpen ? transportBottom - 8 : nil
        )
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }

    /// Skip Intro, or for a movie with a scene after the credits a quiet note, so nobody leaves early.
    ///
    /// It sits on the timeline's start, and comes down to the timeline's place while that is hidden.
    private func notes(_ margins: PlayerMargins) -> some View {
        let bottom = controlsVisible ? margins.onTimeline : margins.bottom + 12
        return VStack {
            Spacer()
            note
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.horizontal, margins.side).padding(.bottom, bottom)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: skipTarget?.kind)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: showsPostCredits)
    }

    private var showsPostCredits: Bool {
        postCreditsAhead && section == nil && controller.error == nil && !controller.hasEnded
    }

    /// How something small comes up over the video, and goes.
    func appearing(from edge: UnitPoint) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85, anchor: edge))
    }

    @ViewBuilder private var note: some View {
        if let skipTarget {
            SkipButton(kind: skipTarget.kind) {
                Haptics.play(.medium)
                controller.endBoost()
                controller.seek(fraction: skipTarget.fraction)
                revealControls()
            }
            .playbackControl().transition(appearing(from: .bottomLeading))
        } else if showsPostCredits {
            Label("Scene after the credits", systemImage: "popcorn")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16).padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
                .allowsHitTesting(false).transition(appearing(from: .bottomLeading))
        }
    }

    /// The volume panel and the brightness sun, which can show with or without the controls.
    @ViewBuilder private func levels(size: CGSize, margins: PlayerMargins) -> some View {
        PlayerVolumePanel(
            adjustments: adjustments, controlsVisible: controlsVisible, width: volumeWidth(size)
        ) { held in
            if held { hideTask?.cancel() } else { scheduleHide() }
        }
        .playbackControl()
        .padding(.top, margins.top).padding(.trailing, margins.side)
        .frame(width: size.width, height: size.height, alignment: .topTrailing)
        PlayerBrightnessIndicator(adjustments: adjustments)
            .padding(.top, margins.top + (controlsVisible && margins.isNarrow ? 56 : 4))
            .frame(width: size.width, height: size.height, alignment: .top)
    }

    /// What went wrong, with the close button where it always is.
    private func failure(_ message: String, margins: PlayerMargins) -> some View {
        var card = PlaybackFailureCard(
            message: message, otherPlayers: players.filter { !$0.isInternal },
            retry: {
                // Reopen here, where it was; only if the player can't is it started over.
                if controller.retry() { revealControls() } else { switchPlayer(.aether) }
            },
            openIn: switchPlayer,
            chooseSource: request.onChooseSource.map { choose in
                {
                    choose()
                    close()
                }
            })
        let tall = card
        card.isShort = true
        // A phone on its side can be too short for the buttons under each other, or with large text for
        // any of it.
        return ViewThatFits(in: .vertical) {
            tall
            card
            ScrollView { card }.scrollIndicators(.hidden)
        }
        .playbackControl().padding(.vertical, 12).padding(.horizontal, margins.side)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            HStack { closeButton }.modifier(WindowControlsClearance())
                .padding(.horizontal, margins.side).padding(.top, margins.top)
        }
    }
}

/// Says where the video is while a TV or display has it.
private struct ExternalScreenNote: View {
    let screen: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "tv").font(.system(size: 44, weight: .light))
            Text("Playing on \(screen)").font(.headline)
        }
        .foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center).padding(24)
        .allowsHitTesting(false)
    }
}

private struct SkipButton: View {
    let kind: SegmentSkip.Kind
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(kind == .recap ? "Skip Recap" : "Skip Intro", systemImage: "forward.end.fill")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// What went wrong, and what can be done about it.
private struct PlaybackFailureCard: View {
    let message: String
    let otherPlayers: [VideoPlayer]
    let retry: () -> Void
    let openIn: (VideoPlayer) -> Void
    /// Nil for a download, which has no other source to choose.
    let chooseSource: (() -> Void)?
    /// The buttons go side by side.
    var isShort = false

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "play.slash").font(.largeTitle)
            Text("Unable to Play").font(.title2.bold())
            Text(message).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
            let layout =
                isShort ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 20))
            layout { buttons }.lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(28).frame(maxWidth: 480)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 32))
    }

    @ViewBuilder private var buttons: some View {
        Button("Try Again", action: retry).buttonStyle(.glassProminent).foregroundStyle(.black)
        if !otherPlayers.isEmpty {
            Menu(isShort ? "Other Player" : "Open in Another Player") {
                ForEach(otherPlayers) { player in
                    Button("Open in \(player.title)") { openIn(player) }
                }
            }
            .buttonStyle(.glass)
        }
        if let chooseSource {
            Button(isShort ? "Other Source" : "Choose Another Source", action: chooseSource)
                .buttonStyle(.glass)
        }
    }
}
