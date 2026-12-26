"""Small, fail-closed patches for checksum-pinned AetherEngine 7.83.1.

The software path's clock patch (AudioOutput.setRate) was retired with 7.75.0: upstream now skips a
repeated rate and reads and sets the synchronizer time together under its lock, after which it logs.
"""
from pathlib import Path


PATCHES = [
    (
        "Sources/AetherEngine/Native/NativeAVPlayerHost.swift",
        """        if value != 0 { avPlayer.defaultRate = value }
        avPlayer.rate = value
""",
        """        if value != 0, avPlayer.defaultRate != value { avPlayer.defaultRate = value }
        // Finlay: an in-flight speed change should consume the existing buffer immediately.
        // Keep AVPlayer's normal waiting policy for startup, resume and genuine starvation.
        if value > 0, avPlayer.timeControlStatus == .playing,
           avPlayer.currentItem?.status == .readyToPlay {
            guard avPlayer.rate != value else { return }
            avPlayer.playImmediately(atRate: value)
        } else {
            avPlayer.rate = value
        }
""",
    ),
    (
        "Sources/AetherEngine/Renderer/SubtitleFrameCompositor.swift",
        """    private var styleObservation: SubtitleCaptionStyle.Observation?

    private lazy var ciContext = CIContext(options: [.cacheIntermediates: false])""",
        """    private var styleObservation: SubtitleCaptionStyle.Observation?
    private var customRenderer: (@Sendable ([SubtitleCue], CGFloat, CGFloat) -> CGImage?)?
    private var customRendererRevision: Int = 0

    func setCustomRenderer(_ renderer: (@Sendable ([SubtitleCue], CGFloat, CGFloat) -> CGImage?)?) {
        lock.lock()
        customRenderer = renderer
        customRendererRevision &+= 1
        cachedKey = nil
        cachedOverlay = nil
        lock.unlock()
    }

    private lazy var ciContext = CIContext(options: [.cacheIntermediates: false])""",
    ),
    (
        "Sources/AetherEngine/Renderer/SubtitleFrameCompositor.swift",
        """        let cues: [Cue]
        let width: Int
        let height: Int
        let style: SubtitleCaptionStyle
    }

    /// Render thread. Returns the input buffer untouched on passthrough or ANY failure.
    func composite(_ buffer: CVPixelBuffer, ptsSeconds: Double) -> CVPixelBuffer {
        lock.lock()
        let enabled = self.enabled
        let cues = self.cues
        let delay = self.delaySeconds
        let style = self.style
        lock.unlock()
        guard enabled else { return buffer }

        let active = Self.activeCues(in: cues, at: ptsSeconds, delaySeconds: delay)
        guard !active.isEmpty else {
            lock.lock(); cachedKey = nil; cachedOverlay = nil; lock.unlock()
            return buffer
        }

        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let overlay: CIImage
        let key = OverlayKey(cues: active.map(OverlayKey.Cue.init), width: width, height: height, style: style)
        lock.lock()
        let cacheHit = cachedKey == key ? cachedOverlay : nil
        lock.unlock()
        if let cacheHit {
            overlay = cacheHit
        } else {
            guard let rendered = Self.renderOverlay(for: active, frameWidth: CGFloat(width), frameHeight: CGFloat(height),
                                                     style: style) else {""",
        """        let cues: [Cue]
        let width: Int
        let height: Int
        let style: SubtitleCaptionStyle
        let customRevision: Int
    }

    /// Render thread. Returns the input buffer untouched on passthrough or ANY failure.
    func composite(_ buffer: CVPixelBuffer, ptsSeconds: Double) -> CVPixelBuffer {
        lock.lock()
        let enabled = self.enabled
        let cues = self.cues
        let delay = self.delaySeconds
        let style = self.style
        let customRenderer = self.customRenderer
        let customRevision = self.customRendererRevision
        lock.unlock()
        guard enabled else { return buffer }

        let active = Self.activeCues(in: cues, at: ptsSeconds, delaySeconds: delay)
        guard !active.isEmpty else {
            lock.lock(); cachedKey = nil; cachedOverlay = nil; lock.unlock()
            return buffer
        }

        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let overlay: CIImage
        let key = OverlayKey(
            cues: active.map(OverlayKey.Cue.init), width: width, height: height,
            style: style, customRevision: customRevision)
        lock.lock()
        let cacheHit = cachedKey == key ? cachedOverlay : nil
        lock.unlock()
        if let cacheHit {
            overlay = cacheHit
        } else {
            let customImage: CGImage? = customRenderer.flatMap { $0(active, CGFloat(width), CGFloat(height)) }
            guard let rendered = customImage
                ?? Self.renderOverlay(for: active, frameWidth: CGFloat(width), frameHeight: CGFloat(height),
                                      style: style) else {""",
    ),
    (
        "Sources/AetherEngine/Native/SoftwarePlaybackHost.swift",
        """import Foundation
import AVFoundation
import CoreMedia""",
        """import Foundation
import AVFoundation
import CoreGraphics
import CoreMedia""",
    ),
    (
        "Sources/AetherEngine/Native/SoftwarePlaybackHost.swift",
        """    /// SW-PiP Phase C: engine-fed cue mirror + PiP gate for the renderer's frame compositor.
    func updateSubtitleCompositor(cues: [SubtitleCue], enabled: Bool, delaySeconds: Double) {
        renderer.subtitleCompositor.update(cues: cues, enabled: enabled, delaySeconds: delaySeconds)
    }

    // MARK: - Internals""",
        """    /// SW-PiP Phase C: engine-fed cue mirror + PiP gate for the renderer's frame compositor.
    func updateSubtitleCompositor(cues: [SubtitleCue], enabled: Bool, delaySeconds: Double) {
        renderer.subtitleCompositor.update(cues: cues, enabled: enabled, delaySeconds: delaySeconds)
    }

    func setSubtitleCompositorRenderer(_ customRenderer: (@Sendable ([SubtitleCue], CGFloat, CGFloat) -> CGImage?)?) {
        renderer.subtitleCompositor.setCustomRenderer(customRenderer)
    }

    // MARK: - Internals""",
    ),
    (
        "Sources/AetherEngine/AetherEngine.swift",
        """    public var nativeAudioSessionActivationEnabled = false

    /// Keep a paused video session through background suspension instead of releasing its pipeline.""",
        """    public var nativeAudioSessionActivationEnabled = false

    /// Optional custom styled-subtitle renderer for software PiP frames; nil uses the default look.
    public var softwarePiPSubtitleRenderer: (@Sendable ([SubtitleCue], CGFloat, CGFloat) -> CGImage?)? {
        didSet { softwareHost?.setSubtitleCompositorRenderer(softwarePiPSubtitleRenderer) }
    }

    /// Keep a paused video session through background suspension instead of releasing its pipeline.""",
    ),
    (
        "Sources/AetherEngine/AetherEngine+Loading.swift",
        """        softwarePiPSource = SoftwarePiPSource(layer: host.displayLayer, isLive: isLive, engine: self)
        // SW-PiP Phase C: mirror the published cues (primary + secondary) into the renderer's frame""",
        """        softwarePiPSource = SoftwarePiPSource(layer: host.displayLayer, isLive: isLive, engine: self)
        host.setSubtitleCompositorRenderer(softwarePiPSubtitleRenderer)
        // SW-PiP Phase C: mirror the published cues (primary + secondary) into the renderer's frame""",
    ),
]


def apply_rate_patches(destination: Path):
    # Validate every replacement before writing any. A dependency update must be reviewed,
    # not silently patched with offsets or an approximate match. Cache hits are idempotent.
    staged: dict[Path, str] = {}
    for relative, before, after in PATCHES:
        path = destination / relative
        contents = staged[path] if path in staged else path.read_text()
        if contents.count(after) == 1 and before not in contents:
            continue
        if contents.count(before) != 1 or after in contents:
            raise RuntimeError(f"Aether rate patch no longer matches {relative}; review the pinned source.")
        staged[path] = contents.replace(before, after, 1)
    for path, contents in staged.items():
        path.write_text(contents)
