#if DEBUG
import CoreGraphics
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Detects and configures deterministic screenshot-mock mode driven by launch
/// arguments or environment variables.
nonisolated enum ScreenshotMockMode {
    static let launchArgument = "--screenshot-mock"
    static let uiTestMockSessionArgument = "-uitest-mock-session"
    static let uiTestUnauthenticatedArgument = "-uitest-unauthenticated"
    static let uiTestResetAgentPositionArgument = "-uitest-reset-agent-position"
    static let environmentKey = "SHIRAYUKI_SCREENSHOT_MOCK"
    static let themeEnvironmentKey = "SHIRAYUKI_SCREENSHOT_THEME"
    static let languageEnvironmentKey = "SHIRAYUKI_SCREENSHOT_LANGUAGE"

    static var isShowcaseCapture: Bool {
        let info = ProcessInfo.processInfo
        return info.arguments.contains(launchArgument)
            || info.environment[environmentKey] == "1"
    }

    static var isEnabled: Bool {
        isShowcaseCapture
            || ProcessInfo.processInfo.arguments.contains(uiTestMockSessionArgument)
    }

    static var preferredTheme: AppThemeMode {
        let raw = ProcessInfo.processInfo.environment[themeEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return AppThemeMode(rawValue: raw) ?? .light
    }

    static var preferredLanguage: AppLanguage {
        let raw = ProcessInfo.processInfo.environment[languageEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return AppLanguage(rawValue: raw) ?? .simplifiedChinese
    }
}

/// Self-contained fixture catalog and local asset resolver for screenshot mode.
/// All covers, reader pages, and user avatars come from bundled Xcode assets.
nonisolated enum ScreenshotMockFixtures {
    static let mockHost = "https://mock.shirayuki.local"

    private static let coverFileNames = [
        "mock-cover-01.png",
        "mock-cover-02.png",
        "mock-cover-03.png",
        "mock-cover-04.png",
        "mock-cover-05.png",
        "mock-cover-06.png"
    ]

    private static let readerFileNames = [
        "mock-reader-01.png",
        "mock-reader-02.png",
        "mock-reader-03.png"
    ]

    private static let avatarFileName = "mock-avatar.png"

    private static func thumb(_ fileName: String) -> ImageDetail {
        ImageDetail(fileServer: mockHost, path: fileName, originalName: fileName)
    }

    private static func chapterImageURL(_ fileName: String) -> String {
        "\(mockHost)/static/\(fileName)"
    }

    static let recommendedComics: [ComicSummary] = [
        ComicSummary(
            id: "mock-comic-1",
            title: "白雪夜行录",
            author: "千羽雪",
            thumb: thumb(coverFileNames[0]),
            totalViews: 184_200,
            likesCount: 16_800,
            pagesCount: 128,
            epsCount: 4,
            finished: false,
            categories: ["奇幻", "治愈", "全彩"],
            tags: ["雪原", "列车", "旅途"]
        ),
        ComicSummary(
            id: "mock-comic-2",
            title: "海风电车线",
            author: "南宫潮",
            thumb: thumb(coverFileNames[1]),
            totalViews: 96_500,
            likesCount: 8_420,
            pagesCount: 84,
            epsCount: 3,
            finished: true,
            categories: ["纯爱", "日常"],
            tags: ["海边", "黄昏", "青春"]
        ),
        ComicSummary(
            id: "mock-comic-3",
            title: "星穹图书馆",
            author: "木下苍",
            thumb: thumb(coverFileNames[2]),
            totalViews: 241_000,
            likesCount: 22_300,
            pagesCount: 192,
            epsCount: 8,
            finished: false,
            categories: ["奇幻", "悬疑"],
            tags: ["星辰", "古籍", "学院"]
        ),
        ComicSummary(
            id: "mock-comic-4",
            title: "霓虹雨夜 2099",
            author: "Kuroha",
            thumb: thumb(coverFileNames[3]),
            totalViews: 152_800,
            likesCount: 13_100,
            pagesCount: 146,
            epsCount: 6,
            finished: true,
            categories: ["科幻", "动作"],
            tags: ["赛博", "雨夜", "全彩"]
        ),
        ComicSummary(
            id: "mock-comic-5",
            title: "红叶茶寮手记",
            author: "秋津璃",
            thumb: thumb(coverFileNames[4]),
            totalViews: 78_900,
            likesCount: 7_240,
            pagesCount: 72,
            epsCount: 3,
            finished: true,
            categories: ["治愈", "短篇"],
            tags: ["和风", "茶室", "秋日"]
        ),
        ComicSummary(
            id: "mock-comic-6",
            title: "森之玻璃屋",
            author: "藤崎遥",
            thumb: thumb(coverFileNames[5]),
            totalViews: 112_400,
            likesCount: 9_860,
            pagesCount: 108,
            epsCount: 5,
            finished: false,
            categories: ["日常", "奇幻"],
            tags: ["植物", "温室", "手绘"]
        )
    ]

    static let latestComics: [ComicSummary] = [
        recommendedComics[1],
        recommendedComics[2],
        recommendedComics[3],
        recommendedComics[4],
        recommendedComics[5],
        recommendedComics[0]
    ]

    static func comics(for mode: HomeDisplayMode) -> [ComicSummary] {
        switch mode {
        case .recommended:
            return recommendedComics
        case .latest:
            return latestComics
        case .daily:
            return [recommendedComics[2], recommendedComics[0], recommendedComics[3], recommendedComics[1], recommendedComics[4], recommendedComics[5]]
        case .weekly:
            return [recommendedComics[0], recommendedComics[3], recommendedComics[2], recommendedComics[5], recommendedComics[1], recommendedComics[4]]
        case .monthly:
            return [recommendedComics[3], recommendedComics[2], recommendedComics[0], recommendedComics[4], recommendedComics[5], recommendedComics[1]]
        }
    }

    static let categories: [PicaCategory] = [
        PicaCategory(rawId: "mock-cat-1", thumb: thumb(coverFileNames[0]), title: "治愈系", description: "温暖安静的故事"),
        PicaCategory(rawId: "mock-cat-2", thumb: thumb(coverFileNames[1]), title: "纯爱", description: "心动的日常与海风"),
        PicaCategory(rawId: "mock-cat-3", thumb: thumb(coverFileNames[2]), title: "奇幻冒险", description: "星穹与异世界旅途"),
        PicaCategory(rawId: "mock-cat-4", thumb: thumb(coverFileNames[3]), title: "科幻未来", description: "霓虹雨夜与赛博都市"),
        PicaCategory(rawId: "mock-cat-5", thumb: thumb(coverFileNames[4]), title: "和风物语", description: "红叶茶寮与四季手记"),
        PicaCategory(rawId: "mock-cat-6", thumb: thumb(coverFileNames[5]), title: "全彩精选", description: "高饱和全彩画集"),
        PicaCategory(rawId: "mock-cat-7", thumb: thumb(coverFileNames[0]), title: "短篇集", description: "十分钟读完的精品短篇"),
        PicaCategory(rawId: "mock-cat-8", thumb: thumb(coverFileNames[2]), title: "单行本", description: "完结单行本收录"),
        PicaCategory(rawId: "mock-cat-9", thumb: thumb(coverFileNames[1]), title: "校园日常", description: "放学后的微风")
    ]

    static let userProfile = UserProfileResponse(
        user: UserProfile(
            id: "mock-user-1",
            birthday: "2002-01-18",
            email: "shirayuki@example.local",
            gender: "f",
            name: "白雪",
            slogan: "在雪夜翻开下一话",
            title: "雪原旅人",
            verified: true,
            exp: 6_840,
            level: 18,
            characters: ["knight"],
            createdAt: "2025-12-01T00:00:00.000Z",
            avatar: thumb(avatarFileName),
            isPunched: false,
            character: "knight",
            comicsUploaded: 4
        )
    )

    static let hotSearchWords: [String] = [
        "白雪", "列车", "治愈", "全彩", "短篇", "星穹"
    ]

    static func comicDetail(id: String) -> ComicDetail {
        let summary = recommendedComics.first(where: { $0.id == id }) ?? recommendedComics[0]
        return ComicDetail(
            id: summary.id,
            creator: Creator(
                id: "mock-creator-1",
                gender: "f",
                name: summary.author.isEmpty ? "千羽雪" : summary.author,
                exp: 3_200,
                level: 14,
                role: "knight",
                avatar: thumb(avatarFileName),
                characters: [],
                title: "连载作者",
                slogan: "雪国手账连载中"
            ),
            title: summary.title,
            description: "大雪封山的冬夜，驶向北境的最后一班列车悄然停靠在空无一人的站台。",
            thumb: summary.thumb,
            author: summary.author,
            categories: summary.categories,
            chineseTeam: "白雪汉化组",
            tags: summary.tags,
            pagesCount: summary.pagesCount,
            epsCount: summary.epsCount,
            finished: summary.finished,
            updatedAt: "2026-11-20T12:00:00.000Z",
            createdAt: "2026-10-01T12:00:00.000Z",
            allowDownload: true,
            allowComment: true,
            totalLikes: summary.likesCount,
            totalViews: summary.totalViews,
            totalComments: 42,
            viewsCount: summary.totalViews,
            likesCount: summary.likesCount,
            commentsCount: 42,
            isFavourite: true,
            isLiked: false
        )
    }

    static func chapters(comicID: String) -> [PicaChapter] {
        [
            PicaChapter(uid: "\(comicID)-ep-1", title: "第 1 话 初雪之夜", order: 1, updatedAt: "2026-11-01", id: "\(comicID)-ep-1"),
            PicaChapter(uid: "\(comicID)-ep-2", title: "第 2 话 站台灯火", order: 2, updatedAt: "2026-11-08", id: "\(comicID)-ep-2"),
            PicaChapter(uid: "\(comicID)-ep-3", title: "第 3 话 玻璃花房", order: 3, updatedAt: "2026-11-15", id: "\(comicID)-ep-3"),
            PicaChapter(uid: "\(comicID)-ep-4", title: "第 4 话 黎明列车", order: 4, updatedAt: "2026-11-22", id: "\(comicID)-ep-4")
        ]
    }

    static func chapterImages(comicID: String, order: Int) -> ([ChapterImage], String) {
        let matchingChapter = chapters(comicID: comicID).first(where: { $0.order == order })
        let title = matchingChapter?.title ?? "第 \(max(order, 1)) 话 初雪之夜"
        let images = readerFileNames.enumerated().map { index, fileName in
            ChapterImage(
                uid: "\(comicID)-ep-\(order)-img-\(index + 1)",
                id: "\(comicID)-ep-\(order)-img-\(index + 1)",
                offlineURL: chapterImageURL(fileName)
            )
        }
        return (images, title)
    }

    static func recommendations(excluding id: String) -> [ComicSummary] {
        recommendedComics.filter { $0.id != id }
    }

    static func comments(comicID: String) -> PicaCommentsPage {
        let items = [
            PicaComment(
                id: "\(comicID)-comment-1",
                content: "分镜节奏和雪夜氛围太舒服了！",
                user: CommentUser(name: "星野", title: "读者", avatar: thumb(avatarFileName)),
                createdAt: "2026-11-25T10:30:00.000Z",
                likesCount: 38,
                repliesCount: 2,
                isTop: true,
                isHidden: false
            )
        ]
        return PicaCommentsPage(docs: items, page: 1, pages: 1, total: items.count)
    }

    private static let imageDataCache = OSAllocatedUnfairLock(initialState: [String: Data]())
    private static let cgImageCache = OSAllocatedUnfairLock(initialState: [String: CGImage]())

    static func imageData(for urlString: String) -> Data? {
        guard let assetName = assetName(for: urlString) else {
            return nil
        }
        if let cached = imageDataCache.withLock({ $0[assetName] }) {
            return cached
        }
        let generated = loadBundledAssetPNGData(named: assetName) ?? makeFallbackPNGData(for: assetName)
        if let generated {
            imageDataCache.withLock { $0[assetName] = generated }
        }
        return generated
    }

    static func cgImage(for urlString: String) -> CGImage? {
        guard let assetName = assetName(for: urlString) else {
            return nil
        }
        if let cached = cgImageCache.withLock({ $0[assetName] }) {
            return cached
        }
        let image = loadBundledAssetCGImage(named: assetName) ?? makeFallbackCGImage(for: assetName)
        if let image {
            cgImageCache.withLock { $0[assetName] = image }
        }
        return image
    }

    private static func assetName(for urlString: String) -> String? {
        guard let url = URL(string: urlString),
              url.host == "mock.shirayuki.local" else {
            return nil
        }
        switch url.lastPathComponent {
        case "mock-cover-01.png": return "MockCover01"
        case "mock-cover-02.png": return "MockCover02"
        case "mock-cover-03.png": return "MockCover03"
        case "mock-cover-04.png": return "MockCover04"
        case "mock-cover-05.png": return "MockCover05"
        case "mock-cover-06.png": return "MockCover06"
        case "mock-reader-01.png": return "MockReaderPage01"
        case "mock-reader-02.png": return "MockReaderPage02"
        case "mock-reader-03.png": return "MockReaderPage03"
        case "mock-avatar.png": return "MockAvatar"
        default: return nil
        }
    }

    private static func loadBundledAssetCGImage(named assetName: String) -> CGImage? {
        #if canImport(UIKit)
        return UIImage(named: assetName)?.cgImage
        #elseif canImport(AppKit)
        return NSImage(named: assetName)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        return nil
        #endif
    }

    private static func loadBundledAssetPNGData(named assetName: String) -> Data? {
        #if canImport(UIKit)
        return UIImage(named: assetName)?.pngData()
        #elseif canImport(AppKit)
        guard let image = NSImage(named: assetName),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return rep.representation(using: .png, properties: [:])
        #else
        return nil
        #endif
    }

    private static func makeFallbackCGImage(for assetName: String) -> CGImage? {
        let isReader = assetName.hasPrefix("MockReaderPage")
        let width = isReader ? 900 : (assetName == "MockAvatar" ? 400 : 600)
        let height = isReader ? 1_350 : (assetName == "MockAvatar" ? 400 : 800)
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
            return nil
        }
        context.setFillColor(
            red: isReader ? 0.96 : 0.14,
            green: isReader ? 0.96 : 0.36,
            blue: isReader ? 0.95 : 0.32,
            alpha: 1
        )
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func makeFallbackPNGData(for assetName: String) -> Data? {
        guard let cgImage = makeFallbackCGImage(for: assetName) else { return nil }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }
}
#endif
