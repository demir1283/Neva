import Foundation

@MainActor
enum HomeContentRules {
    /// What the page may show: not what you said not to recommend (nor anything of such an artist), nor songs the history
    /// says you don't want, nor community playlists. Sendable: the "Yeni çıkanlar" task
    /// running alongside uses it too.
    nonisolated static func wanted(hidden: Set<String>, profile: ListeningProfile) -> @Sendable (MediaItem) -> Bool {
        { [hidden, profile] i in
            !hidden.hides(i) && !profile.isUnwanted(i.videoId) && !isCommunityList(i)
        }
    }

    // MARK: - Which rows and items

    static func titled(_ s: Shelf, _ topic: YTWords.Topic) -> Bool { YTWords.says(s.title, topic) }

    /// YouTube Music's "Yeniden dinleyin" / "Listen again".
    static func isListenAgain(_ s: Shelf) -> Bool { titled(s, .listenAgain) }

    /// "Topluluktan" / "From the community".
    static func isCommunity(_ s: Shelf) -> Bool { titled(s, .community) }

    /// A playlist made by some other YouTube user (shown with its view count); those belong
    /// in search results only.
    nonisolated static func isCommunityList(_ item: MediaItem) -> Bool {
        guard item.kind == .playlist, !isOfficial(item) else { return false }
        let sub = item.subtitle.lowercased(with: Locale(identifier: "tr_TR"))
        if sub.contains("görüntüleme") || sub.contains(" views") || sub.contains("izlenme") { return true }
        return M.language != .tr && M.language != .en && PlayCount.isCount(item.subtitle)
    }

    /// YouTube Music's mixes for this account: liked songs, supermixes, discovery mixes.
    static func isPersonalMix(_ item: MediaItem) -> Bool {
        let id = item.playlistId ?? item.browseId ?? ""
        return id.contains("RDTMAK") || id == "LM" || id == "VLLM"
    }

    /// YouTube Music's editorial playlists ("RDCLAK…").
    nonisolated static func isOfficial(_ item: MediaItem) -> Bool {
        (item.playlistId ?? item.browseId ?? "").contains("RDCLAK")
    }

    // MARK: - Category pages

    /// Rows that are about the listener, not the category.
    private static func isPersonal(_ s: Shelf) -> Bool {
        isListenAgain(s) || titled(s, .forYou) || isCommunity(s)
    }

    /// A mood / genre page (Rahatlama, Uyku…): only what fits the category — YouTube
    /// Music's official playlists and songs — without the personal rows (Yeniden dinleyin,
    /// Sizin için derlenenler) and community playlists.
    static func categoryPage(_ page: BrowsePage) -> BrowsePage {
        var out = page
        out.sections = page.sections.compactMap { s -> Shelf? in
            if s.layout == .nav { return s }
            if isPersonal(s) { return nil }
            var s = s
            s.items = s.items.filter { Self.isOfficial($0) || $0.kind == .song }
            return s.items.count >= 3 ? s : nil
        }
        if out.sections.contains(where: { $0.layout != .nav }) { return out }
        // Nothing official there: at least leave out the personal rows.
        out.sections = page.sections.filter { !isPersonal($0) }
        return out
    }

    static func editorialPool(_ music: BrowsePage, extra: [MediaItem], wanted: (MediaItem) -> Bool) -> [MediaItem] {
        let official = music.sections.flatMap(\.items).filter { isOfficial($0) }
        return HomeMixing.unique(official + extra, limit: 60).filter(wanted)
    }

    /// From an artist page: similar artists, playlists it's on, its albums and singles.
    static func similarParts(_ sections: [Shelf], _ wanted: (MediaItem) -> Bool)
        -> (artists: [MediaItem], playlists: [MediaItem], releases: [MediaItem]) {
        let items = sections.flatMap(\.items).filter(wanted)
        return (items.filter(\.isArtist), items.filter { $0.kind == .playlist }, items.filter { $0.kind == .album })
    }

    // MARK: - Release dates

    /// Whether a YouTube upload ("CamelPhat - Loving Me (Official Visualiser)") is this
    /// release ("Loving Me").
    static func sameTitle(_ release: String, _ upload: String) -> Bool {
        func core(_ t: String) -> String {
            var t = QueueCurator.stripDecorations(t)
            if let r = t.range(of: " - ") { t = String(t[r.upperBound...]) }
            return QueueCurator.normalize(t)
        }
        let a = core(release), b = core(upload)
        guard a.count >= 2, b.count >= 2 else { return false }
        return a == b || (a.count >= 4 && b.contains(a)) || (b.count >= 4 && a.contains(b))
    }

    /// The year shown with a release ("Single • 2024"), if any.
    static func year(_ item: MediaItem) -> Int? {
        item.subtitle.components(separatedBy: CharacterSet.decimalDigits.inverted)
            .filter { $0.count == 4 }
            .compactMap { Int($0) }
            .first { (1950...2100).contains($0) }
    }

    /// Out this year (or last year, in January and February).
    static func isRecent(_ item: MediaItem, now: Date = Date()) -> Bool {
        guard let y = year(item) else { return false }
        let cal = Calendar.current
        let thisYear = cal.component(.year, from: now)
        return y >= thisYear || (y == thisYear - 1 && cal.component(.month, from: now) <= 2)
    }

    /// Shows a year before last year.
    static func isOld(_ item: MediaItem, now: Date = Date()) -> Bool {
        guard let y = year(item) else { return false }
        return y < Calendar.current.component(.year, from: now) - 1
    }
}
