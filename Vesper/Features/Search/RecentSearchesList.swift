import SwiftUI
import VesperCore

/// Titles opened from search lately, shown under the search field once it is tapped.
struct RecentSearchesList: View {
    @Binding var recent: RecentSearches
    let open: (MediaItem) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Side by side on a wide window.
    private var columns: [GridItem] {
        sizeClass == .regular
            ? [GridItem(.adaptive(minimum: 340), spacing: 32)] : [GridItem(.flexible())]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Recently Searched").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Clear") {
                    Haptics.play(.light)
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { recent = RecentSearches() }
                }
                .font(.subheadline).accessibilityLabel("Clear recent searches")
            }
            .padding(.bottom, 8)
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(recent.items, id: \.key) { item in
                    RecentSearchRow(
                        item: item, isLast: item.key == recent.items.last?.key, open: { open(item) },
                        remove: {
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { recent.remove(item) }
                        })
                }
            }
        }
    }
}

private struct RecentSearchRow: View {
    let item: MediaItem
    let isLast: Bool
    let open: () -> Void
    let remove: () -> Void
    @Environment(\.displayScale) private var displayScale

    /// "Show · Thriller", or "Movie · Action · 1963".
    private var detail: String {
        let year = item.type == "movie" ? item.releaseInfo.map { String($0.prefix { $0.isNumber }) } : nil
        return [item.typeLabel, item.genres?.first, year]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            let thumbnailShape = RoundedRectangle(cornerRadius: Design.thumbnailCornerRadius, style: .continuous)
            Artwork(
                url: item.poster, decodeSize: ArtworkDecodeSize(width: 48, height: 72, scale: displayScale)
            )
            .frame(width: 48, height: 72).clipShape(thumbnailShape)
            .overlay {
                thumbnailShape.strokeBorder(.white.opacity(Design.cardBorderOpacity), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).foregroundStyle(.primary).lineLimit(2)
                    Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    MediaMenuActions(item: item)
                    Button("Remove from Recents", systemImage: "minus.circle", action: remove)
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(.secondary)
                        .frame(
                            width: Design.minimumHitTarget, height: Design.minimumHitTarget,
                            alignment: .trailing
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Options for \(item.name)")
            }
            .frame(height: 92)
            .overlay(alignment: .bottom) { if !isLast { Divider() } }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .accessibilityElement(children: .contain).accessibilityAction(.default, open)
    }
}
