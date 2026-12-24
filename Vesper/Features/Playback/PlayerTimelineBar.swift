import SwiftUI
import VesperCore

/// Elapsed time, scrubber and remaining time. Kept separate so the clock redraws only the bar.
struct PlayerTimelineBar: View {
    let controller: AetherPlaybackController
    let scrubbing: Bool
    let scrubFraction: Double
    let onScrub: (Double) -> Void
    let onCommit: (Double?) -> Void
    let onAdjust: (Double) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(timeLabel(displayedElapsed)).fixedSize()
                .accessibilityHidden(true)
            PlayerScrubber(
                progress: scrubbing ? scrubFraction : controller.timeline.progress,
                isEnabled: controller.timeline.isSeekable, isEditing: scrubbing,
                elapsedLabel: timeLabel(displayedElapsed),
                onScrub: onScrub, onCommit: onCommit, onAdjust: onAdjust)
            Text(
                controller.timeline.duration > 0
                    ? "−" + timeLabel(max(0, controller.timeline.duration - displayedElapsed))
                    : controller.isBuffering ? "−−:−−" : "LIVE"
            )
            .fixedSize().accessibilityHidden(true)
        }
        .font(.system(size: 15, weight: .medium)).monospacedDigit()
        .foregroundStyle(.white.opacity(0.65))
        .padding(.horizontal, 16)
        .glassEffect(.clear, in: .capsule)
    }

    private var displayedElapsed: Double {
        scrubbing ? scrubFraction * controller.timeline.duration : controller.timeline.elapsed
    }

    private func timeLabel(_ seconds: Double) -> String {
        let label = PlaybackTimeline.label(seconds: seconds)
        return label.count == 4 ? "0" + label : label
    }
}

/// Native iOS AVPlayerViewController-style relative scrubber:
/// touching down anchors at the current playback position instead of jumping to the finger,
/// horizontal dragging scrubs forward/backward relatively, and dragging vertically away from the
/// bar slows the scrubbing rate for fine precision (half, quarter, and fine speed).
private struct PlayerScrubber: View {
    let progress: Double
    let isEnabled: Bool
    let isEditing: Bool
    let elapsedLabel: String
    let onScrub: (Double) -> Void
    let onCommit: (Double?) -> Void
    let onAdjust: (Double) -> Void
    @GestureState private var dragging = false
    @State private var lastFraction: Double = 0
    @State private var lastLocationX: CGFloat?
    @State private var didScrub = false
    @State private var committed = false
    @State private var atEdge = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(.white.opacity(0.95))
                    .frame(width: geometry.size.width * min(1, max(0, progress)))
            }
            .frame(height: isEditing ? 10 : 8).clipShape(Capsule())
            .frame(height: 44).contentShape(Rectangle())
            .animation(.easeOut(duration: 0.12), value: isEditing)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { value in
                        guard isEnabled, geometry.size.width > 0 else { return }
                        committed = false
                        if let previousX = lastLocationX {
                            let deltaX = value.location.x - previousX
                            lastLocationX = value.location.x
                            let speed = scrubbingSpeed(verticalDistance: abs(value.location.y - 22))
                            let deltaFraction = Double(deltaX / geometry.size.width) * speed
                            if abs(deltaX) > 0.25 { didScrub = true }
                            lastFraction = min(1, max(0, lastFraction + deltaFraction))
                            // A hard stop when a drag reaches the start or end, but not when it starts there.
                            let edge = lastFraction == 0 || lastFraction == 1
                            if edge, !atEdge, didScrub { Haptics.play(.limit) }
                            atEdge = edge
                        } else {
                            // Anchor at the current playhead instead of jumping to the touch location.
                            lastFraction = min(1, max(0, progress))
                            lastLocationX = value.location.x
                            didScrub = false
                            atEdge = lastFraction == 0 || lastFraction == 1
                        }
                        onScrub(lastFraction)
                    }
                    .onEnded { _ in
                        guard isEnabled else { return }
                        committed = true
                        let target = didScrub ? lastFraction : nil
                        resetGestureState()
                        onCommit(target)
                    }
            )
            .onChange(of: dragging) { _, active in
                // Gesture cancellation must release the auto-hide lock as well.
                if !active, isEditing, !committed {
                    let target = didScrub ? lastFraction : nil
                    resetGestureState()
                    onCommit(target)
                }
            }
        }
        .frame(height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue(elapsedLabel)
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            switch direction {
            case .increment: onAdjust(10)
            case .decrement: onAdjust(-10)
            @unknown default: break
            }
        }
    }

    private func resetGestureState() {
        lastLocationX = nil
        didScrub = false
        atEdge = false
    }

    /// Matches iOS AVPlayerViewController's vertical variable-speed scrubbing bands.
    private func scrubbingSpeed(verticalDistance: CGFloat) -> Double {
        switch verticalDistance {
        case ..<48: return 1.0
        case ..<104: return 0.5
        case ..<164: return 0.25
        default: return 0.1
        }
    }
}
