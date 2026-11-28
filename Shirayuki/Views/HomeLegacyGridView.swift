import SwiftUI

/// The original grid-based home presentation, kept for every mode except
/// "推荐" (最新 / 日榜 / 周榜 / 月榜). Only the mode rail gains the new
/// Category and Memory entries.
struct HomeLegacyGridView: View {
    @ObservedObject var viewModel: HomeViewModel
    @ObservedObject private var localization = AppLocalization.shared
    @ObservedObject private var rankDisplay = AppRankDisplayStore.shared
    @EnvironmentObject private var blockedWords: UserDefaultsBlockedWordRepository
    @Environment(\.glassTabBarReservedHeight) private var tabBarReserved

    let onOpenDetail: (ComicSummary) -> Void
    let onSearch: () -> Void
    let onShowCategories: () -> Void
    let onShowMemory: () -> Void
    var isCategoriesActive: Bool = false
    var onModeSelected: ((HomeDisplayMode) -> Void)? = nil
    var onStepMode: ((Int) -> Void)? = nil

    var body: some View {
        ScrollView {
            comicsSection
                .padding(.top, 8)
                .padding(.bottom, tabBarReserved + 24)
        }
        .scrollIndicators(.hidden)
        .refreshable {
            await viewModel.refresh()
        }
        .homeModeSwipe { direction in
            onStepMode?(direction)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HomeHeaderBlock(
                viewModel: viewModel,
                style: .standard,
                isCategoriesActive: isCategoriesActive,
                onSearch: onSearch,
                onShowCategories: onShowCategories,
                onShowMemory: onShowMemory,
                onModeSelected: onModeSelected
            )
            .padding(.bottom, 8)
            .background {
                AppTabBackground().opacity(0.94)
            }
        }
        .background { AppTabBackground() }
        .agentPageContext(.tab("home.grid:\(viewModel.selectedMode.rawValue)"))
    }

    private var comicsSection: some View {
        let snapshot = blockedWords.currentSnapshot
        let visibleComics = viewModel.visibleComics(for: snapshot)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(viewModel.navigationTitle)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .accessibilityIdentifier("homeGridSectionTitle")
                    .accessibilityValue(viewModel.selectedMode.rawValue)
                Spacer()
                if viewModel.isLoading, !visibleComics.isEmpty {
                    ProgressView()
                }
            }
            .padding(.horizontal, ComicGridLayout.horizontalPadding)

            if let errorMessage = viewModel.errorMessage, visibleComics.isEmpty, !viewModel.isLoading {
                ComicCollectionStateView(
                    mode: .error(
                        icon: "exclamationmark.triangle",
                        message: errorMessage,
                        reloadTitle: localization.text("common.reload"),
                        onReload: {
                            Task { await viewModel.loadComics(reset: true) }
                        }
                    )
                )
            } else if viewModel.comics.isEmpty, viewModel.isLoading {
                ComicSelectionGridSkeleton()
                    .padding(.horizontal, ComicGridLayout.horizontalPadding)
            } else if visibleComics.isEmpty {
                let hiddenByFilter = viewModel.resultsHiddenAtTerminal(for: snapshot)
                ComicCollectionStateView(
                    mode: .empty(
                        icon: "book.closed",
                        title: localization.text(hiddenByFilter ? "contentFilter.resultsHidden" : "home.empty.title"),
                        subtitle: hiddenByFilter ? nil : localization.text("home.empty.subtitle")
                    )
                )
            } else {
                ComicSelectionGrid(visibleComics, id: \.id) { comic in
                    Group {
                        if viewModel.selectedMode == .latest || viewModel.selectedMode == .recommended {
                            ComicCard(comic: comic)
                        } else {
                            RankComicCard(
                                comic: comic,
                                metadataDisplay: rankDisplay.display,
                                maxTagCount: rankDisplay.maxTagCount
                            )
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onOpenDetail(comic)
                    }
                    .onAppear {
                        guard comic.id == visibleComics.last?.id else { return }
                        Task { await viewModel.loadNextPage() }
                    }
                }
                .padding(.horizontal, ComicGridLayout.horizontalPadding)
            }

            if viewModel.shouldLoadFilteredPage(for: snapshot) {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .onAppear { Task { await viewModel.loadNextPage() } }
            }
        }
    }
}