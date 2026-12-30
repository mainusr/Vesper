import SwiftUI
import VesperCore

private struct ArtworkPrefetchModifier: ViewModifier {
    /// Coming up next: made ready to show.
    let urls: [URL]
    /// Further away: only downloaded.
    let later: [URL]
    let size: ArtworkDecodeSize?
    /// Per-URL size overrides when cards in one row have distinct finishes (such as episode captions).
    let sizes: [URL: ArtworkDecodeSize]
    /// Made once the row appears. This modifier is built again each time the row scrolls on.
    @State private var loaders: Loaders?

    @MainActor private struct Loaders {
        let next: ArtworkPrefetchController
        let later: ArtworkPrefetchController

        init(size: ArtworkDecodeSize?, sizes: [URL: ArtworkDecodeSize]) {
            next = ArtworkPrefetchController(limit: 3) { url in
                _ = try? await ArtworkPipeline.shared.image(
                    for: url, size: sizes[url] ?? size, priority: .prefetch)
            }
            later = ArtworkPrefetchController(limit: 2) { url in
                await ArtworkPipeline.shared.download(url, size: sizes[url] ?? size)
            }
        }

        func cancel() {
            next.cancel()
            later.cancel()
        }
    }

    func body(content: Content) -> some View {
        content
            .onAppear(perform: start)
            .onChange(of: urls) { _, urls in loaders?.next.update(urls) }
            .onChange(of: later) { _, later in loaders?.later.update(later) }
            .onChange(of: size) { if loaders != nil { start() } }
            .onChange(of: sizes) { if loaders != nil { start() } }
            .onDisappear {
                loaders?.cancel()
                loaders = nil
            }
    }

    private func start() {
        loaders?.cancel()
        let loaders = Loaders(size: size, sizes: sizes)
        loaders.next.update(urls)
        loaders.later.update(later)
        self.loaders = loaders
    }
}

private struct TitlePagePreparation: ViewModifier {
    @Environment(AppStore.self) private var store
    let items: [MediaItem]

    func body(content: Content) -> some View {
        content.task(id: items.map(\.key)) {
            // A pause, so titles only passed over aren't fetched, nor their posters read, between one
            // flick and the next.
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await UserIdle.untilNotTracking()
            guard !Task.isCancelled else { return }
            await store.prepareTitlePages(items)
        }
    }
}

extension View {
    /// Readies these titles' pages in the background, so they open with their artwork shown.
    func preparesTitlePages(_ items: [MediaItem]) -> some View {
        modifier(TitlePagePreparation(items: items))
    }

    func prefetchArtwork(
        _ urls: [URL], size: ArtworkDecodeSize? = nil, sizes: [URL: ArtworkDecodeSize] = [:],
        later: [URL] = []
    ) -> some View {
        modifier(ArtworkPrefetchModifier(urls: urls, later: later, size: size, sizes: sizes))
    }
}
