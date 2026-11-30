import Foundation

/// Provides typed PicACG operations above the signed HTTP client.
actor PicaAPIService {
    static let shared = PicaAPIService()
    private let paginatedRequestBatchSize = 2
    
    private init() {}
    
    // MARK: - Auth
    /// Authenticates an account and returns its token for the session owner to install.
    func login(username: String, password: String) async throws -> String {
        let payload = LoginPayload(email: username, password: password)
        let response: BaseResponse<LoginResponse> = try await APIClient.shared.request(
            .post,
            path: "auth/sign-in",
            body: payload
        )
        return response.data.token
    }
    
    /// Creates a new PicACG account.
    func register(email: String, password: String, name: String, birthday: String, gender: String) async throws {
        let body = RegisterPayload(
            email: email,
            password: password,
            name: name,
            birthday: birthday,
            gender: gender
        )
        let _: BaseResponse<EmptyResponse> = try await APIClient.shared.request(.post, path: "auth/register", body: body)
    }
    
    /// Performs the account's daily check-in action.
    func punchIn(generation: UInt64) async throws {
        let _: BaseResponse<EmptyResponse> = try await APIClient.shared.request(
            .post, path: "users/punch-in", expectedGeneration: generation
        )
    }
    
    // MARK: - Categories
    /// Returns app-compatible categories, excluding web-only entries.
    func fetchCategories() async throws -> [PicaCategory] {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            return ScreenshotMockFixtures.categories
        }
        #endif
        let response: BaseResponse<CategoriesResponse> = try await APIClient.shared.request(.get, path: "categories")
        return response.data.categories.filter { !($0.isWeb == true) }
    }
    
    // MARK: - Comics
    /// Fetches one page of comics matching the supplied query fields.
    func fetchComics(payload: ComicsPayload) async throws -> ComicsList {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            let docs = ScreenshotMockFixtures.comics(for: .latest)
            return ComicsList(docs: docs, limit: docs.count, page: 1, pages: 1, total: docs.count)
        }
        #endif
        let response: BaseResponse<ComicsResponse> = try await APIClient.shared.request(
            .get,
            path: "comics",
            query: payload.query
        )
        return response.data.comics
    }
    
    /// Fetches complete metadata for one comic.
    func fetchComicDetail(id: String, generation: UInt64? = nil) async throws -> ComicDetail {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            return ScreenshotMockFixtures.comicDetail(id: id)
        }
        #endif
        let response: BaseResponse<ComicDetailsResponse> = try await APIClient.shared.request(
            .get,
            path: "comics/\(id)",
            expectedGeneration: generation
        )
        return response.data.comic
    }
    /// Fetches one page of comments for a comic.
    func fetchComicComments(id: String, page: Int) async throws -> PicaCommentsPage {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            return ScreenshotMockFixtures.comments(comicID: id)
        }
        #endif
        let response: BaseResponse<PicaCommentsResponse> = try await APIClient.shared.request(
            .get,
            path: "comics/\(id)/comments",
            query: ["page": String(page)]
        )
        return response.data.comments
    }

    /// Fetches one page of replies for a comment.
    func fetchCommentReplies(id: String, page: Int) async throws -> PicaCommentsPage {
        let response: BaseResponse<PicaCommentsResponse> = try await APIClient.shared.request(
            .get,
            path: "comments/\(id)/childrens",
            query: ["page": String(page)]
        )
        return response.data.comments
    }
    /// Posts a top-level comment for a comic.
    func postComment(comicID: String, content: String) async throws {
        let response: CommentWriteResponse = try await APIClient.shared.request(
            .post,
            path: "comics/\(comicID)/comments",
            body: CommentContentPayload(content: content),
            retry: false
        )
        try response.validate()
    }

    /// Posts a reply to an existing comment.
    func postCommentReply(commentID: String, content: String) async throws {
        let response: CommentWriteResponse = try await APIClient.shared.request(
            .post,
            path: "comments/\(commentID)",
            body: CommentContentPayload(content: content),
            retry: false
        )
        try response.validate()
    }

    /// Deletes a comment using the server's permission rules.
    func deleteComment(id: String) async throws {
        let response: CommentWriteResponse = try await APIClient.shared.request(
            .post,
            path: "comments/\(id)/delete",
            retry: false
        )
        try response.validate()
    }

    /// Toggles the authenticated user's like state for a comment.
    func toggleCommentLike(id: String) async throws -> ActionResponse {
        let response: BaseResponse<ActionResponse> = try await APIClient.shared.request(
            .post,
            path: "comments/\(id)/like",
            body: [String: String](),
            retry: false
        )
        guard response.code == 200 else {
            throw APIError.serverError(response.code, response.message)
        }
        return response.data
    }

    /// Reports a comment; the server determines the account's report permissions.
    func reportComment(id: String) async throws {
        let response: CommentWriteResponse = try await APIClient.shared.request(
            .post,
            path: "comments/\(id)/report",
            body: [String: String](),
            retry: false
        )
        try response.validate()
    }

    
    /// Fetches and combines every chapter page for a comic.
    func fetchChapters(id: String) async throws -> [PicaChapter] {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            return ScreenshotMockFixtures.chapters(comicID: id)
        }
        #endif
        let url = "comics/\(id)/eps"
        let firstResponse: BaseResponse<ChaptersResponse> = try await APIClient.shared.request(
            .get,
            path: url,
            query: ["page": "1"]
        )
        var chapters = firstResponse.data.eps.docs
        let totalPages = firstResponse.data.eps.pages
        
        if totalPages > 1 {
            let responses: [BaseResponse<ChaptersResponse>] = try await fetchAdditionalPages(totalPages: totalPages) { page in
                try await APIClient.shared.request(.get, path: url, query: ["page": String(page)])
            }
            for result in responses {
                chapters.append(contentsOf: result.data.eps.docs)
            }
        }
        return chapters
    }
    
    /// Fetches and combines every image page for a chapter order.
    func fetchChapterImages(id: String, order: Int) async throws -> ([ChapterImage], String) {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            return ScreenshotMockFixtures.chapterImages(comicID: id, order: order)
        }
        #endif
        let url = "comics/\(id)/order/\(order)/pages"
        let firstResponse: BaseResponse<FetchChapterImagesResponse> = try await APIClient.shared.request(
            .get,
            path: url,
            query: ["page": "1"]
        )
        var images = firstResponse.data.pages.docs
        let totalPages = firstResponse.data.pages.pages
        let title = firstResponse.data.ep.title
        
        if totalPages > 1 {
            let responses: [BaseResponse<FetchChapterImagesResponse>] = try await fetchAdditionalPages(totalPages: totalPages) { page in
                try await APIClient.shared.request(.get, path: url, query: ["page": String(page)])
            }
            for result in responses {
                images.append(contentsOf: result.data.pages.docs)
            }
        }
        return (images, title)
    }
    
    /// Fetches comics recommended for a detail page.
    func fetchRecommendations(id: String) async throws -> [ComicSummary] {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            return ScreenshotMockFixtures.recommendations(excluding: id)
        }
        #endif
        let response: BaseResponse<RecommendComics> = try await APIClient.shared.request(
            .get,
            path: "comics/\(id)/recommendation"
        )
        return response.data.comics
    }
    
    /// Toggles the authenticated user's like state for a comic.
    func likeComic(id: String, generation: UInt64) async throws -> ActionResponse {
        let response: BaseResponse<ActionResponse> = try await APIClient.shared.request(
            .post,
            path: "comics/\(id)/like",
            retry: false,
            expectedGeneration: generation
        )
        return response.data
    }
    
    /// Toggles the authenticated user's favorite state for a comic.
    func favoriteComic(id: String, generation: UInt64) async throws -> ActionResponse {
        let response: BaseResponse<ActionResponse> = try await APIClient.shared.request(
            .post,
            path: "comics/\(id)/favourite",
            retry: false,
            expectedGeneration: generation
        )
        return response.data
    }
    
    // MARK: - Search
    /// Searches comics and sends pagination through the URL query.
    func searchComics(keyword: String, page: Int = 1, sort: ComicSortType = .dd) async throws -> ComicsList {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            let docs = trimmed.isEmpty
                ? ScreenshotMockFixtures.recommendedComics
                : ScreenshotMockFixtures.recommendedComics.filter {
                    $0.title.localizedCaseInsensitiveContains(trimmed)
                        || $0.author.localizedCaseInsensitiveContains(trimmed)
                        || $0.tags.contains(where: { $0.localizedCaseInsensitiveContains(trimmed) })
                }
            return ComicsList(docs: docs, limit: docs.count, page: 1, pages: 1, total: docs.count)
        }
        #endif
        let payload = SearchPayload(keyword: keyword, sort: sort)
        let response: BaseResponse<SearchResponse> = try await APIClient.shared.request(
            .post,
            path: "comics/advanced-search?page=\(page)",
            body: payload
        )
        return response.data.comics
    }
    
    /// Fetches trending keywords used by search suggestions.
    func fetchHotSearchWords() async throws -> [String] {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            return ScreenshotMockFixtures.hotSearchWords
        }
        #endif
        let response: BaseResponse<HotSearchWordsResponse> = try await APIClient.shared.request(.get, path: "keywords")
        return response.data.keywords
    }
    
    // MARK: - User
    /// Fetches the authenticated user's profile.
    func fetchUserProfile(generation: UInt64) async throws -> UserProfileResponse {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            return ScreenshotMockFixtures.userProfile
        }
        #endif
        let response: BaseResponse<UserProfileResponse> = try await APIClient.shared.request(
            .get, path: "users/profile", expectedGeneration: generation
        )
        return response.data
    }
    
    /// Fetches one page of the authenticated user's favorite comics.
    func fetchFavoriteComics(
        page: Int = 1,
        sort: ComicSortType = .dd,
        generation: UInt64
    ) async throws -> ComicsList {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            let docs = ScreenshotMockFixtures.recommendedComics
            return ComicsList(docs: docs, limit: docs.count, page: 1, pages: 1, total: docs.count)
        }
        #endif
        let response: BaseResponse<ComicsResponse> = try await APIClient.shared.request(
            .get,
            path: "users/favourite",
            query: ["page": String(page), "s": sort.rawValue],
            expectedGeneration: generation
        )
        return response.data.comics
    }
    
    /// Replaces the authenticated user's password.
    func updatePassword(oldPassword: String, newPassword: String) async throws {
        let _: BaseResponse<EmptyResponse> = try await APIClient.shared.request(
            .put,
            path: "users/password",
            body: PasswordUpdatePayload(oldPassword: oldPassword, newPassword: newPassword)
        )
    }
    
    /// Replaces the authenticated user's avatar.
    func updateAvatar(base64: String) async throws {
        let _: BaseResponse<EmptyResponse> = try await APIClient.shared.request(
            .put,
            path: "users/avatar",
            body: AvatarUpdatePayload(avatar: "data:image/jpeg;base64,\(base64)")
        )
    }
    
    /// Replaces editable profile text.
    func updateProfile(slogan: String) async throws {
        let _: BaseResponse<EmptyResponse> = try await APIClient.shared.request(
            .put,
            path: "users/profile",
            body: ProfileUpdatePayload(slogan: slogan)
        )
    }
    
    // MARK: - Rank
    /// Fetches comics ranked within a selected time window.
    func fetchComicRank(type: ComicRankType) async throws -> ComicsList {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            let mode: HomeDisplayMode = switch type {
            case .daily: .daily
            case .weekly: .weekly
            case .monthly: .monthly
            }
            let docs = ScreenshotMockFixtures.comics(for: mode)
            return ComicsList(docs: docs, limit: docs.count, page: 1, pages: 1, total: docs.count)
        }
        #endif
        let response: BaseResponse<ComicRankResponse> = try await APIClient.shared.request(
            .get,
            path: "comics/leaderboard",
            query: ["tt": type.rawValue, "ct": "VC"]
        )
        let comics = response.data.comics
        return ComicsList(
            docs: comics,
            limit: comics.count,
            page: 1,
            pages: 1,
            total: comics.count
        )
    }
    
    // MARK: - Random
    /// Fetches a random discovery collection.
    func fetchRandomComics() async throws -> ComicsList {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            let docs = ScreenshotMockFixtures.recommendedComics
            return ComicsList(docs: docs, limit: docs.count, page: 1, pages: 1, total: docs.count)
        }
        #endif
        let response: BaseResponse<RandomComicsResponse> = try await APIClient.shared.request(.get, path: "comics/random")
        return response.data.comics
    }
    
    // MARK: - Notifications
    /// Fetches one page of account notifications.
    func fetchNotifications(page: Int = 1) async throws -> NotificationsList {
        let response: BaseResponse<NotificationsResponse> = try await APIClient.shared.request(
            .get,
            path: "users/notifications",
            query: ["page": String(page)]
        )
        return response.data.notifications
    }

    private func fetchAdditionalPages<Response: Sendable>(
        totalPages: Int,
        request: @escaping @Sendable (Int) async throws -> Response
    ) async throws -> [Response] {
        guard totalPages > 1 else { return [] }

        var responsesByPage: [Int: Response] = [:]
        var nextPage = 2

        while nextPage <= totalPages {
            let upperBound = min(totalPages, nextPage + paginatedRequestBatchSize - 1)
            let batchPages = Array(nextPage...upperBound)

            try await withThrowingTaskGroup(of: (Int, Response).self) { group in
                for page in batchPages {
                    group.addTask {
                        (page, try await request(page))
                    }
                }

                for try await (page, response) in group {
                    responsesByPage[page] = response
                }
            }

            nextPage = upperBound + 1
        }

        return (2...totalPages).compactMap { responsesByPage[$0] }
    }
}

// MARK: - Helpers
/// Empty data marker used by successful mutation responses.
nonisolated struct EmptyResponse: Decodable, Sendable {}

/// Write endpoints may omit data or return null; only the business result decides success.
nonisolated struct CommentWriteResponse: Decodable, Sendable {
    let code: Int
    let message: String

    func validate() throws {
        guard code == 200 else { throw APIError.serverError(code, message) }
    }
}

private nonisolated struct CommentContentPayload: Encodable, Sendable {
    let content: String
}
