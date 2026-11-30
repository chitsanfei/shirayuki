import SwiftUI

/// Shared grid geometry and proportions used across discovery, rankings,
/// categories, and search screens so every screen aligns identically.
nonisolated enum ComicGridLayout {
    static let horizontalPadding: CGFloat = 18
    static let columnSpacing: CGFloat = 14
    static let rowSpacing: CGFloat = 18
    static let coverAspectRatio: CGFloat = 3.0 / 4.0
    static let coverCornerRadius: CGFloat = 14
    static let categoryCornerRadius: CGFloat = 20

    static var columns: [GridItem] {
        [
            GridItem(
                .adaptive(minimum: 148, maximum: 310),
                spacing: columnSpacing,
                alignment: .top
            )
        ]
    }

    static var categoryColumns: [GridItem] {
        [
            GridItem(
                .adaptive(minimum: 102, maximum: 168),
                spacing: columnSpacing,
                alignment: .top
            )
        ]
    }
}

/// Adaptive grid that materializes stable identifiers and reveal animations.
struct ComicSelectionGrid<Data: RandomAccessCollection, ID: Hashable, Content: View>: View {
    private let items: [Data.Element]
    private let id: KeyPath<Data.Element, ID>
    private let content: (Data.Element) -> Content

    init(
        _ items: Data,
        id: KeyPath<Data.Element, ID>,
        @ViewBuilder content: @escaping (Data.Element) -> Content
    ) {
        self.items = Array(items)
        self.id = id
        self.content = content
    }

    var body: some View {
        LazyVGrid(columns: ComicGridLayout.columns, spacing: ComicGridLayout.rowSpacing) {
            ForEach(indexedItems) { item in
                content(item.value)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .lazyGridReveal(index: item.index)
            }
        }
    }

    private var indexedItems: [IndexedGridItem<Data.Element, ID>] {
        items.enumerated().map { offset, element in
            IndexedGridItem(
                index: offset,
                value: element,
                itemID: element[keyPath: id]
            )
        }
    }
}

private struct IndexedGridItem<Value, ID: Hashable>: Identifiable {
    let index: Int
    let value: Value
    let itemID: ID

    var id: ID { itemID }
}

/// Placeholder grid displayed while comic data is loading.
struct ComicSelectionGridSkeleton: View {
    private let placeholders = Array(0..<4)

    var body: some View {
        ComicSelectionGrid(placeholders, id: \.self) { _ in
            ComicCardSkeleton()
        }
    }
}

private struct ComicCardSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(ComicGridLayout.coverAspectRatio, contentMode: .fit)
                .overlay {
                    RoundedRectangle(cornerRadius: ComicGridLayout.coverCornerRadius, style: .continuous)
                        .fill(Color.secondary.opacity(0.12))
                }

            Text("Placeholder\nTitle")
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .topLeading)

            Text("Author")
                .font(.system(size: 11.5))
                .lineLimit(1, reservesSpace: true)

            HStack(spacing: 8) {
                Label("0", systemImage: "heart.fill")
                    .font(.system(size: 10.5, weight: .medium))
                Label("0", systemImage: "eye.fill")
                    .font(.system(size: 10.5, weight: .medium))
            }
        }
        .redacted(reason: .placeholder)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// Shared empty and error state card for grid and browser collections.
struct ComicCollectionStateView: View {
    enum Mode {
        case empty(icon: String, title: String, subtitle: String?)
        case error(icon: String, message: String, reloadTitle: String, onReload: () -> Void)
    }

    let mode: Mode
    var minHeight: CGFloat = 220

    var body: some View {
        VStack(spacing: 12) {
            switch mode {
            case let .empty(icon, title, subtitle):
                Image(systemName: icon)
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(.secondary.opacity(0.45))
                Text(title)
                    .font(.system(size: 18, weight: .semibold))
                    .multilineTextAlignment(.center)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

            case let .error(icon, message, reloadTitle, onReload):
                Image(systemName: icon)
                    .font(.system(size: 36, weight: .medium))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button(reloadTitle, action: onReload)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, minHeight: minHeight)
        .padding(.horizontal, ComicGridLayout.horizontalPadding)
    }
}

private struct LazyGridRevealModifier: ViewModifier {
    let index: Int
    @State private var isVisible = false
    @EnvironmentObject private var appearance: AppAppearanceStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let profile = appearance.motionProfile(systemReduceMotion: reduceMotion)
        let usesSpatialMotion = profile.mode == .standard
        content
            .opacity(isVisible ? 1 : 0)
            .scaleEffect(isVisible || !usesSpatialMotion ? 1 : 0.965, anchor: .top)
            .offset(y: isVisible || !usesSpatialMotion ? 0 : 18)
            .onAppear {
                guard !isVisible else { return }
                if let animation = profile.gridAnimation(index: index) {
                    withAnimation(animation) { isVisible = true }
                } else {
                    isVisible = true
                }
            }
    }
}

extension View {
    /// Applies a staggered reveal animation based on grid position.
    func lazyGridReveal(index: Int) -> some View {
        modifier(LazyGridRevealModifier(index: index))
    }
}
