import SwiftUI

private struct ReaderPresentation: Identifiable {
    let id = UUID()
    let comic: ComicDetail
    let chapters: [PicaChapter]
    let chapterIndex: Int
    let chapterId: String?
    let chapterOrder: Int?
    let pageIndex: Int
}

/// Presents comic metadata, chapters, actions, and offline download controls.
struct ComicDetailView: View {
    let comicId: String
    
    @StateObject private var viewModel: ComicDetailViewModel
    @ObservedObject private var localization = AppLocalization.shared
    @EnvironmentObject private var navigation: AppNavigationCoordinator
    @EnvironmentObject private var blockedWords: UserDefaultsBlockedWordRepository
    @EnvironmentObject private var agentPageContent: AgentPageContentStore
    @State private var pageContentOwnerID = UUID()
    @State private var readerPresentation: ReaderPresentation?
    @State private var routedComicId: String?
    @State private var showAllChapters = false
    @State private var chapterSortOrder: ChapterSortOrder = .ascending
    @State private var showDownloadOptions = false
    init(comicId: String) {
        self.comicId = comicId
        _viewModel = StateObject(wrappedValue: ComicDetailViewModel(comicId: comicId))
    }
    
    var body: some View {
        ScrollView {
            if let comic = viewModel.comic {
                VStack(alignment: .leading, spacing: 20) {
                    headerSection(comic: comic)
                    quickStatsSection(comic: comic)
                    creatorSection(comic: comic)
                    tagSection(title: localization.text("detail.section.categories"), values: comic.categories)
                    tagSection(title: localization.text("detail.section.tags"), values: comic.tags)
                    actionSection(comic: comic)
                    commentsEntry(comic: comic)
                    readProgressSection
                    chapterSection
                    recommendationSection
                }
                .padding(.vertical, 16)
                .padding(.bottom, 24)
            } else if viewModel.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 120)
            } else if let errorMessage = viewModel.errorMessage {
                detailErrorState(message: errorMessage)
                    .padding(.top, 120)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(localization.text("detail.loading"))
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 120)
            }
        }
        .navigationTitle(viewModel.comic?.title ?? localization.text("detail.title"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        #endif
        .navigationDestination(item: $routedComicId) { nextComicId in
            ComicDetailView(comicId: nextComicId)
        }
        #if os(iOS)
        .fullScreenCover(item: $readerPresentation, onDismiss: viewModel.refreshReadProgress) { presentation in
            ReaderView(
                viewModel: ReaderViewModel(
                    comic: presentation.comic,
                    initialChapters: presentation.chapters,
                    initialChapterIndex: presentation.chapterIndex,
                    initialChapterId: presentation.chapterId,
                    initialChapterOrder: presentation.chapterOrder,
                    initialPageIndex: presentation.pageIndex
                )
            )
        }
        #else
        .sheet(item: $readerPresentation, onDismiss: viewModel.refreshReadProgress) { presentation in
            ReaderView(
                viewModel: ReaderViewModel(
                    comic: presentation.comic,
                    initialChapters: presentation.chapters,
                    initialChapterIndex: presentation.chapterIndex,
                    initialChapterId: presentation.chapterId,
                    initialChapterOrder: presentation.chapterOrder,
                    initialPageIndex: presentation.pageIndex
                )
            )
        }
        #endif
        .sheet(isPresented: $showDownloadOptions) {
            DownloadOptionsSheet(
                chapters: viewModel.chapters,
                downloadedChapterIDs: viewModel.offlineChapterIDs
            ) { quality, selectedChapters in
                viewModel.startDownload(quality: quality, chapters: selectedChapters)
            }
            .agentSurfaceHost(
                context: .nonSettingsSheet(
                    parent: .detail(comicID: comicId),
                    kind: "downloadOptions"
                )
            )
        }
        .task(id: comicId) {
            await viewModel.loadDetail()
            if let comic = viewModel.comic {
                FeedPreferenceStore.shared.recordTagSignal(
                    .open,
                    tags: comic.tags + comic.categories,
                    weight: 0.6,
                    count: false
                )
            }
            consumeAgentReaderRoute()
            publishAgentPageContent()
        }
        .agentPageContext(.detail(comicID: comicId))
        .onChange(of: navigation.pendingComicID) { _, _ in
            guard navigation.currentContext == .detail(comicID: comicId),
                  let nextComicID = navigation.consumePendingComic() else { return }
            routedComicId = nextComicID
        }
        .onChange(of: navigation.pendingReaderRequest) { _, _ in
            consumeAgentReaderRoute()
        }
        .onChange(of: viewModel.isLiked) { _, _ in
            publishAgentPageContent()
        }
        .onChange(of: viewModel.isFavorited) { _, _ in
            publishAgentPageContent()
        }
        .onChange(of: viewModel.recommendations.map(\.id)) { _, _ in
            publishAgentPageContent()
        }
        .onChange(of: blockedWords.currentSnapshot.revision) { _, _ in
            publishAgentPageContent()
        }
        .onDisappear {
            agentPageContent.clear(ownerID: pageContentOwnerID)
        }
    }
    
    private func publishAgentPageContent() {
        guard let comic = viewModel.comic else {
            agentPageContent.publish(.unavailable, ownerID: pageContentOwnerID)
            return
        }
        agentPageContent.publish(
            PicaAgentAdapters.detailContent(
                comic,
                recommendations: viewModel.visibleRecommendations(
                    for: blockedWords.currentSnapshot
                ),
                isLiked: viewModel.isLiked,
                isFavorited: viewModel.isFavorited
            ),
            ownerID: pageContentOwnerID
        )
    }

    private func consumeAgentReaderRoute() {
        guard let request = navigation.pendingReaderRequest,
              request.comicID == comicId,
              !viewModel.chapters.isEmpty else { return }
        _ = navigation.consumePendingReaderRequest()
        let index = request.chapterID.flatMap { chapterID in
            viewModel.chapters.firstIndex { $0.id == chapterID }
        } ?? 0
        startReading(at: index, pageIndex: max(0, request.pageIndex ?? 0))
    }

    private func startReading(at chapterIndex: Int = 0, pageIndex: Int = 0) {
        let clampedIndex = min(max(chapterIndex, 0), max(0, viewModel.chapters.count - 1))
        let chapter = viewModel.chapters.indices.contains(clampedIndex) ? viewModel.chapters[clampedIndex] : nil
        guard let comic = viewModel.comic else { return }
        readerPresentation = ReaderPresentation(
            comic: comic,
            chapters: viewModel.chapters,
            chapterIndex: clampedIndex,
            chapterId: chapter?.id,
            chapterOrder: chapter?.order,
            pageIndex: pageIndex
        )
    }

    private func startReading(chapterId: String?, chapterOrder: Int?, pageIndex: Int = 0) {
        guard !viewModel.chapters.isEmpty else { return }
        let effectiveChapterId = chapterId?.isEmpty == false ? chapterId : nil
        let chapterIndex = if let effectiveChapterId,
                              let matchedIndex = viewModel.chapters.firstIndex(where: { $0.id == effectiveChapterId }) {
            matchedIndex
        } else if let chapterOrder,
                  let matchedIndex = viewModel.chapters.firstIndex(where: { $0.order == chapterOrder }) {
            matchedIndex
        } else {
            0
        }
        startReading(at: chapterIndex, pageIndex: pageIndex)
    }

    private var sortedChapterEntries: [(index: Int, chapter: PicaChapter)] {
        let entries = viewModel.chapters.enumerated().map { (index: $0.offset, chapter: $0.element) }
        switch chapterSortOrder {
        case .ascending:
            return entries
        case .descending:
            return Array(entries.reversed())
        }
    }

    private var displayedChapterEntries: [(index: Int, chapter: PicaChapter)] {
        if showAllChapters || sortedChapterEntries.count <= 40 {
            return sortedChapterEntries
        }
        return Array(sortedChapterEntries.prefix(40))
    }
    
    private func headerSection(comic: ComicDetail) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ComicCoverImage(url: comic.thumb.url)
                .aspectRatio(2 / 3, contentMode: .fill)
                .frame(width: 118, height: 172)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 10, x: 0, y: 6)
            
            VStack(alignment: .leading, spacing: 10) {
                Text(comic.title)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(4)
                
                if let author = comic.author, !author.isEmpty {
                    Label(author, systemImage: "person.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                
                if !comic.chineseTeam.isEmpty {
                    Label(comic.chineseTeam, systemImage: "character.book.closed.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                
                HStack(spacing: 14) {
                    InfoBadge(icon: "heart.fill", text: "\(comic.totalLikes)", color: .pink)
                    InfoBadge(icon: "eye.fill", text: "\(comic.totalViews)", color: .orange)
                    InfoBadge(icon: "doc.on.doc.fill", text: localization.text("detail.badge.pages", comic.pagesCount), color: .green)
                }
                
                Text(comic.finished ? localization.text("comic.status.finished") : localization.text("detail.status.ongoing"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(comic.finished ? .green : .secondary)
                
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("comicDetailHeader")
    }
    
    private func quickStatsSection(comic: ComicDetail) -> some View {
        HStack(spacing: 0) {
            StatBlock(value: "\(comic.epsCount)", title: localization.text("detail.stats.chapters"))
            Divider().frame(height: 40)
            StatBlock(value: "\(comic.commentsCount)", title: localization.text("detail.stats.comments"))
            Divider().frame(height: 40)
            StatBlock(value: displayDate(comic.updatedAt), title: localization.text("detail.stats.updated"))
            Divider().frame(height: 40)
            StatBlock(value: displayDate(comic.createdAt), title: localization.text("detail.stats.created"))
        }
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.05), lineWidth: 1)
        )
        .padding(.horizontal, 16)
    }

    private func commentsEntry(comic: ComicDetail) -> some View {
        NavigationLink {
            ComicCommentsView(comicID: comicId, allowComment: comic.allowComment)
                .id(comicId)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "text.bubble.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 40, height: 40)
                    .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 4) {
                    Text(localization.text("comments.entry"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(localization.text("comments.entry.count", comic.commentsCount))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.05), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("comicCommentsEntry")
        .padding(.horizontal, 16)
    }

    private func creatorSection(comic: ComicDetail) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(localization.text("detail.section.info"))

            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    if let avatarURL = comic.creator.avatar?.url {
                        ComicAsyncImage(url: avatarURL, maximumPixelDimension: 256)
                            .frame(width: 52, height: 52)
                            .clipShape(Circle())
                    } else {
                        Circle()
                            .fill(Color.secondary.opacity(0.16))
                            .frame(width: 52, height: 52)
                            .overlay {
                                Image(systemName: "person.fill")
                                    .foregroundStyle(.secondary)
                            }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(comic.creator.name)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.primary)
                        if !comic.creator.title.isEmpty {
                            Text(comic.creator.title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                        }
                        if let slogan = comic.creator.slogan, !slogan.isEmpty {
                            Text(slogan)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }

                    Spacer(minLength: 0)
                }

                HStack(spacing: 10) {
                    MetaChip(icon: "clock", text: localization.text("detail.meta.updated", displayDate(comic.updatedAt)))
                    MetaChip(icon: "calendar", text: localization.text("detail.meta.created", displayDate(comic.createdAt)))
                }

                HStack(spacing: 10) {
                    MetaChip(
                        icon: comic.allowDownload ? "arrow.down.circle.fill" : "arrow.down.circle",
                        text: comic.allowDownload ? localization.text("detail.meta.download.enabled") : localization.text("detail.meta.download.disabled")
                    )
                    MetaChip(
                        icon: comic.allowComment ? "text.bubble.fill" : "text.bubble",
                        text: comic.allowComment ? localization.text("detail.meta.comment.enabled") : localization.text("detail.meta.comment.disabled")
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    Label(localization.text("detail.section.description"), systemImage: "text.alignleft")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(comic.description.isEmpty ? localization.text("detail.description.empty") : comic.description)
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.secondary.opacity(0.08))
                )
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.05), lineWidth: 1)
            )
            .padding(.horizontal, 16)
        }
    }
    
    @ViewBuilder
    private func tagSection(title: String, values: [String]) -> some View {
        if !values.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle(title)
                FlowLayout(spacing: 8) {
                    ForEach(values, id: \.self) { value in
                        Text(value)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.secondary.opacity(0.08))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color.white.opacity(0.05), lineWidth: 1)
                            )
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
    
    private func actionSection(comic: ComicDetail) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(localization.text("detail.section.actions"))

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4),
                spacing: 0
            ) {
                Button {
                    Task { await viewModel.toggleLike() }
                } label: {
                    ActionButtonLabel(
                        icon: .system(viewModel.isLiked ? "heart.fill" : "heart"),
                        title: viewModel.isLiked ? localization.text("detail.action.liked") : localization.text("detail.action.like"),
                        isFilled: viewModel.isLiked,
                        tint: .pink
                    )
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("comicLikeActionButton")

                Button {
                    Task { await viewModel.toggleFavorite() }
                } label: {
                    ActionButtonLabel(
                        icon: .system(viewModel.isFavorited ? "star.fill" : "star"),
                        title: viewModel.isFavorited ? localization.text("detail.action.favorited") : localization.text("detail.action.favorite"),
                        isFilled: viewModel.isFavorited,
                        tint: .yellow
                    )
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("comicFavoriteActionButton")

                Button {
                    showDownloadOptions = true
                } label: {
                    switch viewModel.downloadState {
                    case let .downloading(completedImages, totalImages):
                        ActionButtonLabel(
                            icon: totalImages > 0
                                ? .progress(Double(completedImages) / Double(totalImages))
                                : .indeterminate,
                            title: localization.text("detail.action.download"),
                            isFilled: false,
                            tint: .orange
                        )
                        .accessibilityValue(
                            totalImages > 0
                            ? localization.text("detail.download.progress", completedImages, totalImages)
                            : localization.text("detail.download.preparing")
                        )
                    case .completed where viewModel.isFullyOffline:
                        ActionButtonLabel(
                            icon: .system("checkmark.circle.fill"),
                            title: localization.text("detail.action.downloaded"),
                            isFilled: true,
                            tint: .orange
                        )
                    default:
                        ActionButtonLabel(
                            icon: .system("arrow.down"),
                            title: localization.text("detail.action.download"),
                            isFilled: false,
                            tint: .orange
                        )
                    }
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("comicDownloadActionButton")
                .disabled(!comic.allowDownload || isDownloading)
                .opacity(comic.allowDownload ? 1 : 0.45)

                Button {
                    if let progress = viewModel.readProgress {
                        startReading(
                            chapterId: progress.chapterId,
                            chapterOrder: progress.chapterOrder,
                            pageIndex: progress.pageIndex
                        )
                    } else {
                        startReading(at: 0, pageIndex: 0)
                    }
                } label: {
                    ActionButtonLabel(
                        icon: .system("book.fill"),
                        title: viewModel.readProgress != nil
                            ? localization.text("detail.action.continueReading")
                            : localization.text("detail.action.startReading"),
                        isFilled: true,
                        tint: Color.almaMint
                    )
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("comicReadActionButton")
                .disabled(viewModel.chapters.isEmpty)
                .opacity(viewModel.chapters.isEmpty ? 0.45 : 1)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
        }
    }

    private var isDownloading: Bool {
        if case .downloading = viewModel.downloadState { return true }
        return false
    }

    @ViewBuilder
    private var readProgressSection: some View {
        if let progress = viewModel.readProgress {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle(localization.text("detail.section.progress"))

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(localization.text("detail.progress.lastRead"), systemImage: "bookmark.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text(progress.chapterTitle)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(localization.text("detail.progress.page", progress.pageIndex + 1))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button(localization.text("detail.action.continueReading")) {
                        startReading(
                            chapterId: progress.chapterId,
                            chapterOrder: progress.chapterOrder,
                            pageIndex: progress.pageIndex
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.chapters.isEmpty)
                }
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.accentColor.opacity(0.1))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.accentColor.opacity(0.18), lineWidth: 1)
                )
                .padding(.horizontal, 16)
            }
        }
    }
    
    private var chapterSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionTitle(localization.text("detail.section.chapters"))
                Spacer()

                Button {
                    chapterSortOrder.toggle()
                } label: {
                    Label(chapterSortOrder.buttonTitle, systemImage: chapterSortOrder.iconName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 16)
            }
            
            if viewModel.chapters.isEmpty && viewModel.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 160)
                    .padding(.horizontal, 16)
            } else if viewModel.chapters.isEmpty {
                VStack(spacing: 10) {
                    Text(viewModel.errorMessage == nil ? localization.text("detail.chapters.empty") : localization.text("detail.chapters.loadFailed"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.secondary)

                    if viewModel.errorMessage != nil {
                        Button(localization.text("common.reload")) {
                            Task {
                                await viewModel.loadDetail()
                                consumeAgentReaderRoute()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 120)
                .padding(.horizontal, 16)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 180), spacing: 10)], spacing: 10) {
                    ForEach(displayedChapterEntries, id: \.index) { entry in
                        Button {
                            startReading(at: entry.index, pageIndex: 0)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(entry.chapter.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                
                                Text(localization.text("detail.chapters.item", entry.chapter.order))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Color.secondary.opacity(0.08))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Color.white.opacity(0.05), lineWidth: 1)
                            )
                            .overlay(alignment: .topTrailing) {
                                if viewModel.offlineChapterIDs.contains(entry.chapter.id) {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 9, height: 9)
                                        .padding(9)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)

                if viewModel.chapters.count > 40 {
                    Button(showAllChapters ? localization.text("detail.chapters.collapse") : localization.text("detail.chapters.expand")) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showAllChapters.toggle()
                        }
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 16)
                }
            }
        }
    }
    
    
    private var recommendationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(localization.text("detail.section.recommendations"))
            
            if visibleRecommendations.isEmpty && viewModel.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 180)
                    .padding(.horizontal, 16)
            } else if visibleRecommendations.isEmpty {
                Text(localization.text("detail.recommendations.empty"))
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(visibleRecommendations) { comic in
                            VStack(alignment: .leading, spacing: 8) {
                                ComicCoverImage(url: comic.thumb.url)
                                    .aspectRatio(2 / 3, contentMode: .fill)
                                    .frame(width: 112, height: 154)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                
                                Text(comic.title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .frame(width: 112, alignment: .leading)

                                if !comic.author.isEmpty {
                                    Text(comic.author)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .frame(width: 112, alignment: .leading)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                routedComicId = comic.id
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }
    
    private var visibleRecommendations: [ComicSummary] {
        viewModel.visibleRecommendations(for: blockedWords.currentSnapshot)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
    }

    private func displayDate(_ rawValue: String) -> String {
        AppRelativeTime.string(from: rawValue, locale: localization.locale)
    }
    
    private func detailErrorState(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 38))
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(localization.text("common.reload")) {
                Task {
                    await viewModel.loadDetail()
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
    }
}

private enum ChapterSortOrder {
    case ascending
    case descending

    var buttonTitle: String {
        switch self {
        case .ascending:
            return AppLocalization.text("detail.sort.ascending")
        case .descending:
            return AppLocalization.text("detail.sort.descending")
        }
    }

    var iconName: String {
        switch self {
        case .ascending:
            return "arrow.up.to.line"
        case .descending:
            return "arrow.down.to.line"
        }
    }

    mutating func toggle() {
        self = self == .ascending ? .descending : .ascending
    }
}

private struct InfoBadge: View {
    let icon: String
    let text: String
    let color: Color
    
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(text)
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 12, weight: .semibold))
    }
}

