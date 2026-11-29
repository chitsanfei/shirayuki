import Foundation
import Combine
#if DEBUG
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

/// Loads home discovery, ranking, and category content.
@MainActor
final class HomeViewModel: ObservableViewModel {
    @Published var comics: [ComicSummary] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var currentPage = 1
    @Published var totalPages = 1
    @Published var selectedMode: HomeDisplayMode = .recommended
    @Published private(set) var lastLoadedPageIDs: [String] = []
    @Published private(set) var lastEvaluatedBlockedRevision: UInt64 = 0

    private var seenComicIDs: Set<String> = []
    private var seededScope: AppState.AccountScope?
    private var loadToken = UUID()
    private var recommendationContinuation = RecommendationContinuation()
    private let maximumRecommendedBatches = 24
    private struct RecommendationContinuation {
        /// The next server page to probe for each tag.
        var tagPages: [String: Int] = [:]
        var exhaustedTags: Set<String> = []
        var lastTag: String?
    }

    private struct RecommendationBatch {
        var docs: [ComicSummary]
        var page: Int
        var pages: Int
        var continuation: RecommendationContinuation
    }
    /// How many server pages of one tag a single batch may walk while looking
    /// for comics that are not on screen yet.
    private static let maximumRecommendedPageProbes = 3

    init() {
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            let items = ScreenshotMockFixtures.comics(for: .recommended)
            self.comics = items
            self.currentPage = 1
            self.totalPages = 1
            self.lastLoadedPageIDs = items.map(\.id)
            self.seenComicIDs = Set(items.map(\.id))
        }
        #endif
    }

    // Match ReaderViewModel's nonisolated deinit so releasing HomeViewModel from
    // synchronous XCTest methods does not invoke Swift 6.2's back-deployed
    // MainActor deinit runtime helper under XCTest's task-local scope.
    nonisolated deinit {}

    var navigationTitle: String {
        selectedMode.displayName
    }

    func loadHome() async {
        await loadComics(reset: true)
    }

    func refresh() async {
        await loadComics(reset: true)
    }

    func loadComics(reset: Bool = false) async {
        let token = UUID()
        loadToken = token
        let mode = selectedMode

        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            let items = ScreenshotMockFixtures.comics(for: mode)
            comics = items
            currentPage = 1
            totalPages = 1
            lastLoadedPageIDs = items.map(\.id)
            seenComicIDs = Set(items.map(\.id))
            errorMessage = nil
            isLoading = false
            return
        }
        #endif

        if reset {
            currentPage = 1
            comics = []
            seenComicIDs = []
        }

        isLoading = true
        errorMessage = nil
        defer {
            if loadToken == token {
                isLoading = false
            }
        }
        #if DEBUG
        if HomeUITestFixtures.isEnabled {
            await HomeUITestFixtures.ensureImagesSeeded()
            guard loadToken == token else { return }
            let items = HomeUITestFixtures.comics
            comics = items
            currentPage = 1
            totalPages = 1
            lastLoadedPageIDs = items.map(\.id)
            return
        }
        #endif
        seedPreferencesIfNeeded()

        do {
            var incoming: [ComicSummary] = []
            var nextContinuation: RecommendationContinuation?
            var resolvedPage = currentPage
            var resolvedPages = totalPages
            switch mode {
            case .recommended:
                let batch = await loadRecommendedBatch(reset: reset)
                incoming = batch.docs
                resolvedPage = batch.page
                resolvedPages = batch.pages
                nextContinuation = batch.continuation
            case .latest:
                let pool = try await loadLatestPages(
                    startingAt: currentPage,
                    count: 1
                )
                incoming = pool.docs
                resolvedPage = pool.page
                resolvedPages = pool.pages
            case .daily:
                let result = try await PicaAPIService.shared.fetchComicRank(type: .daily)
                incoming = result.docs
                resolvedPage = result.page
                resolvedPages = result.pages
            case .weekly:
                let result = try await PicaAPIService.shared.fetchComicRank(type: .weekly)
                incoming = result.docs
                resolvedPage = result.page
                resolvedPages = result.pages
            case .monthly:
                let result = try await PicaAPIService.shared.fetchComicRank(type: .monthly)
                incoming = result.docs
                resolvedPage = result.page
                resolvedPages = result.pages
            }

            guard loadToken == token else { return }
            if let nextContinuation { recommendationContinuation = nextContinuation }
            currentPage = resolvedPage
            totalPages = resolvedPages
            let fresh = incoming.filter { seenComicIDs.insert($0.id).inserted }
            if reset {
                comics = fresh
            } else {
                comics.append(contentsOf: fresh)
            }
            lastLoadedPageIDs = fresh.map(\.id)
        } catch {
            guard loadToken == token else { return }
            handleError(error)
        }
    }

    /// Loads consecutive latest pages. The recommended feed uses a small pool
    /// so the random lead has a latest stream behind it.
    private func loadLatestPages(startingAt startPage: Int, count: Int) async throws
        -> (docs: [ComicSummary], page: Int, pages: Int) {
        var collected: [ComicSummary] = []
        var lastPage = startPage
        var lastTotalPages = totalPages
        var didLoadAnyPage = false

        for offset in 0..<max(count, 1) {
            let targetPage = startPage + offset
            do {
                let result = try await PicaAPIService.shared.fetchComics(
                    payload: makePayload(page: targetPage)
                )
                didLoadAnyPage = true
                collected.append(contentsOf: result.docs)
                lastPage = result.page
                lastTotalPages = result.pages
                if result.page >= result.pages {
                    break
                }
            } catch {
                // Only the first page is mandatory; extra pool pages are best effort.
                if !didLoadAnyPage {
                    throw error
                }
                break
            }
        }

        return (collected, lastPage, lastTotalPages)
    }

    /// Recommended comics come from the user's liked tags, never from the
    /// latest stream. Distinct eligible tags are sampled per batch and the
    /// results are shuffled, so neither the first card nor the rest follows
    /// upload time.
    private func loadRecommendedBatch(reset: Bool) async
        -> RecommendationBatch {
        let batchPage = max(currentPage, 1)
        let eligibleTags = recommendationTags()
        var continuation = recommendationContinuation
        if reset {
            continuation.tagPages.removeAll()
            continuation.exhaustedTags.removeAll()
        }
        let selectedTags = Self.selectRecommendedBatchTags(
            candidates: eligibleTags,
            exhaustedKeys: continuation.exhaustedTags,
            lastTag: continuation.lastTag,
            maxCount: reset ? 3 : 1
        )

        var knownIDs = seenComicIDs
        var collected: [ComicSummary] = []
        for tag in selectedTags {
            let key = FeedMemoryBias.normalize(tag)
            var page = continuation.tagPages[key] ?? 1
            var exhaustedTag = false
            for _ in 0..<Self.maximumRecommendedPageProbes {
                let payload = ComicsPayload(
                    page: page,
                    c: nil,
                    s: .ld,
                    t: tag,
                    a: nil,
                    ct: nil,
                    ca: nil
                )
                guard let result = try? await PicaAPIService.shared.fetchComics(payload: payload) else { break }
                let step = Self.recommendedBatchStep(
                    fetched: result.docs,
                    resultPage: result.page,
                    totalPages: result.pages,
                    seenIDs: knownIDs
                )
                page = step.nextPage
                if !step.fresh.isEmpty {
                    collected.append(contentsOf: step.fresh)
                    knownIDs.formUnion(step.fresh.map(\.id))
                    break
                }
                guard step.shouldProbeAgain else {
                    exhaustedTag = result.page >= result.pages
                    break
                }
            }
            if exhaustedTag {
                continuation.exhaustedTags.insert(key)
            } else {
                continuation.tagPages[key] = page
            }
        }

        if !selectedTags.isEmpty {
            continuation.lastTag = selectedTags.last
        }

        if collected.isEmpty {
            collected = await randomRankBatch()
        }

        let hasUnexhaustedTags = eligibleTags.contains {
            !continuation.exhaustedTags.contains(FeedMemoryBias.normalize($0))
        }
        let nextPage = Self.recommendedBatchLimit(
            page: batchPage,
            maximumBatches: maximumRecommendedBatches,
            foundComics: !collected.isEmpty,
            hasUnexhaustedTags: hasUnexhaustedTags
        )
        var seen = Set<String>()
        let unique = collected.filter { seen.insert($0.id).inserted }
        return RecommendationBatch(
            docs: unique.shuffled(),
            page: batchPage,
            pages: nextPage,
            continuation: continuation
        )
    }

    nonisolated static func recommendedBatchLimit(
        page: Int,
        maximumBatches: Int,
        foundComics: Bool,
        hasUnexhaustedTags: Bool
    ) -> Int {
        guard foundComics || hasUnexhaustedTags else { return page }
        return min(page + 1, maximumBatches)
    }

    /// Selects up to `maxCount` distinct non-exhausted recommendation tags for
    /// a batch without duplicating the same single eligible tag.
    nonisolated static func selectRecommendedBatchTags(
        candidates: [String],
        exhaustedKeys: Set<String>,
        lastTag: String?,
        maxCount: Int
    ) -> [String] {
        guard maxCount > 0 else { return [] }
        var seen = Set<String>()
        var available: [String] = []
        for tag in candidates {
            let key = FeedMemoryBias.normalize(tag)
            guard !key.isEmpty,
                  !exhaustedKeys.contains(key),
                  seen.insert(key).inserted else { continue }
            available.append(tag)
        }
        guard !available.isEmpty else { return [] }

        let avoided = lastTag.map(FeedMemoryBias.normalize)
        var nonAvoided = available.filter { FeedMemoryBias.normalize($0) != avoided }.shuffled()
        let avoidedTags = available.filter { FeedMemoryBias.normalize($0) == avoided }
        var pool = nonAvoided
        pool.append(contentsOf: avoidedTags)
        nonAvoided.removeAll(keepingCapacity: false)
        return Array(pool.prefix(maxCount))
    }

    /// One recommendation tag page. Keeps only comics that are not already on
    /// screen and returns the page the next batch should request for this tag,
    /// wrapping to page 1 once the tag's last page is reached so newly uploaded
    /// matches can still surface. ID de-duplication is preserved across batches.
    nonisolated static func recommendedBatchStep(
        fetched: [ComicSummary],
        resultPage: Int,
        totalPages: Int,
        seenIDs: Set<String>
    ) -> (fresh: [ComicSummary], nextPage: Int, shouldProbeAgain: Bool) {
        var batchSeen = Set<String>()
        let fresh = fetched.filter { comic in
            !seenIDs.contains(comic.id) && batchSeen.insert(comic.id).inserted
        }
        let hasMorePages = resultPage < totalPages
        return (
            fresh,
            hasMorePages ? max(resultPage, 1) + 1 : 1,
            hasMorePages && !fetched.isEmpty
        )
    }

    private func recommendationTags() -> [String] {
        guard FeedPreferenceStore.shared.isPersonalizationEnabled else { return [] }
        let profile = UserMemoryStore.shared.profile
        let disliked = Set((profile?.dislikedTags ?? []).map(FeedMemoryBias.normalize))
        let learned = FeedPreferenceStore.shared.topTags(limit: 16).map(\.tag)
        let candidates = (profile?.likedTags ?? []) + learned
        var seen = Set<String>()
        var result: [String] = []
        for tag in candidates {
            let display = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = FeedMemoryBias.normalize(display)
            guard !key.isEmpty,
                  !disliked.contains(key),
                  seen.insert(key).inserted else { continue }
            result.append(display)
        }
        return result
    }

    /// Fall back to a random chart when tag probes produce no comics.
    private func randomRankBatch() async -> [ComicSummary] {
        let rankTypes: [ComicRankType] = [.daily, .weekly, .monthly]
        guard let type = rankTypes.randomElement(),
              let result = try? await PicaAPIService.shared.fetchComicRank(type: type) else {
            return []
        }
        return result.docs
    }

    func seedPreferencesIfNeeded() {
        #if DEBUG
        if HomeUITestFixtures.isEnabled || ScreenshotMockMode.isEnabled { return }
        #endif
        guard let scope = AppState.shared.accountScope, seededScope != scope else { return }
        seededScope = scope
        Task { @MainActor in
            guard AppState.shared.accountScope == scope,
                  let favorites = try? await PicaAPIService.shared.fetchFavoriteComics(
                      page: 1,
                      sort: .dd
                  ),
                  AppState.shared.accountScope == scope else { return }
            FeedPreferenceStore.shared.seed(from: favorites.docs)
        }
    }

    func selectMode(_ mode: HomeDisplayMode) async {
        guard selectedMode != mode else { return }
        selectedMode = mode
        await loadComics(reset: true)
    }

    func loadNextPage() async {
        guard !isLoading, currentPage < totalPages else { return }
        guard selectedMode == .latest || selectedMode == .recommended else { return }
        currentPage += 1
        await loadComics()
    }

    func visibleComics(for snapshot: BlockedWordSnapshot) -> [ComicSummary] {
        PicaAgentAdapters.visibleComics(comics, snapshot: snapshot)
    }

    func shouldLoadFilteredPage(for snapshot: BlockedWordSnapshot) -> Bool {
        guard !isLoading,
              selectedMode == .latest || selectedMode == .recommended,
              currentPage < totalPages else { return false }
        if selectedMode == .recommended, lastLoadedPageIDs.isEmpty { return true }
        let latestIDs = Set(lastLoadedPageIDs)
        let latest = comics.filter { latestIDs.contains($0.id) }
        return !latest.isEmpty && PicaAgentAdapters.visibleComics(latest, snapshot: snapshot).isEmpty
    }

    func resultsHiddenAtTerminal(for snapshot: BlockedWordSnapshot) -> Bool {
        !comics.isEmpty && currentPage >= totalPages && visibleComics(for: snapshot).isEmpty
    }

    func recordBlockedRevision(_ revision: UInt64) {
        lastEvaluatedBlockedRevision = revision
    }

    private func makePayload(page: Int) -> ComicsPayload {
        ComicsPayload(
            page: page,
            c: nil,
            s: .dd,
            t: nil,
            a: nil,
            ct: nil,
            ca: nil
        )
    }
}

