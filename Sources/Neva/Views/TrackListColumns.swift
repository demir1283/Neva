import Foundation

/// A random-access view over the original array. Keep the item's stable identity
/// while providing positions for striping, numbering and the paging trigger.
struct IndexedMediaItems: RandomAccessCollection {
    private let items: [MediaItem]
    init(_ items: [MediaItem]) { self.items = items }
    var startIndex: Int { items.startIndex }
    var endIndex: Int { items.endIndex }
    subscript(index: Int) -> (offset: Int, element: MediaItem) { (index, items[index]) }
}

enum ThirdColumn { case album, date, hidden }
enum TimeColumn { case duration, year, hidden }

/// Width-independent facts for a list. The collection index updates these
/// alongside its positions. A resize only selects which columns to display.
struct TrackColumnSummary {
    private(set) var count = 0
    private(set) var tracks = 0
    private(set) var artists = 0
    private(set) var albums = 0
    private(set) var plays = 0
    private(set) var durations = 0
    private(set) var playCounts = 0
    private(set) var timed = 0
    private(set) var longTimes = 0
    private(set) var dates = 0
    private(set) var counts = 0

    // Bounded to this list, including during long continuation sessions.
    private var subtitles: [String: PlayCount.Parts] = [:]

    init(_ items: [MediaItem] = []) {
        for item in items { add(item) }
    }

    func parts(for subtitle: String) -> PlayCount.Parts? { subtitles[subtitle] }

    mutating func add(_ item: MediaItem) {
        count += 1
        adjustMetadata(item, by: 1)
        guard item.isTrack else { return }
        tracks += 1
        adjustSubtitle(item, by: 1)
    }

    mutating func replace(_ old: MediaItem, with new: MediaItem) {
        // Collection details can change after the page arrives. Album, play
        // count and duration updates do not require parsing a subtitle again.
        adjustMetadata(old, by: -1)
        adjustMetadata(new, by: 1)
        guard old.artists.isEmpty != new.artists.isEmpty || old.subtitle != new.subtitle else { return }
        adjustSubtitle(old, by: -1)
        adjustSubtitle(new, by: 1)
    }

    private mutating func adjustMetadata(_ item: MediaItem, by delta: Int) {
        if let duration = item.duration {
            durations += delta
            if !duration.isEmpty {
                timed += delta
                let bytes = duration.utf8
                let separator = UInt8(ascii: ":")
                if let colon = bytes.firstIndex(of: separator), bytes[bytes.index(after: colon)...].contains(separator) {
                    longTimes += delta
                }
            }
        }
        if item.plays != nil { playCounts += delta }
        guard item.isTrack else { return }
        if item.plays != nil { plays += delta }
        if item.album != nil { albums += delta }
    }

    private mutating func adjustSubtitle(_ item: MediaItem, by delta: Int) {
        guard item.artists.isEmpty else { artists += delta; return }
        adjustParts(item.subtitle, by: delta)
    }

    // Keep the text scan out of the hot loop for songs with linked artists.
    @inline(never) private mutating func adjustParts(_ subtitle: String, by delta: Int) {
        guard !subtitle.isEmpty else { return }
        let parts: PlayCount.Parts
        if let cached = subtitles[subtitle] {
            parts = cached
        } else {
            parts = PlayCount.Parts(subtitle)
            if delta > 0, subtitles.count < 128 { subtitles[subtitle] = parts }
        }
        if parts.hasDate { dates += delta }
        if parts.hasCount { counts += delta }
    }
}

struct TrackListColumns {
    /// Resizing within a band does not change any column decision.
    enum Width {
        case narrow, medium, wide

        init(_ points: CGFloat) {
            self = points > 700 ? .wide : (points > 640 ? .medium : .narrow)
        }
    }

    struct DiagnosticKey: Equatable {
        let first: String?
        let count: Int
        let durations: Int
        let playCounts: Int
        let artist: Bool
        let third: ThirdColumn
        let plays: Bool
        let time: TimeColumn
    }

    let artist: Bool
    let third: ThirdColumn
    let time: TimeColumn
    let timeWidth: CGFloat
    let plays: Bool
    let secondShowsPlays: Bool
    let diagnosticKey: DiagnosticKey?

    init(_ items: [MediaItem], width: Width, showAlbum: Bool, showHeader: Bool,
         excluding artistName: String? = nil, diagnostics: Bool = false,
         summary: TrackColumnSummary? = nil) {
        let facts = summary ?? TrackColumnSummary(items)
        let tracks = facts.tracks
        if let artistName {
            artist = items.contains { item in
                item.artists.contains { !TrackListRowsNames.same($0.name, artistName) }
            }
        } else {
            artist = true
        }
        timeWidth = facts.longTimes > 0 ? 62 : 48
        time = facts.timed > 0 ? .duration :
            (tracks < facts.count && items.contains { $0.releaseYear != nil } ? .year : .hidden)
        let threshold = (tracks + 1) / 2
        if !showAlbum || width != .wide {
            third = .hidden
        } else if tracks == 0 || facts.albums > 0 {
            third = .album
        } else {
            third = facts.dates >= threshold ? .date : .hidden
        }
        plays = third != .date && width != .narrow && facts.plays > 0
        secondShowsPlays = showHeader && !plays && tracks > 0 && facts.artists == 0 &&
            (third == .date || facts.counts >= threshold)
        diagnosticKey = diagnostics ? DiagnosticKey(first: items.first?.id, count: items.count,
            durations: facts.durations, playCounts: facts.playCounts, artist: artist, third: third,
            plays: plays, time: time) : nil
    }
}

