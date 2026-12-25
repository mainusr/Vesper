import Foundation
import VesperCore

/// What has been watched, and keeping it in step with Trakt and SIMKL.
extension AppStore {
    func isWatched(_ item: MediaItem, episode: Episode? = nil) -> Bool {
        history.isWatched(item, episode: episode)
    }

    func setWatched(_ watched: Bool, for item: MediaItem, episode: Episode? = nil) {
        let revision = trakt.connectionRevision
        let simklRevision = simkl.connectionRevision
        let simklConnected = simkl.isConnected
        let saved = history.setWatched(watched, for: item, episode: episode)
        let change = TraktHistoryChange(
            media: item, videoID: episode?.watchHistoryID(for: item), action: watched ? .watched : .unwatched)
        Task {
            guard await saved.value else { return }
            if simklConnected, simklRevision == simkl.connectionRevision {
                simkl.setWatched(watched, media: item, videoID: episode?.watchHistoryID(for: item))
                Task { await simkl.synchronize(history: history, force: true) }
            }
            if revision == trakt.connectionRevision { trakt.enqueue(change, history: history) }
        }
        userDataChanged()
    }

    /// Marks multiple episodes watched in one batch while keeping local history, Trakt, and SIMKL in sync.
    func markWatched(_ episodes: [Episode], for item: MediaItem) {
        let pending = episodes.filter { !isWatched(item, episode: $0) }
        guard !pending.isEmpty else { return }
        let revision = trakt.connectionRevision
        let simklRevision = simkl.connectionRevision
        let simklConnected = simkl.isConnected
        let work = pending.map { episode in
            (
                episode: episode,
                saved: history.setWatched(true, for: item, episode: episode)
            )
        }
        Task {
            var syncedAny = false
            for entry in work {
                guard await entry.saved.value else { continue }
                let videoID = entry.episode.watchHistoryID(for: item)
                if simklConnected, simklRevision == simkl.connectionRevision {
                    simkl.setWatched(true, media: item, videoID: videoID)
                    syncedAny = true
                }
                if revision == trakt.connectionRevision {
                    let change = TraktHistoryChange(media: item, videoID: videoID, action: .watched)
                    trakt.enqueue(change, history: history)
                }
            }
            if syncedAny, simklRevision == simkl.connectionRevision {
                await simkl.synchronize(history: history, force: true)
            }
        }
        userDataChanged()
    }

    func syncSimkl() async { await simkl.synchronize(history: history, force: true) }

    func connectTrakt() { trakt.startSignIn(history: history) }

    func syncTrakt(force: Bool = false) async { await trakt.synchronize(history: history, force: force) }

    /// Checks that the saved Trakt and SIMKL sign-ins still work, so their status is real.
    func verifyTracking() async {
        async let trakt: Void = trakt.verify()
        async let simkl: Void = simkl.verify()
        _ = await (trakt, simkl)
    }

    func resumeTrakt() async {
        if activeTrackingService == .trakt { await trakt.resume(history: history) }
        if activeTrackingService == .simkl { await simkl.synchronize(history: history) }
    }

    func refreshTraktWatchedEpisodes(for item: MediaItem) async {
        if activeTrackingService == .trakt { await trakt.refreshWatchedEpisodes(for: item, history: history) }
        if activeTrackingService == .simkl { await simkl.synchronize(history: history) }
    }

    func disconnectTrakt() async { await trakt.disconnect(history: history) }
    func removeFromContinueWatching(_ item: MediaItem) {
        history.removeFromContinueWatching(for: item)
        userDataChanged()
    }

    func recordPlayback(media: MediaItem, video: VideoSelection, update: PlaybackProgressUpdate) {
        history.record(media: media, videoID: video.id, subtitle: video.title, update: update)
        WidgetPublisher.shared.scheduleProgress(store: self)
    }

    func scrobble(_ event: TraktScrobbleEvent, media: MediaItem, videoID: String) {
        trakt.receive(event, media: media, videoID: videoID, history: history)
        simkl.receive(event, media: media, videoID: videoID, history: history)
        BackgroundTime.hold("Vesper playback update") { [trakt, simkl] in
            await trakt.flushScrobbles()
            await simkl.flushScrobbles()
        }
    }

    func flushWatchProgress() async { await history.flush() }
}
