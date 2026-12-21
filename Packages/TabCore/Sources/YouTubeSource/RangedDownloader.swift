import Foundation
import TabCore

/// Downloads a file in consecutive HTTP byte ranges.
///
/// YouTube's media servers throttle a plain GET to roughly playback speed (~30 KB/s measured),
/// but serve `Range` requests at full speed. Chunks also give real progress and cheap retries.
struct RangedDownloader: Sendable {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    struct HTTPError: Error, Equatable { var status: Int }

    var chunkSize = 1 << 20
    var attemptsPerChunk = 3
    var retryDelay: Duration = .milliseconds(500)
    var fetch: Fetch = { try await URLSession.shared.data(for: $0) }

    /// Writes the complete file to `destination`; nothing is left there on failure or cancellation.
    func download(_ url: URL, to destination: URL, progress: ProgressHandler) async throws {
        let fm = FileManager.default
        let partial = fm.temporaryDirectory.appendingPathComponent("tabcore-\(UUID().uuidString).part")
        guard fm.createFile(atPath: partial.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? fm.removeItem(at: partial) }
        let file = try FileHandle(forWritingTo: partial)
        defer { try? file.close() }

        var received = 0
        var total: Int?
        while total.map({ received < $0 }) ?? true {
            try Task.checkCancellation()
            let end = min(received + chunkSize, total ?? .max) - 1
            let (data, response) = try await fetchChunk(url, from: received, to: end)
            if response.statusCode == 200 {
                // The server ignored the range and sent everything.
                try file.truncate(atOffset: 0)
                try file.write(contentsOf: data)
                received = data.count
                total = data.count
            } else {
                guard !data.isEmpty, let range = Self.contentRange(response), range.start == received else {
                    throw URLError(.badServerResponse)
                }
                try file.write(contentsOf: data)
                received += data.count
                total = range.total
            }
            if let total, total > 0 { progress(min(1, Double(received) / Double(total))) }
        }
        guard received > 0, received == total else { throw URLError(.zeroByteResource) }
        try file.close()
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: partial, to: destination)
    }

    private func fetchChunk(_ url: URL, from start: Int, to end: Int) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        var attempt = 1
        while true {
            do {
                let (data, response) = try await fetch(request)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                guard http.statusCode == 200 || http.statusCode == 206 else { throw HTTPError(status: http.statusCode) }
                return (data, http)
            } catch {
                try Task.checkCancellation()
                // 4xx (e.g. an expired link) won't get better by asking again.
                if let http = error as? HTTPError, http.status < 500 { throw error }
                guard attempt < attemptsPerChunk else { throw error }
                attempt += 1
                try await Task.sleep(for: retryDelay)
            }
        }
    }

    /// Parses `Content-Range: bytes 0-1023/4096`.
    static func contentRange(_ response: HTTPURLResponse) -> (start: Int, total: Int)? {
        guard let header = response.value(forHTTPHeaderField: "Content-Range"), header.hasPrefix("bytes ") else { return nil }
        let parts = header.dropFirst(6).split(separator: "/")
        guard parts.count == 2, let total = Int(parts[1]),
              let start = parts[0].split(separator: "-").first.flatMap({ Int($0) }) else { return nil }
        return (start, total)
    }
}
