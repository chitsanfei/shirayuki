import SwiftUI

/// Inline category browser for the 首页 surface. It shares the same fixed
/// header and mode rail as the recommended feed and the legacy grids, and
/// pushes the existing masonry browser instead of presenting a sheet.
struct HomeCategoriesView: View {
    @ObservedObject var homeViewModel: HomeViewModel
    @StateObject private var viewModel = CategoriesViewModel()
    @ObservedObject private var localization = AppLocalization.shared
    @Environment(\.glassTabBarReservedHeight) private var tabBarReserved

    let onSearch: () -> Void
    let onShowMemory: () -> Void
    var onModeSelected: ((HomeDisplayMode) -> Void)? = nil
    var onStepMode: ((Int) -> Void)? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(localization.text("tab.categories"))
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .padding(.horizontal, ComicGridLayout.horizontalPadding)
                    .accessibilityIdentifier("homeCategoriesTitle")

                content
            }
            .padding(.top, 8)
            .padding(.bottom, tabBarReserved + 24)
        }
        .scrollIndicators(.hidden)
        .refreshable {
            await viewModel.loadCategories()
        }
        .homeModeSwipe { direction in
            onStepMode?(direction)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HomeHeaderBlock(
                viewModel: homeViewModel,
                style: .standard,
                isCategoriesActive: true,
                onSearch: onSearch,
                onShowCategories: {},
                onShowMemory: onShowMemory,
                onModeSelected: onModeSelected
            )
            .padding(.bottom, 8)
            .background {
                AppTabBackground().opacity(0.94)
            }
        }
        .background { AppTabBackground() }
        .agentPageContext(.tab("categories"))
        .task {
            guard viewModel.categories.isEmpty else { return }
            await viewModel.loadCategories()
        }
    }

    @ViewBuilder
    private var content: some View {
        if let errorMessage = viewModel.errorMessage,
           viewModel.categories.isEmpty,
           !viewModel.isLoading {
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
                    NavigationLink(
                        destination: ComicsBrowserView(source: .category(category.title))
                    ) {
                        CategoryGridItem(category: category)
                    }
                    .buttonStyle(.plain)
                    .lazyGridReveal(index: index)
                }
            }
            .padding(.horizontal, ComicGridLayout.horizontalPadding)
        }
    }
}