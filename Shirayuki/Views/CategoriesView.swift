import SwiftUI

/// Displays the complete set of browsable comic categories.
struct CategoriesView: View {
    @StateObject private var viewModel = CategoriesViewModel()
    @ObservedObject private var localization = AppLocalization.shared
    @EnvironmentObject private var navigation: AppNavigationCoordinator
    @Environment(\.dismiss) private var dismiss

    private let pageContext: AgentPageContext
    private let showsCloseButton: Bool

    init(
        pageContext: AgentPageContext = .nonSettingsSheet(
            parent: .tab(AppTab.home.rawValue),
            kind: "categories"
        ),
        showsCloseButton: Bool = false
    ) {
        self.pageContext = pageContext
        self.showsCloseButton = showsCloseButton
    }
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let errorMessage = viewModel.errorMessage, viewModel.categories.isEmpty, !viewModel.isLoading {
                        ComicCollectionStateView(
                            mode: .error(
                                icon: "wifi.exclamationmark",
                                message: errorMessage,
                                reloadTitle: localization.text("common.reload"),
                                onReload: {
                                    Task { await viewModel.loadCategories() }
                                }
                            ),
                            minHeight: 240
                        )
                    } else if viewModel.categories.isEmpty, viewModel.isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 240)
                    } else if viewModel.categories.isEmpty {
                        ComicCollectionStateView(
                            mode: .empty(
                                icon: "square.grid.2x2",
                                title: localization.text("categories.empty.title"),
                                subtitle: localization.text("categories.empty.subtitle")
                            ),
                            minHeight: 240
                        )
                    } else {
                        LazyVGrid(columns: ComicGridLayout.categoryColumns, spacing: 16) {
                            ForEach(Array(viewModel.categories.enumerated()), id: \.element.id) { index, category in
                                NavigationLink(destination: ComicsBrowserView(source: .category(category.title))) {
                                    CategoryGridItem(category: category)
                                }
                                .buttonStyle(.plain)
                                .lazyGridReveal(index: index)
                            }
                        }
                    }
                }
                .padding(.horizontal, ComicGridLayout.horizontalPadding)
                .padding(.top, 16)
                .padding(.bottom, 28)
            }
            .navigationTitle(localization.text("categories.title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .toolbar {
                if showsCloseButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(localization.text("common.close")) { dismiss() }
                    }
                }
            }
            .refreshable {
                await viewModel.loadCategories()
            }
            .task {
                guard viewModel.categories.isEmpty else { return }
                await viewModel.loadCategories()
            }
        }
        .agentPageContext(pageContext)
    }
}

/// Reusable visual cell for one PicACG category.
struct CategoryGridItem: View {
    let category: PicaCategory
    
    var body: some View {
        VStack(spacing: 8) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    ZStack(alignment: .bottomLeading) {
                        ComicCoverImage(
                            url: category.thumb.url,
                            contentMode: .fill,
                            maximumPixelDimension: 480
                        )

                        LinearGradient(
                            colors: [.clear, .black.opacity(0.55)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: ComicGridLayout.categoryCornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: ComicGridLayout.categoryCornerRadius, style: .continuous)
                        .stroke(Color.white.opacity(0.05), lineWidth: 0.5)
                }
            
            Text(category.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .lineLimit(1, reservesSpace: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("categoryGridCard.\(category.id)")
    }
}
