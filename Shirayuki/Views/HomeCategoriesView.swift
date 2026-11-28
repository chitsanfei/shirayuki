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

    private let columns = [
        GridItem(.adaptive(minimum: 108, maximum: 150), spacing: 12)
    ]

    var body: some View {
        VStack(spacing: 0) {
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

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(localization.text("tab.categories"))
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .padding(.horizontal, 18)

                    content
                }
                .padding(.top, 8)
                .padding(.bottom, tabBarReserved + 28)
            }
            .scrollIndicators(.hidden)
            .refreshable {
                await viewModel.loadCategories()
            }
            .homeModeSwipe { direction in
                onStepMode?(direction)
            }
        }
        .background { AppTabBackground() }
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
            contentErrorState(message: errorMessage)
        } else if viewModel.categories.isEmpty, viewModel.isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 240)
        } else if viewModel.categories.isEmpty {
            contentEmptyState
        } else {
            LazyVGrid(columns: columns, spacing: 16) {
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
            .padding(.horizontal, 18)
        }
    }

    private var contentEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 44))
                .foregroundStyle(.secondary.opacity(0.45))
            Text(localization.text("categories.empty.title"))
                .font(.system(size: 18, weight: .semibold))
            Text(localization.text("categories.empty.subtitle"))
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
        .padding(.horizontal, 18)
    }

    private func contentErrorState(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(localization.text("common.reload")) {
                Task { await viewModel.loadCategories() }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
        .padding(.horizontal, 18)
    }
}