/// Discovery feed selected on the home screen.
enum HomeDisplayMode: String, CaseIterable, Identifiable {
    case recommended
    case latest
    case daily
    case weekly
    case monthly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .recommended: return AppLocalization.text("home.recommended")
        case .latest: return AppLocalization.text("home.mode.latest")
        case .daily: return AppLocalization.text("rank.daily")
        case .weekly: return AppLocalization.text("rank.weekly")
        case .monthly: return AppLocalization.text("rank.monthly")
        }
    }

    var systemImage: String {
        switch self {
        case .recommended: return "sparkles"
        case .latest: return "clock.arrow.circlepath"
        case .daily: return "sun.max.fill"
        case .weekly: return "calendar"
        case .monthly: return "moon.stars.fill"
        }
    }
}

#if DEBUG
/// Deterministic local comics, categories, preview pages, and synthetic PNGs
/// used by UI layout verification without network dependencies.
@MainActor
enum HomeUITestFixtures {
    static let portraitURL = "https://fixture.local/static/portrait.png"
    static let landscapeURL = "https://fixture.local/static/landscape.png"
    static let squareURL = "https://fixture.local/static/square.png"

    private static var didSeedImages = false

    static var isEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains("--ui-test-home-layout")
    }

    static var isPreviewLoadingMode: Bool {
        ProcessInfo.processInfo.arguments.contains("--ui-test-preview-loading")
    }

    static let comics: [ComicSummary] = [
        ComicSummary(
            id: "fixture-comic-1",
            title: "短标题",
            author: "",
            thumb: ImageDetail(fileServer: "https://fixture.local", path: "portrait.png", originalName: "portrait.png"),
            totalViews: 56_000,
            likesCount: 1_200,
            pagesCount: 24,
            epsCount: 1,
            finished: true,
            categories: [],
            tags: []
        ),
        ComicSummary(
            id: "fixture-comic-2",
            title: "这是一个用来验证两行标题与三标签卡片严格等高对齐的长标题测试漫画",
            author: "测试作者B",
            thumb: ImageDetail(fileServer: "https://fixture.local", path: "landscape.png", originalName: "landscape.png"),
            totalViews: 420_000,
            likesCount: 99_000,
            pagesCount: 209,
            epsCount: 12,
            finished: false,
            categories: ["同人", "纯爱", "全彩"],
            tags: ["标签A", "标签B", "标签C"]
        ),
        ComicSummary(
            id: "fixture-comic-3",
            title: "第三本测试漫画 · 方形封面",
            author: "测试作者C",
            thumb: ImageDetail(fileServer: "https://fixture.local", path: "square.png", originalName: "square.png"),
            totalViews: 19_000,
            likesCount: 4_500,
            pagesCount: 64,
            epsCount: 3,
            finished: true,
            categories: ["短篇"],
            tags: ["奇幻"]
        ),
        ComicSummary(
            id: "fixture-comic-4",
            title: "第四本测试漫画",
            author: "作者D",
            thumb: ImageDetail(fileServer: "https://fixture.local", path: "portrait.png", originalName: "portrait.png"),
            totalViews: 33_000,
            likesCount: 8_900,
            pagesCount: 112,
            epsCount: 5,
            finished: false,
            categories: ["日常"],
            tags: ["日常", "治愈"]
        )
    ]

    static let categories: [PicaCategory] = [
        PicaCategory(rawId: "cat-1", thumb: ImageDetail(fileServer: "https://fixture.local", path: "portrait.png", originalName: "portrait.png"), title: "短名"),
        PicaCategory(rawId: "cat-2", thumb: ImageDetail(fileServer: "https://fixture.local", path: "landscape.png", originalName: "landscape.png"), title: "超长分类名称测试一行截断对齐"),
        PicaCategory(rawId: "cat-3", thumb: ImageDetail(fileServer: "https://fixture.local", path: "square.png", originalName: "square.png"), title: "纯爱"),
        PicaCategory(rawId: "cat-4", thumb: ImageDetail(fileServer: "https://fixture.local", path: "portrait.png", originalName: "portrait.png"), title: "单行本"),
        PicaCategory(rawId: "cat-5", thumb: ImageDetail(fileServer: "https://fixture.local", path: "landscape.png", originalName: "landscape.png"), title: "短篇"),
        PicaCategory(rawId: "cat-6", thumb: ImageDetail(fileServer: "https://fixture.local", path: "square.png", originalName: "square.png"), title: "全彩")
    ]

    static let previewImages: [ChapterImage] = [
        ChapterImage(uid: "fixture-preview-1", id: "fixture-preview-1", offlineURL: landscapeURL),
        ChapterImage(uid: "fixture-preview-2", id: "fixture-preview-2", offlineURL: portraitURL),
        ChapterImage(uid: "fixture-preview-3", id: "fixture-preview-3", offlineURL: squareURL)
    ]

    static let userProfile = UserProfileResponse(
        user: UserProfile(
            id: "fixture-user-1",
            name: "白雪测试员",
            slogan: "漫画与清爽透明玻璃",
            title: "骑士",
            exp: 4_860,
            level: 12,
            avatar: ImageDetail(fileServer: "https://fixture.local", path: "square.png", originalName: "square.png"),
            comicsUploaded: 3
        )
    )

    static func ensureImagesSeeded() async {
        guard !didSeedImages else { return }
        didSeedImages = true
        let entries: [(url: String, data: Data)] = [
            (portraitURL, makeTestPNGData(width: 600, height: 900, topRGB: (45, 160, 125), bottomRGB: (88, 56, 145))),
            (landscapeURL, makeTestPNGData(width: 1_200, height: 800, topRGB: (64, 118, 210), bottomRGB: (218, 102, 134))),
            (squareURL, makeTestPNGData(width: 800, height: 800, topRGB: (235, 155, 72), bottomRGB: (52, 86, 118)))
        ]
        await ImageLoader.shared.seedMemoryImages(entries)
    }

    nonisolated static func makeTestPNGData(
        width: Int,
        height: Int,
        topRGB: (UInt8, UInt8, UInt8) = (45, 160, 125),
        bottomRGB: (UInt8, UInt8, UInt8) = (88, 56, 145)
    ) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return Data()
        }

        let colors = [
            CGColor(
                colorSpace: colorSpace,
                components: [CGFloat(topRGB.0) / 255, CGFloat(topRGB.1) / 255, CGFloat(topRGB.2) / 255, 1]
            )!,
            CGColor(
                colorSpace: colorSpace,
                components: [CGFloat(bottomRGB.0) / 255, CGFloat(bottomRGB.1) / 255, CGFloat(bottomRGB.2) / 255, 1]
            )!
        ] as CFArray

        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: CGFloat(height)),
                end: CGPoint(x: CGFloat(width), y: 0),
                options: []
            )
        }

        // Draw crisp inner framing bars so cropping or bleed is easy to spot visually.
        context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.45)
        context.setLineWidth(8)
        context.stroke(CGRect(x: 16, y: 16, width: width - 32, height: height - 32))

        guard let cgImage = context.makeImage() else { return Data() }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return Data() }
        return mutableData as Data
    }
}
#endif
