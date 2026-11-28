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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HomeModeSelector(
                    viewModel: viewModel,
                    style: .standard,
                    onShowCategories: onShowCategories,
                    onShowMemory: onShowMemory
                )
                comicsSection
            }
            .padding(.vertical, 16)
            .padding(.bottom, tabBarReserved + 28)
        }
        .scrollIndicators(.hidden)
        .background { AppGlassBackdrop() }
        .navigationTitle(localization.text("home.title"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.visible, for: .navigationBar)
        #endif
        .refreshable {
            await viewModel.refresh()
        }
    }

    private var comicsSection: some View {
        let snapshot = blockedWords.currentSnapshot
        let visibleComics = viewModel.visibleComics(for: snapshot)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(viewModel.navigationTitle)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                Spacer()
                if viewModel.isLoading, !visibleComics.isEmpty {
                    ProgressView()
                }
                Button(action: onSearch) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .almaGlassEffect(
                            in: Circle(),
                            interactive: true,
                            fallbackStroke: Color.white.opacity(0.18)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(localization.text("tab.search"))
            }
            .padding(.horizontal, 16)

            if let errorMessage = viewModel.errorMessage, visibleComics.isEmpty, !viewModel.isLoading {
                contentErrorState(message: errorMessage)
            } else if viewModel.comics.isEmpty, viewModel.isLoading {
                ComicSelectionGridSkeleton()
                    .padding(.horizontal, 16)
            } else if visibleComics.isEmpty {
                emptyState(hiddenByFilter: viewModel.resultsHiddenAtTerminal(for: snapshot))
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
                .padding(.horizontal, 16)
            }

            if viewModel.shouldLoadFilteredPage(for: snapshot) {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .onAppear { Task { await viewModel.loadNextPage() } }
            }
        }
    }

    private func emptyState(hiddenByFilter: Bool) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "book.closed")
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(.secondary.opacity(0.45))
            Text(localization.text(hiddenByFilter ? "contentFilter.resultsHidden" : "home.empty.title"))
                .font(.system(size: 18, weight: .semibold))
            if !hiddenByFilter {
                Text(localization.text("home.empty.subtitle"))
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
        .padding(.horizontal, 16)
    }

    private func contentErrorState(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(localization.text("common.reload")) {
                Task {
                    await viewModel.loadComics(reset: true)
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
        .padding(.horizontal, 16)
    }
}