import XCTest
@testable import Shirayuki

@MainActor
final class ComicsBrowserSortingTests: XCTestCase {
    func testComicsPayloadQuerySerializesEverySortType() {
        for sort in ComicSortType.allCases {
            let payload = ComicsPayload(
                page: 2,
                c: "恋爱",
                s: sort,
                t: nil,
                a: nil,
                ct: nil,
                ca: nil
            )
            XCTAssertEqual(
                payload.query,
                ["c": "恋爱", "page": "2", "s": sort.rawValue]
            )
        }
    }

    func testCategorySortSelectionPassesSortParameterResetsPaginationAndPersistsAcrossNextPage() async {
        actor RequestRecorder {
            private(set) var payloads: [ComicsPayload] = []

            func record(_ payload: ComicsPayload) -> ComicsList {
                payloads.append(payload)
                let sortCode = payload.s?.rawValue ?? "none"
                let page = payload.page ?? 1
                return ComicsList(
                    docs: [ComicSummary(id: "\(sortCode)-p\(page)", title: "Comic \(sortCode) \(page)")],
                    limit: 20,
                    page: page,
                    pages: 3,
                    total: 60
                )
            }

            func allPayloads() -> [ComicsPayload] {
                payloads
            }
        }

        let recorder = RequestRecorder()
        let viewModel = ComicsBrowserViewModel(
            source: .category("恋爱"),
            comicsFetcher: { payload in
                await recorder.record(payload)
            }
        )

        await viewModel.load(reset: true)
        XCTAssertEqual(viewModel.sortType, .dd)
        XCTAssertEqual(viewModel.currentPage, 1)
        XCTAssertEqual(viewModel.comics.map(\.id), ["dd-p1"])

        await viewModel.loadNextPage()
        XCTAssertEqual(viewModel.currentPage, 2)
        XCTAssertEqual(viewModel.comics.map(\.id), ["dd-p1", "dd-p2"])

        await viewModel.selectSort(.vd)
        XCTAssertEqual(viewModel.sortType, .vd)
        XCTAssertEqual(viewModel.currentPage, 1)
        XCTAssertEqual(viewModel.comics.map(\.id), ["vd-p1"])

        await viewModel.loadNextPage()
        XCTAssertEqual(viewModel.currentPage, 2)
        XCTAssertEqual(viewModel.comics.map(\.id), ["vd-p1", "vd-p2"])

        await viewModel.selectSort(.da)
        XCTAssertEqual(viewModel.sortType, .da)
        XCTAssertEqual(viewModel.currentPage, 1)
        XCTAssertEqual(viewModel.comics.map(\.id), ["da-p1"])

        await viewModel.selectSort(.ld)
        XCTAssertEqual(viewModel.sortType, .ld)
        XCTAssertEqual(viewModel.currentPage, 1)
        XCTAssertEqual(viewModel.comics.map(\.id), ["ld-p1"])

        let payloads = await recorder.allPayloads()
        XCTAssertEqual(payloads.count, 6)
        XCTAssertEqual(payloads.map(\.page), [1, 2, 1, 2, 1, 1])
        XCTAssertEqual(payloads.map(\.c), Array(repeating: "恋爱", count: 6))
        XCTAssertEqual(payloads.map(\.s), [.dd, .dd, .vd, .vd, .da, .ld])
        XCTAssertEqual(payloads.map { $0.query["s"] }, ["dd", "dd", "vd", "vd", "da", "ld"])
    }

    func testSelectingCurrentSortDoesNotRefetch() async {
        actor CallCounter {
            private(set) var count = 0
            func increment() -> Int {
                count += 1
                return count
            }
        }

        let counter = CallCounter()
        let viewModel = ComicsBrowserViewModel(
            source: .category("恋爱"),
            comicsFetcher: { payload in
                _ = await counter.increment()
                return ComicsList(
                    docs: [ComicSummary(id: "c1", title: "Comic 1")],
                    limit: 20,
                    page: payload.page ?? 1,
                    pages: 1,
                    total: 1
                )
            }
        )

        await viewModel.load(reset: true)
        await viewModel.selectSort(.dd)

        let totalCalls = await counter.count
        XCTAssertEqual(totalCalls, 1)
    }

    func testSwitchingSortDiscardsStaleInFlightResponse() async {
        await withSuspendedCallGate { (gate: SuspendedCallGate<ComicsPayload, ComicsList>) in
            let viewModel = ComicsBrowserViewModel(
                source: .category("恋爱"),
                comicsFetcher: { payload in
                    try await gate.suspend(input: payload)
                }
            )

            let staleTask = Task { await viewModel.load(reset: true) }
            guard let staleCall = await gate.nextCall(description: "initial dd load") else {
                staleTask.cancel()
                return
            }
            XCTAssertEqual(staleCall.input.s, .dd)
            XCTAssertEqual(staleCall.input.page, 1)

            let switchTask = Task { await viewModel.selectSort(.vd) }
            guard let freshCall = await gate.nextCall(description: "switched vd load") else {
                staleCall.continuation.resume(throwing: CancellationError())
                staleTask.cancel()
                switchTask.cancel()
                return
            }
            XCTAssertEqual(freshCall.input.s, .vd)
            XCTAssertEqual(freshCall.input.page, 1)

            freshCall.continuation.resume(returning: ComicsList(
                docs: [ComicSummary(id: "vd-1", title: "Most Viewed")],
                limit: 20,
                page: 1,
                pages: 3,
                total: 60
            ))
            await switchTask.value

            XCTAssertEqual(viewModel.sortType, .vd)
            XCTAssertEqual(viewModel.comics.map(\.id), ["vd-1"])
            XCTAssertEqual(viewModel.currentPage, 1)
            XCTAssertFalse(viewModel.isLoading)

            staleCall.continuation.resume(returning: ComicsList(
                docs: [ComicSummary(id: "stale-dd-1", title: "Stale Newest")],
                limit: 20,
                page: 1,
                pages: 3,
                total: 60
            ))
            await staleTask.value

            XCTAssertEqual(viewModel.sortType, .vd)
            XCTAssertEqual(viewModel.comics.map(\.id), ["vd-1"])
            XCTAssertEqual(viewModel.currentPage, 1)
            XCTAssertFalse(viewModel.isLoading)
        }
    }
}