private struct StatBlock: View {
    let value: String
    let title: String
    
    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private enum ActionButtonIcon {
    case system(String)
    case progress(Double)
    case indeterminate
}

private struct ActionButtonLabel: View {
    let icon: ActionButtonIcon
    let title: String
    let isFilled: Bool
    let tint: Color

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(isFilled ? Color.white.opacity(0.18) : tint.opacity(0.12))
                    .frame(width: 44, height: 44)

                switch icon {
                case .system(let name):
                    Image(systemName: name)
                        .font(.system(size: 18, weight: .semibold))
                case .progress(let rawProgress):
                    Circle()
                        .stroke(tint.opacity(0.2), lineWidth: 3)
                        .frame(width: 36, height: 36)
                    Circle()
                        .trim(from: 0, to: min(max(rawProgress, 0), 1))
                        .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 36, height: 36)
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13, weight: .bold))
                case .indeterminate:
                    ProgressView()
                        .controlSize(.small)
                        .tint(isFilled ? .white : tint)
                }
            }

            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(isFilled ? .white : tint)
        .padding(6)
        .frame(maxWidth: .infinity, minHeight: 104)
        .background(isFilled ? tint : tint.opacity(0.11))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

#if DEBUG
struct ComicActionUITestSurface: View {
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Comic actions")
                    .font(.headline)

                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4),
                    spacing: 0
                ) {
                    fixtureButton(
                        id: "comicLikeActionButton",
                        icon: "heart",
                        title: "Like",
                        tint: .pink
                    )
                    fixtureButton(
                        id: "comicFavoriteActionButton",
                        icon: "star",
                        title: "Favorite",
                        tint: .yellow
                    )
                    fixtureButton(
                        id: "comicDownloadActionButton",
                        icon: "arrow.down",
                        title: "Download",
                        tint: .orange
                    )
                    fixtureButton(
                        id: "comicReadActionButton",
                        icon: "book.fill",
                        title: "Read",
                        tint: .blue
                    )
                }
                .frame(maxWidth: .infinity)

                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("comicActionsFixture")
    }

    private func fixtureButton(
        id: String,
        icon: String,
        title: String,
        tint: Color
    ) -> some View {
        Button {} label: {
            ActionButtonLabel(
                icon: .system(icon),
                title: title,
                isFilled: false,
                tint: tint
            )
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier(id)
    }
}
#endif

