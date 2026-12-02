import SwiftUI

/// Standard comic card used by discovery grids.
struct ComicCard: View {
    let comic: ComicSummary

    var body: some View {
        ComicGridCard(comic: comic, showsViews: true)
    }
}

/// Ranking card with configurable category or tag metadata.
struct RankComicCard: View {
    let comic: ComicSummary
    let metadataDisplay: RankMetadataDisplay
    let maxTagCount: Int

    var body: some View {
        ComicGridCard(
            comic: comic,
            metadataDisplay: metadataDisplay,
            maxTagCount: maxTagCount,
            showsViews: true
        )
    }
}

/// Search-result card with query-relevant comic metadata.
struct SearchComicCard: View {
    let comic: ComicSummary

    var body: some View {
        ComicGridCard(comic: comic, showsViews: false)
    }
}

/// Unified proportional grid card so all cards in a row share exact cover
/// proportions, text baselines, and row height across every screen size.
private struct ComicGridCard: View {
    let comic: ComicSummary
    var metadataDisplay: RankMetadataDisplay? = nil
    var maxTagCount: Int = 0
    var showsViews: Bool = true
    @ObservedObject private var localization = AppLocalization.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(ComicGridLayout.coverAspectRatio, contentMode: .fit)
                .overlay {
                    ComicCoverImage(
                        url: comic.thumb.url,
                        contentMode: .fill,
                        maximumPixelDimension: 720
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: ComicGridLayout.coverCornerRadius, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if comic.finished {
                        Text(localization.text("comic.status.finished"))
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.85))
                            .clipShape(Capsule())
                            .padding(6)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("comicCardCover.\(comic.id)")

            Text(comic.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)

            Text(comic.author.isEmpty ? " " : comic.author)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let metadataDisplay, maxTagCount > 0 {
                metadataRow(display: metadataDisplay, limit: maxTagCount)
            }

            HStack(spacing: 8) {
                Label(
                    comic.likesCount.formatted(.number.notation(.compactName)),
                    systemImage: "heart.fill"
                )
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.pink)
                .lineLimit(1)

                if showsViews {
                    Label(
                        comic.totalViews.formatted(.number.notation(.compactName)),
                        systemImage: "eye.fill"
                    )
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.blue)
                    .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("comicGridCard.\(comic.id)")
    }

    private func metadataRow(display: RankMetadataDisplay, limit: Int) -> some View {
        let values = display == .tags ? comic.tags : comic.categories
        return HStack(spacing: 4) {
            ForEach(Array(values.prefix(limit).enumerated()), id: \.offset) { _, value in
                Text(value)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(Color.accentColor.opacity(0.10))
                    )
                    .overlay(
                        Capsule()
                            .stroke(Color.accentColor.opacity(0.20), lineWidth: 0.5)
                    )
            }
        }
        .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20, alignment: .leading)
        .clipped()
    }
}
