import Foundation

struct TrackPaste: Equatable, Sendable {
    static let maximumTracks = 500
    static let maximumBytes = 262_144

    enum Mode: Sendable { case append, replace }
    enum Issue: Sendable { case missingTitle, invalidDuration, unexpectedColumns }

    struct Row: Equatable, Sendable {
        let sourceLine: Int
        let title: String
        let duration: String
        let issue: Issue?
    }

    let rows: [Row]
    let exceedsLimit: Bool
    let canApply: Bool

    init(_ source: String) {
        guard let lines = Self.boundedLines(in: source) else {
            rows = []
            exceedsLimit = true
            canApply = false
            return
        }

        var parsed: [Row] = []
        for (number, line) in lines {
            if Task.isCancelled { break }
            parsed.append(Self.parse(line, number: number))
        }
        rows = Task.isCancelled ? [] : parsed
        exceedsLimit = false
        canApply = !rows.isEmpty && rows.allSatisfy { $0.issue == nil }
    }

    /// Stop at the first excess track without splitting the whole source or parsing a prefix.
    private static func boundedLines(in source: String) -> [(Int, Substring)]? {
        guard source.utf8.count <= maximumBytes else { return nil }
        var lines: [(Int, Substring)] = []
        var remaining = source[...]
        var number = 0
        while !remaining.isEmpty {
            guard !Task.isCancelled else { return [] }
            let line = remaining.prefix { !$0.isNewline }
            remaining = remaining[line.endIndex...].dropFirst()
            number += 1
            guard !line.allSatisfy(\.isWhitespace) else { continue }
            guard lines.count < maximumTracks else { return nil }
            lines.append((number, line))
        }
        return lines
    }

    private static var listMarker: Regex<Substring> {
        /(?:\([0-9]{1,3}\)|[0-9]{1,3}(?:[.):]|\s*[-\u{2013}\u{2014}]))(?=\s|$)/
    }

    private static func parse(_ line: Substring, number: Int) -> Row {
        let fields = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let numbered = hasNumberColumn(fields)
        let columns = fields.dropFirst(numbered ? 1 : 0)
        guard columns.count <= 2, var title = columns.first else {
            return Row(sourceLine: number, title: String(line), duration: "", issue: .unexpectedColumns)
        }

        // Extract the time first: in "1 - 2:34" the number is the title.
        let duration: String = if columns.count == 2, let value = columns.last {
            timeToken(value) ?? value
        } else {
            extractTime(from: &title)
        }
        if !numbered, let prefix = title.prefixMatch(of: listMarker) {
            title = title[prefix.range.upperBound...].trimmingCharacters(in: .whitespaces)
        }

        var issue: Issue?
        if title.isEmpty {
            issue = .missingTitle
        } else if !duration.isEmpty, ManualAlbumDraft.durationSeconds(duration) == nil {
            issue = .invalidDuration
        }
        return Row(sourceLine: number, title: title, duration: duration, issue: issue)
    }

    private static func hasNumberColumn(_ fields: [String]) -> Bool {
        guard fields.count > 1 else { return false }
        if fields[0].wholeMatch(of: listMarker) != nil { return true }
        guard fields[0].wholeMatch(of: /[0-9]{1,3}/) != nil else { return false }
        // Two columns can mean either number + title or numeric title + time.
        return fields.count > 2 || (!fields[1].isEmpty && timeToken(fields[1]) == nil)
    }

    private static func extractTime(from title: inout String) -> String {
        guard let space = title.lastIndex(where: \.isWhitespace),
              let time = timeToken(String(title[title.index(after: space)...])) else { return "" }
        title = title[..<space].trimmingCharacters(in: .whitespaces)
        if let separator = title.firstMatch(of: /\s[-\u{2013}\u{2014}]$/) {
            title = title[..<separator.range.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        return time
    }

    private static func timeToken(_ text: String) -> String? {
        let wrapped = (text.first == "(" && text.last == ")") || (text.first == "[" && text.last == "]")
        let token = wrapped ? text.dropFirst().dropLast() : text[...]
        guard token.contains(":"), token.contains(where: \.isNumber),
              token.wholeMatch(of: /[+-]?[0-9]*:[+-]?[0-9:]*/) != nil else { return nil }
        return String(token)
    }
}

extension ManualAlbumDraft.Disc {
    func pasteOffset(for mode: TrackPaste.Mode = .append) -> Int {
        guard mode == .append else { return 0 }
        if tracks.count == 1, tracks.first?.isEmptyPlaceholder(.initial) == true { return 0 }
        return trackCount
    }
}

extension ManualAlbumDraft {
    mutating func apply(_ paste: TrackPaste, to discID: UUID, mode: TrackPaste.Mode = .append) -> Bool {
        guard paste.canApply, let index = discs.firstIndex(where: { $0.id == discID }),
              index == discs.lastIndex(where: { $0.id == discID }) else { return false }

        let offset = discs[index].pasteOffset(for: mode)
        guard offset + paste.rows.count <= TrackPaste.maximumTracks, !Task.isCancelled else { return false }
        let inserted = paste.rows.map { Track(title: $0.title, duration: $0.duration) }
        guard !Task.isCancelled else { return false }
        discs[index].tracks.replaceSubrange(offset..., with: inserted)
        return true
    }
}
