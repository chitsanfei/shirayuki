import SwiftUI
import Combine

/// Displays accumulating comments or replies with bottom-triggered infinite scroll.
struct ComicCommentsView: View {
    let comicID: String
    private let parent: PicaComment?
    private let allowComment: Bool
    @StateObject private var viewModel: CommentsViewModel
    @ObservedObject private var localization = AppLocalization.shared
    @ObservedObject private var appState = AppState.shared
    @State private var selectedComment: PicaComment?
    @State private var refreshID = UUID()
    @State private var loadMoreID: UUID?
    @State private var scrollToTopTrigger = UUID()
    @State private var submissionID: UUID?
    @State private var draft = ""
    @State private var submissionDraft = ""
    @State private var pendingRefresh = false

    init(comicID: String, parent: PicaComment? = nil, allowComment: Bool = true) {
        self.comicID = comicID
        self.parent = parent
        self.allowComment = allowComment
        _viewModel = StateObject(wrappedValue: CommentsViewModel(comicID: comicID, commentID: parent?.id))
    }

    var body: some View {
        ScrollViewReader { proxy in
            scrollContent(proxy: proxy)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composer
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(parent == nil ? "comicCommentsPage" : "commentRepliesPage")
        .navigationTitle(localization.text(parent == nil ? "comments.title" : "comments.replies"))
        .toolbar {
            if parent == nil {
                ToolbarItem(placement: .automatic) {
                    Button {
                        guard !viewModel.isLoading else { return }
                        requestRefresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(localization.text("common.reload"))
                    .accessibilityIdentifier("commentsRefreshButton")
                    .disabled(viewModel.isLoading)
                }
            }
        }
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
#endif
        .task(id: refreshID) {
            await viewModel.loadInitial()
        }
        .task(id: loadMoreID) {
            guard let currentID = loadMoreID else { return }
            await viewModel.loadNextPage()
            if loadMoreID == currentID {
                loadMoreID = nil
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .commentRepositoryDidMutate)
        ) { notification in
            guard notification.userInfo?["comicID"] as? String == comicID else { return }
            guard !viewModel.isSending, submissionID == nil else { return }
            if viewModel.isLoading {
                pendingRefresh = true
            } else {
                requestRefresh()
            }
        }
        .onChange(of: viewModel.isLoading) { _, isLoading in
            guard !isLoading, pendingRefresh, !viewModel.isSending else { return }
            pendingRefresh = false
            requestRefresh()
        }
        .task(id: submissionID) {
            guard let submissionID else { return }
            let succeeded = await viewModel.submit(content: submissionDraft)
            guard !Task.isCancelled else { return }
            if succeeded {
                draft = ""
                loadMoreID = nil
                await viewModel.loadInitial()
                if !Task.isCancelled {
                    scrollToTopTrigger = UUID()
                }
            }
            if self.submissionID == submissionID {
                self.submissionID = nil
            }
        }
        .sheet(item: $selectedComment) { comment in
            NavigationStack {
                ComicCommentsView(comicID: comicID, parent: comment, allowComment: allowComment)
                    .id(comment.id)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(localization.text("common.close")) { selectedComment = nil }
                        }
                    }
            }
            .frame(minWidth: 320, minHeight: 400)
        }
        .agentPageContext(.detail(comicID: comicID))
    }

