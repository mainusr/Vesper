import SwiftUI
import VesperCore

/// A season's episodes in a row, which opens on the one to watch next.
struct EpisodeShelf: View {
    let media: MediaItem
    let episodes: [Episode]
    var initialEpisodeID: String? = nil
    let play: (Episode) -> Void
    var chooseOnline: ((Episode) -> Void)? = nil
    var download: ((Episode) -> Void)? = nil
    var canMarkPreviousWatched: ((Episode) -> Bool)? = nil
    var markPreviousWatched: ((Episode) -> Void)? = nil
    let showDescription: (Episode) -> Void
    @State private var prefetch = ArtworkPrefetchState()
    private var card = EpisodeCardMetrics()

    private var artworkItems: [MediaItem] {
        episodes.map {
            MediaItem(
                id: $0.id, type: "episode", name: $0.displayTitle,
                poster: $0.thumbnail ?? media.background ?? media.poster)
        }
    }

    private var artworkSizes: [URL: ArtworkDecodeSize] {
        var sizes: [URL: ArtworkDecodeSize] = [:]
        for episode in episodes {
            guard let url = DownloadFiles.artworkURL(episode.thumbnail ?? media.background ?? media.poster),
                let size = card.picture(for: episode.overview)
            else { continue }
            sizes[url] = size
        }
        return sizes
    }

    var body: some View {
        let artwork = artworkItems
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: EpisodeCardLayout.spacing) {
                ForEach(episodes) { episode in
                    EpisodeCard(
                        media: media, episode: episode,
                        play: { play(episode) }, showDescription: { showDescription(episode) },
                        chooseOnline: chooseOnline.map { action in { action(episode) } },
                        download: download.map { action in { action(episode) } },
                        canMarkPreviousWatched: canMarkPreviousWatched.map { check in { check(episode) } },
                        markPreviousWatched: markPreviousWatched.map { action in { action(episode) } }
                    )
                    .id(episode.id)
                    .onAppear { prefetch.visibility(true, key: "episode:" + episode.id, items: artwork) }
                    .onDisappear {
                        prefetch.visibility(false, key: "episode:" + episode.id, items: artwork)
                    }
                }
            }.scrollTargetLayout()
        }
        .snapsToCards(margin: Design.pageMargin, stride: card.layout.width + EpisodeCardLayout.spacing)
        .opensOnCard(episodes.first { $0.id == initialEpisodeID }?.id, glides: true)
        .defaultScrollAnchor(.leading, for: .initialOffset)
        .appScrollEdges()
        .onScrollVisibilityChange(threshold: 0.01) { prefetch.isVisible = $0 }
        .modifier(CardShelfPrefetch(prefetch: prefetch, artwork: artwork, size: card.picture, sizes: artworkSizes))
        .onDisappear { prefetch.reset() }
    }
}

/// Same footprint as `EpisodeShelf`, shown while a season's episodes load.
struct EpisodeShelfPlaceholder: View {
    private var card = EpisodeCardMetrics()

    var body: some View {
        let layout = card.layout
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: EpisodeCardLayout.spacing) {
                ForEach(0..<8, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: EpisodeCardLayout.cornerRadius, style: .continuous)
                        .fill(Design.skeleton)
                        .frame(width: layout.width, height: layout.height)
                }
            }.skeletonPulse()
        }
        .contentMargins(.horizontal, Design.pageMargin, for: .scrollContent)
        .scrollIndicators(.hidden).scrollDisabled(true)
        .accessibilityElement().accessibilityLabel("Loading episodes")
    }
}
