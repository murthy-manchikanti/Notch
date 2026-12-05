import Foundation
import SwiftUI

struct LyricLine {
    let time: Double
    let text: String

    static func parse(_ lrc: String) -> [Self] {
        var lines: [Self] = []
        var offset = 0.0

        let linePrefix = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}"))
        for rawRow in lrc.split(whereSeparator: { $0.isNewline }) {
            let row = rawRow.trimmingCharacters(in: linePrefix)
            if row.hasPrefix("[offset:"), row.hasSuffix("]"),
               let milliseconds = Double(row.dropFirst(8).dropLast()), milliseconds.isFinite {
                offset = milliseconds / 1_000
                continue
            }

            var remaining = row[...]
            var timestamps: [Double] = []
            while remaining.first == "[", let end = remaining.firstIndex(of: "]") {
                let parts = remaining[remaining.index(after: remaining.startIndex)..<end].split(separator: ":")
                guard parts.count == 2, let minutes = Int(parts[0]), minutes >= 0,
                      let seconds = Double(parts[1]), (0..<60).contains(seconds) else { break }
                timestamps.append(Double(minutes) * 60 + seconds)
                remaining = remaining[remaining.index(after: end)...]
            }
            let text = remaining.trimmingCharacters(in: .whitespaces)
            for timestamp in timestamps {
                lines.append(Self(time: timestamp, text: text))
            }
        }
        return lines.enumerated().sorted {
            $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time
        }.map { Self(time: $0.element.time + offset, text: $0.element.text) }
    }
}

private struct LyricsRecord: Decodable {
    private static let maximumResponseBytes = 2 * 1024 * 1024
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration)
    }()

    let trackName: String?
    let artistName: String?
    let duration: Double?
    let instrumental: Bool?
    let syncedLyrics: String?
    let plainLyrics: String?

    static func fetch(for track: NowPlayingTrack) async throws -> Self? {
        let trackQuery = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist)
        ]
        var lookupQuery = trackQuery
        if track.duration > 0 {
            lookupQuery.append(URLQueryItem(name: "duration", value: String(format: "%.0f", track.duration)))
        }
        let exact: Self? = try await request(Self.self, path: "/api/get", query: lookupQuery)
        if exact?.instrumental == true || exact?.hasSyncedLyrics == true { return exact }

        // The first match can be plain text even when another record is synced.
        let matches: [Self]?
        do {
            matches = try await request([Self].self, path: "/api/search", query: trackQuery)
        } catch {
            try Task.checkCancellation()
            if let exact { return exact }
            throw error
        }
        let candidates = (matches ?? []).filter { candidate in
            candidate.trackName?.localizedCaseInsensitiveCompare(track.title) == .orderedSame &&
            candidate.artistName?.localizedCaseInsensitiveCompare(track.artist) == .orderedSame &&
            candidate.instrumental != true &&
            (track.duration <= 0 || candidate.duration.map { abs($0 - track.duration) <= 2 } == true)
        }
        let timed = candidates.filter(\.hasSyncedLyrics)
        if track.duration <= 0 { return timed.first ?? exact ?? candidates.first }
        return timed.min {
            abs(($0.duration ?? 0) - track.duration) < abs(($1.duration ?? 0) - track.duration)
        } ?? exact ?? candidates.first
    }

    private var hasSyncedLyrics: Bool {
        !LyricLine.parse(syncedLyrics ?? "").isEmpty
    }

    private static func request<T: Decodable>(_ type: T.Type, path: String, query: [URLQueryItem]) async throws -> T? {
        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "lrclib.net"
        endpoint.path = path
        endpoint.queryItems = query
        if let encoded = endpoint.percentEncodedQuery {
            endpoint.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = endpoint.url else { throw URLError(.badURL) }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.1"
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("Notch/\(version) (https://github.com/murthy-manchikanti/Notch)", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 404: return nil
        default: throw URLError(.badServerResponse)
        }
        guard response.expectedContentLength <= maximumResponseBytes else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumResponseBytes else {
                throw URLError(.dataLengthExceedsMaximum)
            }
            data.append(byte)
        }
        return try JSONDecoder().decode(type, from: data)
    }
}

struct PlaybackLyrics: View {
    static let height: CGFloat = 144

    let track: NowPlayingTrack
    @ObservedObject var timeline: PlaybackTimeline
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lines: [LyricLine] = []
    @State private var plainLyrics: String?
    @State private var message = "Loading lyrics…"

    private var currentLine: Int? {
        guard timeline.canSeek else { return nil }
        return lines.lastIndex { $0.time <= timeline.position }
    }

    var body: some View {
        Group {
            if !lines.isEmpty {
                syncedLyrics
            } else if let plainLyrics {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Only plain lyrics found").font(.caption).foregroundStyle(.secondary)
                        Text(plainLyrics).font(.callout)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: Self.height)
        .task {
            do {
                let record = try await LyricsRecord.fetch(for: track)
                try Task.checkCancellation()
                lines = LyricLine.parse(record?.syncedLyrics ?? "")
                plainLyrics = lines.isEmpty ? record?.plainLyrics : nil
                message = "Lyrics unavailable for this track."
            } catch {
                if !Task.isCancelled { message = "Couldn’t load lyrics. Close and reopen Lyrics to retry." }
            }
        }
    }

    private var syncedLyrics: some View {
        let active = currentLine
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(lines.indices, id: \.self) { index in
                        let line = lines[index]
                        Text(line.text.isEmpty ? "•••" : line.text)
                            .font(.system(size: 16, weight: index == active ? .bold : .semibold))
                            .foregroundStyle(line.text.isEmpty ? Color.white : (index == active ? accent : .secondary))
                            .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                            .accessibilityLabel(line.text.isEmpty ? "Instrumental break" : line.text)
                    }
                }
                .padding(.vertical, 24)
            }
            .onChange(of: active, initial: true) { _, index in
                if let index {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        reader.scrollTo(index, anchor: .center)
                    }
                } else {
                    reader.scrollTo(0, anchor: .top)
                }
            }
        }
    }
}