    private func scrollContent(proxy: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let parent {
                    CommentCard(comment: parent)
                }
                if viewModel.isLoading && !viewModel.hasLoaded {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else if viewModel.hasLoaded && viewModel.comments.isEmpty && viewModel.errorMessage == nil {
                    Text(localization.text(parent == nil ? "comments.empty" : "comments.replies.empty"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
                ForEach(viewModel.comments) { comment in
                    CommentCard(
                        comment: comment,
                        onReplies: parent == nil && !comment.isHidden ? {
                            selectedComment = comment
                        } : nil
                    )
                    .onAppear {
                        guard loadMoreID == nil,
                              viewModel.shouldLoadNextPage(whenAppearing: comment.id) else { return }
                        loadMoreID = UUID()
                    }
                }
                if let error = viewModel.errorMessage {
                    VStack(spacing: 12) {
                        Text(verbatim: error)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button(localization.text("common.reload")) {
                            requestRefresh()
                        }
                        .buttonStyle(.bordered)
                        .disabled(viewModel.isLoading)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                }
                if viewModel.hasLoaded && !viewModel.comments.isEmpty {
                    bottomFooter
                }
            }
            .padding(16)
        }
        .refreshable {
            loadMoreID = nil
            await viewModel.loadInitial()
        }
        .onChange(of: scrollToTopTrigger) { _, _ in
            if let firstID = viewModel.comments.first?.id {
                withAnimation {
                    proxy.scrollTo(firstID, anchor: .top)
                }
            }
        }
        .accessibilityIdentifier(parent == nil ? "comicCommentsScroll" : "commentRepliesScroll")
    }

    @ViewBuilder
    private var bottomFooter: some View {
        if viewModel.isLoadingMore {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        } else if let loadMoreError = viewModel.loadMoreErrorMessage {
            VStack(spacing: 8) {
                Text(verbatim: loadMoreError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button(localization.text("common.reload")) {
                    loadMoreID = UUID()
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isLoading || viewModel.isLoadingMore)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        } else {
            VStack(spacing: 4) {
                Text(localization.text("comments.page", viewModel.page, viewModel.pages))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(localization.text("comments.total", viewModel.total))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("commentsPageStatus")
        }
    }

    private func requestRefresh() {
        loadMoreID = nil
        refreshID = UUID()
    }

    private var canCompose: Bool {
        allowComment && appState.isLoggedIn && parent?.isHidden != true
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !appState.isLoggedIn {
                Text(localization.text("comments.compose.loginRequired"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !allowComment || parent?.isHidden == true {
                Text(localization.text("comments.compose.disabled"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    localization.text(parent == nil ? "comments.compose.placeholder" : "comments.compose.replyPlaceholder"),
                    text: $draft,
                    axis: .vertical
                )
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
                .disabled(!canCompose || viewModel.isSending || submissionID != nil)
                .accessibilityIdentifier("commentComposer")
                Button {
                    guard canCompose, submissionID == nil, !viewModel.isSending else { return }
                    pendingRefresh = false
                    submissionDraft = draft
                    submissionID = UUID()
                } label: {
                    Label(
                        localization.text(viewModel.isSending || submissionID != nil ? "comments.compose.sending" : "comments.compose.send"),
                        systemImage: "paperplane.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("commentSendButton")
                .disabled(
                    !canCompose || viewModel.isSending || submissionID != nil
                    || draft.utf8.count > CommentInput.maximumUTF8Bytes
                    || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || draft.count > CommentInput.maximumLength
                )
            }
            if let error = viewModel.submissionErrorMessage {
                Text(verbatim: error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if canCompose {
                if draft.utf8.count > CommentInput.maximumUTF8Bytes {
                    Text(localization.text("comments.error.contentTooLong"))
                        .font(.caption2)
                        .foregroundStyle(.red)
                } else {
                    let count = draft.count
                    Text(localization.text("comments.compose.limit", count, CommentInput.maximumLength))
                        .font(.caption2)
                        .foregroundStyle(count > CommentInput.maximumLength ? .red : .secondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
    }
}

private struct CommentCard: View {
    let comment: PicaComment
    var onReplies: (() -> Void)?
    @ObservedObject private var localization = AppLocalization.shared
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if comment.isHidden {
                Label(localization.text("comments.hidden"), systemImage: "eye.slash")
                    .foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    if let avatar = comment.user?.avatar, !avatar.url.isEmpty {
                        ComicAsyncImage(url: avatar.url, maximumPixelDimension: 128)
                            .frame(width: 36, height: 36)
                            .clipShape(Circle())
                    } else {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.system(size: 36))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: comment.user.flatMap { $0.name.isEmpty ? nil : $0.name }
                             ?? localization.text("comments.unknownUser"))
                            .font(.subheadline.weight(.semibold))
                        if let title = comment.user?.title, !title.isEmpty {
                            Text(verbatim: title)
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                        }
                        Text(AppRelativeTime.string(from: comment.createdAt, locale: localization.locale))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if comment.isTop {
                        Text(localization.text("comments.pinned"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                let canExpand = comment.content.utf8.count > 240 || comment.content.contains("\n")
                Text(verbatim: comment.content)
                    .font(.body)
                    .lineSpacing(4)
                    .lineLimit(canExpand && !expanded ? 6 : nil)
                    .fixedSize(horizontal: false, vertical: true)
                if canExpand {
                    Button(localization.text(expanded ? "comments.collapse" : "comments.expand")) {
                        expanded.toggle()
                    }
                    .font(.subheadline)
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                }
                HStack(spacing: 16) {
                    Label("\(comment.likesCount)", systemImage: "heart")
                        .foregroundStyle(.secondary)
                    if let onReplies {
                        Button(action: onReplies) {
                            if comment.repliesCount > 0 {
                                Label(localization.text("comments.replies.count", comment.repliesCount), systemImage: "text.bubble")
                            } else {
                                Label(localization.text("comments.replies"), systemImage: "text.bubble")
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("commentRepliesButton-\(comment.id)")
                    }
                }
                .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.05), lineWidth: 1)
        )
    }
}
