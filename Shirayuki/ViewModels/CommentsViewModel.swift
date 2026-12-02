import Foundation
import Combine

/// Coordinates accumulating infinite-scroll pages of comments or replies.
@MainActor
final class CommentsViewModel: ObservableObject {
    let comicID: String
    let commentID: String?

    @Published private(set) var comments: [PicaComment] = []
    @Published private(set) var page = 1
    @Published private(set) var pages = 1
    @Published private(set) var total = 0
    @Published private(set) var hasMorePages = false
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var loadMoreErrorMessage: String?
    @Published private(set) var isSending = false
    @Published private(set) var submissionErrorMessage: String?

    private let repository: any CommentRepository
    private var loadGeneration = 0
    private var seenCommentIDs = Set<String>()
    private static let maxConsecutiveDuplicatePages = 3

    init(
        comicID: String,
        commentID: String? = nil,
        repository: any CommentRepository = PicaCommentRepository()
    ) {
        self.comicID = comicID
        self.commentID = commentID
        self.repository = repository
    }

    /// Loads page 1 and replaces any previously loaded comments when complete.
    func loadInitial() async {
        guard !Task.isCancelled else { return }

        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        isLoadingMore = false
        defer {
            if generation == loadGeneration { isLoading = false }
        }

        do {
            let response = try await repository.comments(
                comicID: comicID,
                parentID: commentID,
                page: 1
            )
            try Task.checkCancellation()
            guard generation == loadGeneration else { return }

            var seen = Set<String>()
            comments = response.docs.filter { seen.insert($0.id).inserted }
            seenCommentIDs = seen
            let resolvedPage = max(1, response.page)
            let serverPages = max(1, response.pages)
            page = resolvedPage
            pages = max(resolvedPage, serverPages)
            total = max(0, response.total)
            hasMorePages = !response.docs.isEmpty && resolvedPage < serverPages
            hasLoaded = true
            errorMessage = nil
            loadMoreErrorMessage = nil
        } catch is CancellationError {
            // Cancellation never commits a partial page or an error state.
        } catch {
            guard generation == loadGeneration, !Task.isCancelled else { return }
            errorMessage = (error as? APIError)?.localizedDescription ?? error.localizedDescription
        }
    }

    /// Returns `true` only when the last visible comment appears and another page can be fetched.
    func shouldLoadNextPage(whenAppearing commentID: String) -> Bool {
        hasLoaded
            && !isLoading
            && !isLoadingMore
            && hasMorePages
            && loadMoreErrorMessage == nil
            && comments.last?.id == commentID
    }

    /// Triggers bottom pagination when the appearing row is the last loaded comment.
    func loadNextPageIfNeeded(for commentID: String) async {
        guard shouldLoadNextPage(whenAppearing: commentID) else { return }
        await loadNextPage()
    }

    /// Fetches and appends the next page while deduplicating across page boundaries.
    func loadNextPage() async {
        guard hasLoaded, !isLoading, !isLoadingMore, hasMorePages, !Task.isCancelled else { return }

        loadGeneration += 1
        let generation = loadGeneration
        isLoadingMore = true
        loadMoreErrorMessage = nil
        defer {
            if generation == loadGeneration { isLoadingMore = false }
        }

        do {
            for _ in 0..<Self.maxConsecutiveDuplicatePages {
                let nextPage = page + 1
                let response = try await repository.comments(
                    comicID: comicID,
                    parentID: commentID,
                    page: nextPage
                )
                try Task.checkCancellation()
                guard generation == loadGeneration else { return }

                let appended = response.docs.filter { seenCommentIDs.insert($0.id).inserted }
                comments.append(contentsOf: appended)
                let resolvedPage = max(nextPage, response.page)
                let serverPages = max(1, response.pages)
                page = resolvedPage
                pages = max(resolvedPage, serverPages)
                total = max(0, response.total)
                hasMorePages = !response.docs.isEmpty && resolvedPage < serverPages

                if !appended.isEmpty || !hasMorePages {
                    break
                }
            }
        } catch is CancellationError {
            // Cancellation never commits a partial page or an error state.
        } catch {
            guard generation == loadGeneration, !Task.isCancelled else { return }
            loadMoreErrorMessage = (error as? APIError)?.localizedDescription ?? error.localizedDescription
        }
    }

    /// Sends one comment or reply. The caller owns the draft and may clear it only on success.
    func submit(content: String) async -> Bool {
        guard !isSending, !Task.isCancelled else { return false }
        let draft = content

        do {
            let validated = try CommentInput.validatedContent(draft)
            let mutation: CommentMutation
            if let commentID {
                mutation = .reply(commentID: commentID, content: validated)
            } else {
                mutation = .post(content: validated)
            }

            isSending = true
            defer { isSending = false }
            try await repository.perform(comicID: comicID, mutation: mutation)
            submissionErrorMessage = nil
            return true
        } catch {
            submissionErrorMessage = error.localizedDescription
            return false
        }
    }

    func clearSubmissionError() {
        submissionErrorMessage = nil
    }
}
