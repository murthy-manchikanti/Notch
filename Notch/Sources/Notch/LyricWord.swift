import Foundation

struct LyricWord {
    let text: String
    let start: TimeInterval
    let end: TimeInterval?

    static func timed(_ words: [Self], lineEnd: TimeInterval?) -> [Self] {
        guard words.indices.dropFirst().allSatisfy({ words[$0 - 1].start <= words[$0].start }) else { return [] }
        return words.enumerated().compactMap { index, word in
            guard !word.text.isEmpty else { return nil }
            let end = word.end ?? (index + 1 < words.count ? words[index + 1].start : lineEnd)
            return Self(text: word.text, start: word.start, end: end)
        }
    }

    static func timestamp(_ value: Substring) -> TimeInterval? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let minutes = Int(parts[0]), minutes >= 0,
              let seconds = Double(parts[1]), (0..<60).contains(seconds) else { return nil }
        return Double(minutes) * 60 + seconds
    }
}

extension LyricLine {
    /// Reads the indented block form of Lyricsfile emitted in LRCLIB examples.
    /// Other YAML layouts fall back to the response's LRC or plain lyrics.
    static func parseLyricsfile(_ document: String) -> [Self] {
        var lines: [Self] = []
        var line = LyricsfileEntry()
        var word = LyricsfileEntry()
        var words: [LyricWord] = []
        var lineIndent: Int?
        var wordsIndent: Int?

        func finishWord() {
            if let start = word.start, let text = word.text {
                words.append(LyricWord(text: text, start: start, end: word.end))
            }
            word = LyricsfileEntry()
        }
        func finishLine() {
            finishWord()
            if let start = line.start ?? words.first?.start {
                var timed = LyricWord.timed(words, lineEnd: line.end)
                let joined = timed.map(\.text).joined()
                if let text = line.text, joined != text {
                    if timed.map(\.text).joined(separator: " ") == text {
                        timed = timed.enumerated().map { index, word in
                            LyricWord(text: word.text + (index < timed.count - 1 ? " " : ""), start: word.start, end: word.end)
                        }
                    } else if joined.trimmingCharacters(in: .whitespaces) != text {
                        timed = []
                    }
                }
                lines.append(Self(time: start, text: line.text ?? joined, words: timed, end: line.end))
            }
            line = LyricsfileEntry()
            words = []
            wordsIndent = nil
        }

        var inLines = false
        for row in document.split(whereSeparator: \.isNewline) {
            let indent = row.prefix(while: { $0 == " " }).count
            let content = row.dropFirst(indent)
            if content.hasPrefix("#") || content.isEmpty { continue }
            if !inLines {
                inLines = content == "lines:"
                continue
            }
            let listItem = content.hasPrefix("- ")
            if lineIndent == nil, listItem { lineIndent = indent }
            guard let lineIndent else { continue }
            if indent < lineIndent || (indent == lineIndent && !listItem) { break }

            let field = listItem ? content.dropFirst(2) : content
            if listItem && indent == lineIndent {
                finishLine()
                line.read(field)
            } else if field == "words:" && wordsIndent == nil {
                wordsIndent = indent
            } else if let wordIndent = wordsIndent, indent > wordIndent || (indent == wordIndent && listItem) {
                if listItem { finishWord() }
                word.read(field)
            } else {
                finishWord()
                wordsIndent = nil
                line.read(field)
            }
        }
        finishLine()
        return lines.sorted { $0.time < $1.time }
    }
}

private struct LyricsfileEntry {
    var text: String?
    var start: TimeInterval?
    var end: TimeInterval?

    mutating func read(_ field: Substring) {
        guard let separator = field.firstIndex(of: ":") else { return }
        let key = field[..<separator]
        let value = field[field.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        switch key {
        case "text":
            if value.hasPrefix("\"") {
                text = try? JSONDecoder().decode(String.self, from: Data(value.utf8))
            } else if value.hasPrefix("'"), value.hasSuffix("'"), value.count >= 2 {
                text = value.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
            } else if !value.hasPrefix("|"), !value.hasPrefix(">") {
                text = value
            }
        case "start_ms", "end_ms":
            guard let milliseconds = Double(value), milliseconds.isFinite, milliseconds >= 0 else { return }
            if key == "start_ms" { start = milliseconds / 1_000 } else { end = milliseconds / 1_000 }
        default:
            break
        }
    }
}
