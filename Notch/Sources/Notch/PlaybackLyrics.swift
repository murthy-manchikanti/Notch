import Foundation
import SwiftUI

struct LyricLine {
    let time: Double
    let text: String
    var words: [LyricWord] = []
    var end: TimeInterval?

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
                guard let time = LyricWord.timestamp(remaining[remaining.index(after: remaining.startIndex)..<end]) else { break }
                timestamps.append(time)
                remaining = remaining[remaining.index(after: end)...]
            }
            let text = remaining.trimmingCharacters(in: .whitespaces)
            for timestamp in timestamps {
                let words = enhancedWords(in: text, shiftedBy: timestamp - (timestamps.first ?? timestamp))
                lines.append(Self(time: timestamp, text: words.isEmpty ? text : words.map(\.text).joined(), words: words))
            }
        }
        return lines.enumerated().sorted {
            $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time
        }.map {
            let line = $0.element
            let shifted = line.words.map {
                LyricWord(text: $0.text, start: $0.start + offset, end: $0.end.map { $0 + offset })
            }
            return Self(time: line.time + offset, text: line.text, words: shifted)
        }
    }

    static func estimate(_ lyrics: String, duration: TimeInterval) -> [Self] {
        guard duration.isFinite, duration > 0 else { return [] }
        let rows = lyrics.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let weights = rows.map { max(1, $0.count { !$0.isWhitespace }) }
        let total = weights.reduce(0, +)
        guard total > 0 else { return [] }

        var elapsedWeight = 0
        return zip(rows, weights).map { text, weight in
            let start = duration * (Double(elapsedWeight) / Double(total))
            elapsedWeight += weight
            let end = duration * (Double(elapsedWeight) / Double(total))
            return Self(time: start, text: text, end: end)
        }
    }

    private static func enhancedWords(in text: String, shiftedBy shift: TimeInterval) -> [LyricWord] {
        var remaining = text[...]
        var words: [LyricWord] = []
        while remaining.first == "<", let closing = remaining.firstIndex(of: ">") {
            guard let start = LyricWord.timestamp(remaining[remaining.index(after: remaining.startIndex)..<closing]) else { return [] }
            remaining = remaining[remaining.index(after: closing)...]
            let next = remaining.firstIndex(of: "<") ?? remaining.endIndex
            words.append(LyricWord(text: String(remaining[..<next]), start: start + shift, end: nil))
            remaining = remaining[next...]
        }
        guard remaining.isEmpty else { return [] }
        return LyricWord.timed(words, lineEnd: nil)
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
    let albumName: String?
    let duration: Double?
    let instrumental: Bool?
    let syncedLyrics: String?
    let lyricsfile: String?
    let hasWordSync: Bool?
    let plainLyrics: String?

    static func fetch(for track: NowPlayingTrack) async throws -> (lines: [LyricLine], plainLyrics: String?) {
        let trackQuery = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist)
        ]
        var lookupQuery = trackQuery
        let hasDuration = track.duration.isFinite && track.duration > 0
        if hasDuration {
            lookupQuery.append(URLQueryItem(name: "duration", value: String(format: "%.0f", track.duration)))
        }

        var fallback: Self?
        var lookupError: Error?
        do {
            let exact = try await request(Self.self, path: "/api/get", query: lookupQuery)
            if let lines = exact?.timedLines, !lines.isEmpty { return (lines, nil) }
            if exact?.instrumental == true || exact?.hasPlainLyrics == true { fallback = exact }
        } catch {
            try Task.checkCancellation()
            lookupError = error
        }

        let title = matchKey(track.title)
        let artist = matchKey(track.artist)
        let album = track.album.map(matchKey)
        // Retry without the artist filter when the service indexes a different spelling.
        for query in [trackQuery, Array(trackQuery.prefix(1))] {
            try Task.checkCancellation()
            do {
                let matches = try await request([Self].self, path: "/api/search", query: query) ?? []
                lookupError = nil
                let candidates = matches.filter { candidate in
                    guard candidate.instrumental != true, candidate.trackName.map(matchKey) == title else {
                        return false
                    }
                    let durationDifference = candidate.duration.map { abs($0 - track.duration) } ?? .infinity
                    if candidate.artistName.map(matchKey) == artist {
                        return !hasDuration || durationDifference <= 5
                    }
                    // Alternate artist credits require both a matching album and a close runtime.
                    return hasDuration && durationDifference <= 2 &&
                        album.map { !$0.isEmpty && candidate.albumName.map(matchKey) == $0 } == true
                }
                let ranked = hasDuration ? candidates.sorted {
                    abs(($0.duration ?? 0) - track.duration) < abs(($1.duration ?? 0) - track.duration)
                } : candidates
                for candidate in ranked {
                    let lines = candidate.timedLines
                    if !lines.isEmpty { return (lines, nil) }
                }
                fallback = fallback ?? ranked.first(where: \.hasPlainLyrics)
            } catch {
                try Task.checkCancellation()
                lookupError = error
            }
        }
        if let fallback { return ([], fallback.plainLyrics) }
        if let lookupError { throw lookupError }
        return ([], nil)
    }

    private static func matchKey(_ value: String) -> String {
        let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: separators).joined()
    }

    private var hasPlainLyrics: Bool {
        plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    private var timedLines: [LyricLine] {
        let lrc = LyricLine.parse(syncedLyrics ?? "")
        let hasLRC = lrc.contains { !$0.text.isEmpty }
        if let lyricsfile, hasWordSync == true || !hasLRC {
            let lines = LyricLine.parseLyricsfile(lyricsfile)
            if lines.contains(where: { !$0.words.isEmpty }) || !hasLRC {
                return lines.contains { !$0.text.isEmpty } ? lines : []
            }
        }
        return hasLRC ? lrc : []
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

enum LyricsPlaybackMode: String, CaseIterable, Identifiable {
    case line, word, letterWithDots

    var id: String { rawValue }
    var title: String {
        switch self {
        case .line: return "By line"
        case .word: return "By word"
        case .letterWithDots: return "By letter with dots"
        }
    }
}

struct PlaybackLyrics: View {
    static let height: CGFloat = 144

    let track: NowPlayingTrack
    @ObservedObject var timeline: PlaybackTimeline
    let accent: Color
    let mode: LyricsPlaybackMode
    var viewportHeight = PlaybackLyrics.height
    var lyricFontSize: CGFloat = 16
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var lines: [LyricLine] = []
    @State private var plainLyrics: String?
    @State private var estimatedTiming = false
    @State private var message = "Loading lyrics…"

    private var currentLine: Int? {
        guard timeline.canSeek else { return nil }
        let position = timeline.position
        var lower = 0
        var upper = lines.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if lines[middle].time <= position {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower == 0 ? nil : lower - 1
    }

    var body: some View {
        Group {
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if estimatedTiming {
                        Text("Estimated timing").font(.caption).foregroundStyle(.secondary)
                    }
                    syncedLyrics
                }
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
        .frame(height: viewportHeight)
        .onChange(of: track.duration) { _, _ in
            if let plainLyrics { showPlainLyrics(plainLyrics) }
        }
        .task {
            do {
                let lyrics = try await LyricsRecord.fetch(for: track)
                try Task.checkCancellation()
                var timed = lyrics.lines
                if let first = timed.first, first.time > 0 {
                    timed.insert(LyricLine(time: 0, text: "", end: first.time), at: 0)
                }
                if timed.isEmpty, let plain = lyrics.plainLyrics {
                    showPlainLyrics(plain)
                } else {
                    lines = timed
                }
                message = "Lyrics unavailable for this track."
            } catch {
                if !Task.isCancelled { message = "Couldn’t load lyrics. Close and reopen Lyrics to retry." }
            }
        }
    }

    private func showPlainLyrics(_ lyrics: String) {
        lines = LyricLine.estimate(lyrics, duration: track.duration)
        estimatedTiming = !lines.isEmpty
        plainLyrics = estimatedTiming ? nil : lyrics
    }

    @ViewBuilder
    private func lyricText(_ line: LyricLine, active: Bool, end: TimeInterval) -> some View {
        if line.text.isEmpty && mode != .letterWithDots {
            Color.clear
        } else if line.text.isEmpty {
            if active, end > line.time, !reduceMotion {
                TimelineView(.animation(paused: !track.playing)) { context in
                    let position = track.playing ? timeline.position(at: context.date) : timeline.position
                    let elapsed = max(0, position - line.time)
                    instrumentalDots(progress: elapsed / (end - line.time), elapsed: elapsed)
                }
            } else {
                let progress = active && end > line.time
                    ? ((timeline.position - line.time) / (end - line.time) * 3).rounded(.down) / 3
                    : 0
                instrumentalDots(progress: progress)
            }
        } else if !active || estimatedTiming || mode == .line {
            Text(line.text)
        } else if #available(macOS 15.0, *), mode == .letterWithDots, !reduceMotion, end > line.time || !line.words.isEmpty {
            let text = line.words.isEmpty ? Text(line.text) : line.words.reduce(Text("")) { text, word in
                Text("\(text)\(Text(word.text).customAttribute(LyricWordTiming(start: word.start, end: word.end)))")
            }
            let highlightEnd = line.words.reduce(line.words.isEmpty ? end : line.time) { latest, word in
                max(latest, word.end.map { max($0, word.start + 0.001) } ?? word.start)
            }
            let animating = track.playing && timeline.position < highlightEnd
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animating)) { context in
                let position = animating ? timeline.position(at: context.date) : timeline.position
                let progress = line.words.isEmpty ? min(1, max(0, (position - line.time) / (end - line.time))) : nil
                text
                    .foregroundStyle(accent)
                    .textRenderer(LyricHighlightRenderer(position: position, lineProgress: progress))
            }
        } else if !line.words.isEmpty {
            let position = timeline.position
            let highlighted = line.words.reduce(into: AttributedString()) { text, word in
                var segment = AttributedString(word.text)
                segment.foregroundColor = word.start <= position ? accent : .white.opacity(0.65)
                text.append(segment)
            }
            Text(highlighted)
        } else {
            Text(line.text)
        }
    }

    private func instrumentalDots(progress: Double, elapsed: TimeInterval? = nil) -> some View {
        Canvas { context, size in
            let edgeWidth = 1 / displayScale

            for index in 0..<3 {
                let fill = min(1, max(0, progress * 3 - Double(index)))
                let pulse = elapsed.map { time in
                    (1 - cos(2 * .pi * (time / 1.4 - Double(index) / 6))) * 0.5
                } ?? 0
                let diameter = 7 + pulse
                let center = CGPoint(x: 5 + 13 * Double(index), y: size.height / 2 - pulse)
                let bounds = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                                    width: diameter, height: diameter)
                let dot = Path(ellipseIn: bounds)

                if fill >= 1 {
                    context.fill(dot, with: .color(accent))
                } else if fill <= 0 {
                    context.fill(dot, with: .color(.white))
                } else {
                    // Blend across one physical pixel so fractional progress stays visible.
                    let edge = bounds.minX - edgeWidth / 2 + (diameter + edgeWidth) * fill
                    context.fill(dot, with: .linearGradient(
                        Gradient(colors: [accent, .white]),
                        startPoint: CGPoint(x: edge - edgeWidth / 2, y: center.y),
                        endPoint: CGPoint(x: edge + edgeWidth / 2, y: center.y)
                    ))
                }
            }
        }
        .frame(width: 36, height: 10)
        .accessibilityElement(children: .ignore)
    }

    private var syncedLyrics: some View {
        let active = currentLine
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(lines.indices, id: \.self) { index in
                        let line = lines[index]
                        let end = line.end ?? (index + 1 < lines.count ? lines[index + 1].time : track.duration)
                        let isActive = index == active
                        let blurRadius = track.playing && active != nil && !isActive ? lyricFontSize / 12 : 0
                        lyricText(line, active: isActive, end: end)
                            .font(.system(size: lyricFontSize, weight: isActive ? .bold : .semibold))
                            .foregroundStyle(line.text.isEmpty ? Color.white : (isActive ? accent : .secondary))
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { content in
                                content.blur(radius: blurRadius)
                            }
                            .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                            .accessibilityLabel(line.text.isEmpty ? "Instrumental break" : line.text)
                            .accessibilityHidden(line.text.isEmpty && mode != .letterWithDots)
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


@available(macOS 15.0, *)
private struct LyricWordTiming: TextAttribute {
    let start: TimeInterval
    let end: TimeInterval?
}

@available(macOS 15.0, *)
private struct LyricHighlightRenderer: TextRenderer {
    let position: TimeInterval
    let lineProgress: Double?

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var remainingWidth: CGFloat?
        if let lineProgress, lineProgress > 0, lineProgress < 1 {
            let width = layout.reduce(CGFloat.zero) { width, line in
                line.reduce(width) { $0 + $1.typographicBounds.rect.width }
            }
            remainingWidth = width * lineProgress
        }

        for line in layout {
            for run in line {
                if let remaining = remainingWidth {
                    let width = run.typographicBounds.rect.width
                    let progress = width > 0 ? min(1, remaining / width) : 0
                    draw(run, progress: progress, in: context)
                    remainingWidth = max(0, remaining - width)
                } else if let lineProgress {
                    draw(run, progress: lineProgress, in: context)
                } else if let word = run[LyricWordTiming.self] {
                    let progress = position < word.start ? 0 : word.end.map {
                        min(1, (position - word.start) / max(0.001, $0 - word.start))
                    } ?? 1
                    draw(run, progress: progress, in: context)
                } else {
                    context.draw(run)
                }
            }
        }
    }

    private func draw(_ run: Text.Layout.Run, progress: CGFloat, in context: GraphicsContext) {
        if progress >= 1 {
            context.draw(run)
            return
        }
        var unsung = context
        unsung.opacity = 0.45
        unsung.draw(run)

        guard progress > 0 else { return }
        let bounds = run.typographicBounds.rect
        let width = bounds.width * progress
        let x = run.layoutDirection == .rightToLeft ? bounds.maxX - width : bounds.minX
        var sung = context
        sung.clip(to: Path(CGRect(x: x, y: bounds.minY - 2, width: width, height: bounds.height + 4)))
        sung.draw(run)
    }
}
