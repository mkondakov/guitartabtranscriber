import Foundation
import os
import Testing
@testable import YouTubeSource

@Suite struct YouTubeURLTests {
    @Test(arguments: [
        "https://www.youtube.com/watch?v=b79S8LCwjqU&list=RDb79S8LCwjqU&start_radio=1",
        "https://www.youtube.com/watch?list=RDb79S8LCwjqU&v=b79S8LCwjqU&t=42s",
        "https://m.youtube.com/watch?v=b79S8LCwjqU",
        "https://music.youtube.com/watch?v=b79S8LCwjqU&si=x",
        "https://youtu.be/b79S8LCwjqU?t=10",
        "https://www.youtube.com/shorts/b79S8LCwjqU",
        "https://www.youtube.com/embed/b79S8LCwjqU?start=3",
        "https://www.youtube.com/live/b79S8LCwjqU",
        "youtube.com/watch?v=b79S8LCwjqU",
        "  https://youtu.be/b79S8LCwjqU\n",
    ])
    func normalizesToPlainWatchURL(text: String) {
        #expect(YouTubeAudioLoader.canonicalURL(from: text)?.absoluteString == "https://www.youtube.com/watch?v=b79S8LCwjqU")
    }

    @Test(arguments: [
        "https://vimeo.com/123", "https://notyoutube.com/watch?v=b79S8LCwjqU", "https://www.youtube.com/playlist?list=PL123",
        "https://youtu.be/short", "https://youtu.be/..%2F..%2Fetc%2Fx", "not a link", "",
    ])
    func rejectsEverythingElse(text: String) {
        #expect(YouTubeAudioLoader.canonicalURL(from: text) == nil)
    }
}

/// In-memory server that honours Range requests.
private final class FakeServer: Sendable {
    let body = Data((0..<2500).map { UInt8($0 % 251) })
    let ranges = OSAllocatedUnfairLock(initialState: [String]())
    let failures: OSAllocatedUnfairLock<[Int]>
    let ignoresRange: Bool

    init(failures: [Int] = [], ignoresRange: Bool = false) {
        self.failures = OSAllocatedUnfairLock(initialState: failures)
        self.ignoresRange = ignoresRange
    }

    func respond(_ request: URLRequest) -> (Data, URLResponse) {
        func reply(_ status: Int, _ data: Data, _ headers: [String: String] = [:]) -> (Data, URLResponse) {
            (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
        let range = request.value(forHTTPHeaderField: "Range") ?? ""
        ranges.withLock { $0.append(range) }
        if let status = failures.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return reply(status, Data()) }
        if ignoresRange { return reply(200, body) }
        let bounds = range.dropFirst("bytes=".count).split(separator: "-").map { Int($0)! }
        let end = min(bounds[1], body.count - 1)
        return reply(206, body[bounds[0]...end], ["Content-Range": "bytes \(bounds[0])-\(end)/\(body.count)"])
    }
}

@Suite struct RangedDownloaderTests {
    private func run(_ server: FakeServer) async throws -> (data: Data?, progress: [Double], error: (any Error)?) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ranged-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let log = OSAllocatedUnfairLock(initialState: [Double]())
        let downloader = RangedDownloader(chunkSize: 1000, retryDelay: .zero, fetch: { server.respond($0) })
        var failure: (any Error)?
        do {
            try await downloader.download(URL(string: "https://example.test/a")!, to: url) { p in log.withLock { $0.append(p) } }
        } catch { failure = error }
        return (try? Data(contentsOf: url), log.withLock { $0 }, failure)
    }

    @Test func assemblesChunksAndReportsProgress() async throws {
        let server = FakeServer()
        let result = try await run(server)
        #expect(result.data == server.body)
        #expect(result.progress == [0.4, 0.8, 1])
        #expect(server.ranges.withLock { $0 } == ["bytes=0-999", "bytes=1000-1999", "bytes=2000-2499"])
    }

    @Test func retriesServerErrors() async throws {
        let server = FakeServer(failures: [503, 500])
        #expect(try await run(server).data == server.body)
    }

    @Test func refusedDownloadFailsAtOnceAndLeavesNoFile() async throws {
        let server = FakeServer(failures: [403])
        let result = try await run(server)
        #expect(result.error as? RangedDownloader.HTTPError == .init(status: 403))
        #expect(result.data == nil)
        #expect(server.ranges.withLock { $0.count } == 1)
    }

    @Test func acceptsServersThatIgnoreRange() async throws {
        let server = FakeServer(ignoresRange: true)
        #expect(try await run(server).data == server.body)
    }
}