private struct MetaChip: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(text)
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
    }
}

struct DownloadOptionsSheet: View {
    let chapters: [PicaChapter]
    let downloadedChapterIDs: Set<String>
    let onConfirm: (AppImageQuality, [PicaChapter]) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var localization = AppLocalization.shared
    @State private var quality = AppImageQuality.stored
    @State private var selectedChapterIDs: Set<String>

    init(
        chapters: [PicaChapter],
        downloadedChapterIDs: Set<String>,
        onConfirm: @escaping (AppImageQuality, [PicaChapter]) -> Void
    ) {
        self.chapters = chapters
        self.downloadedChapterIDs = downloadedChapterIDs
        self.onConfirm = onConfirm
        _selectedChapterIDs = State(initialValue: Set(chapters.map(\.id)))
    }

    private var allSelected: Bool {
        !chapters.isEmpty && selectedChapterIDs.count == chapters.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(localization.text("detail.download.quality"))
                        .font(.title3.weight(.bold))

                    ForEach(AppImageQuality.allCases) { item in
                        Button {
                            quality = item
                        } label: {
                            HStack(spacing: 12) {
                                Text(item.displayName)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: quality == item ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(quality == item ? Color.accentColor : Color.secondary)
                            }
                            .padding(16)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(quality == item ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(quality == item ? Color.accentColor.opacity(0.35) : Color.clear, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    HStack {
                        Text(localization.text("detail.download.chapters"))
                            .font(.title3.weight(.bold))
                        Spacer()
                        Button(
                            allSelected
                            ? localization.text("detail.download.deselectAll")
                            : localization.text("detail.download.selectAll")
                        ) {
                            selectedChapterIDs = allSelected ? [] : Set(chapters.map(\.id))
                        }
                        .font(.system(size: 13, weight: .semibold))
                    }

                    Text(localization.text("detail.download.selected", selectedChapterIDs.count, chapters.count))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)

                    ForEach(chapters, id: \.id) { chapter in
                        Button {
                            if selectedChapterIDs.contains(chapter.id) {
                                selectedChapterIDs.remove(chapter.id)
                            } else {
                                selectedChapterIDs.insert(chapter.id)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(chapter.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                    Text(localization.text("detail.chapters.item", chapter.order))
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if downloadedChapterIDs.contains(chapter.id) {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 8, height: 8)
                                }
                                Image(systemName: selectedChapterIDs.contains(chapter.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(selectedChapterIDs.contains(chapter.id) ? Color.accentColor : Color.secondary)
                            }
                            .padding(14)
                            .background(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(selectedChapterIDs.contains(chapter.id) ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08))
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        onConfirm(quality, chapters.filter { selectedChapterIDs.contains($0.id) })
                        dismiss()
                    } label: {
                        HStack {
                            Text(localization.text("detail.download.confirm"))
                                .font(.system(size: 16, weight: .bold))
                            Spacer()
                            Image(systemName: "arrow.down")
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .padding(.horizontal, 18)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .disabled(selectedChapterIDs.isEmpty)
                    .opacity(selectedChapterIDs.isEmpty ? 0.5 : 1)
                }
                .padding(20)
            }
            .navigationTitle(localization.text("detail.action.download"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localization.text("common.cancel")) { dismiss() }
                }
            }
        }
            .accessibilityIdentifier("downloadOptionsSheet")
    }
}