/// Artist names compared as people read them (case and accents aside).
enum TrackListRowsNames {
    static func same(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}

/// Shared by the second and date columns. Linked artists never use the fallback.
struct TrackRowText {
    let artists: [ArtistRef]
    let fallback: String
    let date: String

    init(artists: [ArtistRef], subtitle: String, excluding name: String?,
         showSecond: Bool, showDate: Bool, showPlays: Bool, parts: PlayCount.Parts? = nil) {
        if artists.isEmpty {
            let needsParts = showDate || (showSecond && (name != nil || showPlays))
            let parsed = needsParts ? (parts ?? PlayCount.Parts(subtitle)).display(subtitle) : nil
            date = showDate ? (parsed?.date ?? "") : ""
            self.artists = []
            if !showSecond {
                fallback = ""
            } else if name != nil {
                fallback = parsed?.withoutCount ?? subtitle
            } else if showDate, let count = parsed?.datedCount {
                fallback = count
            } else {
                fallback = showPlays ? (parsed?.withoutCount ?? subtitle) : subtitle
            }
        } else {
            date = ""
            fallback = ""
            if showSecond, let name {
                let others = artists.filter { !TrackListRowsNames.same($0.name, name) }
                self.artists = others.isEmpty ? artists : others
            } else {
                self.artists = artists
            }
        }
    }
}

/// A row's play count and the rest of its subtitle: "12 B görüntüleme • 11 Eyl 2025" →
/// ("12 B görüntüleme", "11 Eyl 2025").
enum PlayCount {
    // Substring matching also covers the plural forms "plays" and "views".
    static let words = YTWords.words(.counts)
    static let columnWidth: CGFloat = 92

    // Most fields use an ASCII digit and a literal count word, including
    // "görüntüleme". Fall back for Unicode numerals and decomposed accents.
    private static let encodedWords = words.map { Array($0.utf8) }

    private static func features(_ bytes: Slice<UnsafeBufferPointer<UInt8>>) -> (number: Bool, word: Bool) {
        let number = bytes.contains { (48...57).contains($0) }
        let word = encodedWords.contains { token in
            bytes.indices.contains { i in
                bytes[i] == token[0] && bytes[i...].starts(with: token)
            }
        }
        if (number && word) || bytes.allSatisfy({ $0 < 128 }) { return (number, word) }
        let field = String(decoding: bytes, as: UTF8.self)
        return (number || field.contains(where: \.isNumber), word || words.contains { field.contains($0) })
    }

    private static let separator = Array(" • ".utf8)

    /// Keep field positions only. Materialize display strings for visible rows.
    struct Parts {
        private var first: Int?
        private var fields = 0
        private var multiple = false
        private var separated = false
        private(set) var hasCount = false
        var hasDate: Bool { first != nil && fields > 1 }

        init(_ text: String) {
            var lower = text.lowercased()
            lower.withUTF8 { bytes in
                var start = 0, number = false, word = false
                func accept(_ end: Int) {
                    guard start < end else { return }
                    let f = PlayCount.features(bytes[start..<end])
                    number = number || f.number
                    word = word || f.word
                    if f.number && f.word {
                        if first == nil { first = fields } else { multiple = true }
                    }
                    fields += 1
                }
                // The exact UTF-8 separator used by the service, including spaces.
                let separator = PlayCount.separator
                var i = 0
                while i < bytes.count {
                    if bytes[i] == separator[0] && bytes[i...].starts(with: separator) {
                        separated = true
                        accept(i)
                        i += separator.count
                        start = i
                    } else { i += 1 }
                }
                accept(bytes.count)
                // The header can match even when the number and word are in different fields.
                hasCount = number && word
            }
        }

        func display(_ text: String) -> (datedCount: String?, date: String?, withoutCount: String) {
            if !separated { return (nil, nil, first == nil ? text : "") }
            let values = text.components(separatedBy: " • ").filter { !$0.isEmpty }
            guard let first, values.indices.contains(first) else {
                return (nil, nil, values.joined(separator: " • "))
            }
            let rest = values.enumerated().filter { $0.offset != first }.map(\.element).joined(separator: " • ")
            let clean = multiple ? values.filter { !PlayCount.isCount($0) }.joined(separator: " • ") : rest
            return hasDate ? (values[first], rest, clean) : (nil, nil, clean)
        }
    }

    static func isCount(_ text: String) -> Bool { Parts(text).hasCount }
    static func without(_ subtitle: String) -> String { Parts(subtitle).display(subtitle).withoutCount }
    static func hasDate(_ subtitle: String) -> Bool { Parts(subtitle).hasDate }

    static func split(_ subtitle: String) -> (count: String, date: String)? {
        let parts = Parts(subtitle)
        guard parts.hasDate else { return nil }
        let result = parts.display(subtitle)
        guard let count = result.datedCount, let date = result.date else { return nil }
        return (count, date)
    }
}
