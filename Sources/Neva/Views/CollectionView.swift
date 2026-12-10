import SwiftUI

/// Playlist / album / podcast page in the Apple Music layout.
struct CollectionView: View {
    let target: BrowseTarget
    @Environment(AppModel.self) private var app
    @Environment(\.density) private var d

    @ViewState var page: BrowsePage? = nil
    @ViewState var tracks: [MediaItem] = []
    @ViewState var trackSectionID: String? = nil
    @ViewState var continuation: String? = nil
    @ViewState var loadingMore = false
    @ViewState var error: String? = nil
    @ViewState var actionError: String? = nil
    /// The library state just chosen with the button, until the page is read again.
    @ViewState var savedChoice: Bool? = nil
    @ViewState var saving = false
    /// Lengths found for episodes their page left without one, and the ones already asked for.
    @ViewState var foundLengths: [String: String] = [:]
    @ViewState var askedLengths: Set<String> = []
    /// The same for play counts (playlists' pages have none).
    @ViewState var foundPlays: [String: String] = [:]
    /// The header's entrance has played (once per visit).
    @ViewState var headerShown = false
    /// A long description shown whole ("Devamı").
    @ViewState var aboutOpen = false
    @ViewState var askedPlays: Set<String> = []
    /// The same for music videos' albums (rows loaded further down).
    @ViewState var askedAlbums: Set<String> = []

    private var isAlbum: Bool { target.kind == .album }
    private var isMix: Bool { target.kind == .mix }
    private var isPodcast: Bool { target.kind == .podcast }

    /// Checks again on ⌘R and when the app comes back to the screen.
    private var taskKey: String {
        "\(app.engine.sessionID)|\(app.refreshToken)|\(AppActivity.shared.isVisible)"
    }
    private var isLiked: Bool { target.browseId == "VLLM" }
    private var title: String { page?.header?.title.isEmpty == false ? (page?.header?.title ?? "") : (target.title ?? "") }

    private var contextPlaylist: String? {
        if target.browseId.hasPrefix("VL") { return String(target.browseId.dropFirst(2)) }
        // A podcast ("MPSP" + the playlist of its episodes).
        if target.browseId.hasPrefix("MPSP") { return String(target.browseId.dropFirst(4)) }
        return playlistId(inEndpoint: page?.header?.play) ?? tracks.first?.playlistId
    }

    private var isPlayingHere: Bool {
        guard let v = app.engine.track?.videoId else { return false }
        return app.engine.isPlaying && tracks.contains { $0.videoId == v }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if page != nil {
                    header
                        .opacity(headerShown ? 1 : 0)
                        .offset(y: headerShown ? 0 : 12)
                        .padding(.horizontal, d.pad)
                        .padding(.top, d.v(18, 28))
                        .padding(.bottom, d.v(16, 26))
                        // The cover's colours, softly across the top of the page, as on artist pages.
                        .background(alignment: .top) { CoverWash(url: washCover, tint: washTint) }
                        .onAppear {
                            guard !headerShown else { return }
                            withAnimation(.smooth(duration: 0.7).delay(0.05)) { headerShown = true }
                        }
                    if tracks.isEmpty {
                        EmptyStateView(systemImage: "music.note.list", title: M.t("Burada henüz şarkı yok", "No songs here yet"))
                    } else {
                        TrackList(items: tracks, numbered: isAlbum, showArtwork: !isAlbum, showAlbum: !isAlbum,
                                  context: contextPlaylist, onReachEnd: loadMore)
                            .padding(.horizontal, d.pad)
                            .environment(\.playlistEdit, editContext)
                        if loadingMore {
                            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding()
                        }
                        footer
                    }
                    VStack(alignment: .leading, spacing: d.sectionGap) {
                        ForEach(extraSections) { ShelfView(section: $0) }
                    }
                    .padding(.top, d.v(24, 36))
                } else if let error {
                    ErrorView(message: error) { Task { await load(force: true) } }
                } else {
                    PageSkeleton(layout: .collection(album: isAlbum))
                }
            }
            .padding(.bottom, 24)
        }
        .navigationTitle(title)
        .pageChrome()
        .task(id: taskKey) { await load() }
        .onChange(of: app.engine.playlistRevision) { _, _ in
            // Something changed in a playlist (maybe this one): reload quietly.
            Task { await load(force: true) }
        }
    }

    // MARK: Editing (playlists the account owns, and Beğenilen Müzikler)

    private var ownedPlaylistId: String? {
        guard page?.header?.editable == true else { return nil }
        return page?.header?.playlistId ?? (target.browseId.hasPrefix("VL") ? String(target.browseId.dropFirst(2)) : nil)
    }

    private var editContext: PlaylistEditContext? {
        if isLiked {
            return PlaylistEditContext(title: title, canMove: false, removeLabel: M.t("Beğenilenlerden Kaldır", "Remove from Liked Music"),
                                       remove: { item in
                                           guard let v = item.videoId else { return }
                                           withAnimation { tracks.removeAll { $0.id == item.id } }
                                           app.engine.rate(videoId: v, status: .indifferent)
                                       },
                                       move: { _, _ in })
        }
        guard let pl = ownedPlaylistId else { return nil }
        return PlaylistEditContext(title: title, canMove: true, removeLabel: M.t("Bu Listeden Kaldır", "Remove from This Playlist"),
                                   remove: { item in remove(item, from: pl) },
                                   move: { item, delta in move(item, delta, in: pl) })
    }

    private func remove(_ item: MediaItem, from pl: String) {
        guard let v = item.videoId, let set = item.setVideoId,
              let i = tracks.firstIndex(where: { $0.id == item.id }) else { return }
        withAnimation { _ = tracks.remove(at: i) }
        Task {
            do {
                try await app.engine.removeFromPlaylist(pl, videoId: v, setVideoId: set)
            } catch {
                withAnimation { tracks.insert(item, at: min(i, tracks.count)) }
                actionError = error.localizedDescription
            }
        }
    }

    private func move(_ item: MediaItem, _ delta: Int, in pl: String) {
        guard let set = item.setVideoId, let i = tracks.firstIndex(where: { $0.id == item.id }) else { return }
        let j = i + delta
        guard tracks.indices.contains(j) else { return }
        // "Move before X": up → before the previous entry; down → before the one after next.
        let before: String? = delta < 0 ? tracks[j].setVideoId
            : (tracks.indices.contains(i + 2) ? tracks[i + 2].setVideoId : nil)
        withAnimation { tracks.swapAt(i, j) }
        Task {
            do {
                try await app.engine.movePlaylistItem(pl, setVideoId: set, before: before)
            } catch {
                withAnimation { tracks.swapAt(i, j) }
                actionError = error.localizedDescription
            }
        }
    }

    private func editPlaylist() {
        guard let pl = ownedPlaylistId, let h = page?.header else { return }
        app.playlistEditor = .edit(playlistId: pl, title: h.title,
                                   description: h.rawDescription ?? h.description,
                                   privacy: PlaylistPrivacy(rawValue: h.privacy ?? "") ?? .PRIVATE)
    }

    // MARK: Header

    private var typeLabel: String {
        if isAlbum, let first = page?.header?.subtitle.components(separatedBy: " • ").first, !first.isEmpty { return first }
        if isMix { return "Mix" }
        return target.kind == .podcast ? "Podcast" : M.t("Çalma Listesi", "Playlist")
    }

    private var metaLine: String {
        guard let h = page?.header else { return "" }
        let sub = h.subtitle.components(separatedBy: " • ").filter { !$0.isEmpty }
        var parts: [String] = isAlbum ? Array(sub.dropFirst()) : sub.filter { $0 != typeLabel }
        parts.insert(typeLabel, at: 0)
        return parts.joined(separator: " · ")
    }

    /// What colours the header's wash: the cover, or for a drawn cover its colour.
    private var washCover: String? {
        guard !isLiked, target.coverArtist?.isEmpty != false else { return nil }
        return page?.header?.thumbnail.flatMap { $0.isEmpty ? nil : $0 } ?? target.cover
    }

    private var washTint: Color? {
        if isLiked { return .brand }
        if let artist = target.coverArtist, !artist.isEmpty { return HomePalette.color(for: artist) }
        return nil
    }

    private var header: some View {
        // The cover sits on the text's baseline; with a long description opened, the text
        // grows well past the cover, so the two are centred on each other instead.
        HStack(alignment: aboutOpen ? .center : .bottom, spacing: d.v(18, 26)) {
            Group {
                if isLiked {
                    ZStack {
                        Rectangle().fill(Palette.likedGradient)
                        Image(systemName: "heart.fill").font(.system(size: d.headerArt / 3)).foregroundStyle(.white)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else if isMix {
                    // The same cover as the mix's card: the artist's picture with its band.
                    ZStack(alignment: .bottomLeading) {
                        Artwork(url: page?.header?.thumbnail, cornerRadius: 10, placeholder: "music.note.list")
                        MixBand(title: title, width: d.headerArt)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else if let artist = target.coverArtist, !artist.isEmpty {
                    ArtistListCover(artist: artist, label: M.t("Popüler şarkılar", "Top songs"))
                } else {
                    Artwork(url: page?.header?.thumbnail.flatMap { $0.isEmpty ? nil : $0 } ?? target.cover,
                            cornerRadius: 10, placeholder: "music.note.list")
                }
            }
            .frame(width: d.headerArt, height: d.headerArt)
            .shadow(color: .black.opacity(0.3), radius: d.v(14, 22), y: d.v(6, 10))

            VStack(alignment: .leading, spacing: d.v(4, 6)) {
                Text(title)
                    .font(.system(size: d.headerTitle, weight: .bold))
                    .lineLimit(2)
                if let h = page?.header, !h.strapline.isEmpty {
                    if !h.artists.isEmpty {
                        // Each artist links to their own page; the songs' credits name the
                        // ones YouTube joined into a single link.
                        CreditLine(text: h.strapline, artists: h.artists + tracks.flatMap(\.artists),
                                   font: .system(size: d.headerStrap, weight: .medium), color: .brand)
                    } else {
                        Text(h.strapline).font(.system(size: d.headerStrap, weight: .medium)).foregroundStyle(Color.brand)
                    }
                }
                Text(metaLine)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                if let about = page?.header?.description, !about.isEmpty {
                    // Long ones open whole with "Devamı" and fold back with "Daha az".
                    let long = about.count > (d.isCompact ? 140 : 220) || about.contains("\n")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(about)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(aboutOpen ? nil : (d.isCompact ? 2 : 3))
                            .fixedSize(horizontal: false, vertical: aboutOpen)
                            .textSelection(.enabled)
                        if long {
                            Button(aboutOpen ? M.t("Daha az", "Less") : M.t("Devamı", "More")) {
                                withAnimation(.soft) { aboutOpen.toggle() }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.brand)
                        }
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.top, d.v(2, 4))
                }
                HStack(spacing: 10) {
                    CapsuleButton(title: isPlayingHere ? M.t("Duraklat", "Pause") : M.t("Çal", "Play"),
                                  systemImage: isPlayingHere ? "pause.fill" : "play.fill", prominent: true) {
                        if isPlayingHere { app.engine.togglePlay() } else { playAll() }
                    }
                    CapsuleButton(title: M.t("Karıştır", "Shuffle"), systemImage: "shuffle") { shufflePlay() }
                    if let radio = page?.header?.radio {
                        CapsuleButton(title: M.t("Radyo", "Radio"), systemImage: "dot.radiowaves.left.and.right") {
                            app.engine.play(endpoint: radio)
                        }
                    }
                    if ownedPlaylistId != nil {
                        CapsuleButton(title: M.t("Düzenle", "Edit"), systemImage: "pencil") { editPlaylist() }
                    }
                    if let item = libraryItem {
                        let kept = isSaved(item)
                        CapsuleButton(title: kept ? M.t("Kitaplıkta", "In Library") : M.t("Kitaplığa Ekle", "Add to Library"),
                                      systemImage: kept ? "checkmark" : "plus") {
                            setSaved(item, !kept)
                        }
                        .help(kept ? M.t("Kitaplıktan kaldır", "Remove from Library")
                                   : M.t("Kitaplığına kaydet", "Save to your Library"))
                        .disabled(saving)
                        .animation(.soft, value: kept)
                    }
                    if let p = page?.header?.privacy.flatMap(PlaylistPrivacy.init(rawValue:)) {
                        Label(p.title, systemImage: p.icon)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)
                    }
                }
                .padding(.top, d.v(8, 12))
                if let actionError {
                    Text(actionError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                        .onTapGesture { self.actionError = nil }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var footer: some View {
        Text(page?.header?.secondSubtitle ?? "")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.horizontal, d.pad + 10)
            .padding(.top, d.v(10, 14))
    }

    private var extraSections: [Shelf] {
        (page?.sections ?? []).filter { $0.id != trackSectionID && $0.layout != .top }
    }

    // MARK: Library

    /// This album or someone else's playlist, as the library keeps it; nil where the page
    /// can't be kept (mixes, the account's own playlists, Beğenilen müzikler, signed out).
    private var libraryItem: MediaItem? {
        guard app.engine.loggedIn, [.album, .playlist, .podcast].contains(target.kind),
              !isMix, !isLiked, target.coverArtist == nil,
              let h = page?.header, h.editable != true else { return nil }
        let id = target.browseId
        if isAlbum {
            guard id.hasPrefix("MPRE") else { return nil }
        } else if isPodcast {
            guard id.hasPrefix("MPSP") else { return nil }
        } else {
            let pid = id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
            guard id.hasPrefix("VL"), !pid.isEmpty, pid != "LM", pid != "SE", !PlaylistID.isMix(pid) else { return nil }
        }
        // Written as the library's own cards are: who made it, and an album's year.
        let year = h.subtitle.components(separatedBy: " • ").last { $0.count == 4 && Int($0) != nil }
        let by = h.strapline.isEmpty ? h.subtitle : h.strapline
        let subtitle = isAlbum ? [by, year].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • ") : by
        return MediaItem(uid: "page-\(id)", kind: isAlbum ? .album : (isPodcast ? .podcast : .playlist), title: title,
                         subtitle: subtitle, thumbnail: h.thumbnail ?? target.cover, videoId: nil, browseId: id, params: nil,
                         playlistId: isAlbum ? playlistId(inEndpoint: h.play) : nil, artists: h.artists,
                         album: nil, duration: nil, explicit: false, play: h.play, wide: false, color: nil)
    }

    private func isSaved(_ item: MediaItem) -> Bool {
        savedChoice ?? page?.header?.saved ?? app.engine.inLibrary(item)
    }

    private func setSaved(_ item: MediaItem, _ on: Bool) {
        actionError = nil
        saving = true
        withAnimation(.soft) { savedChoice = on }
        Task {
            let ok = await app.engine.setInLibrary(item, on)
            saving = false
            if !ok {
                withAnimation(.soft) { savedChoice = !on }
                actionError = on ? M.t("Kitaplığa eklenemedi. Yeniden dene.", "Couldn't add to your Library. Try again.")
                                 : M.t("Kitaplıktan kaldırılamadı. Yeniden dene.", "Couldn't remove from your Library. Try again.")
            }
        }
    }

    // MARK: Actions

    private func playAll() {
        if let ep = page?.header?.play {
            app.engine.play(endpoint: ep)
        } else if let first = tracks.first {
            app.play(first, context: contextPlaylist)
        }
    }

    private func shufflePlay() {
        if let ep = page?.header?.shuffle {
            app.engine.play(endpoint: ep)
        } else if let pl = contextPlaylist, !isMix {
            app.engine.play(endpoint: watchPlaylistEndpoint(pl, params: "wAEB"))
        } else {
            playAll()
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                app.engine.shuffle()
            }
        }
    }

    // MARK: Loading

    /// Shows the page kept in memory at once and fetches it again only when it is no
    /// longer current (`force`: in any case, e.g. after the playlist was edited).
    private func load(force: Bool = false) async {
        error = nil
        if page == nil, let kept = app.keptPage(for: target) { apply(kept) }
        if !force, page != nil, PageCache.shared.isFresh(PageCache.page(target)) { return }
        do {
            let p = try await app.page(for: target, force: true)
            guard !Task.isCancelled else { return }
            if let old = page {
                // Unchanged: the list stays as it is (with the songs loaded further down).
                if !old.sameContent(as: p) {
                    withAnimation(.easeInOut(duration: 0.35)) { apply(p) }
                }
            } else {
                apply(p)
            }
        } catch is CancellationError {
        } catch {
            if page == nil { self.error = error.localizedDescription }
        }
    }

    private func apply(_ p: BrowsePage) {
        let main = p.sections.first { $0.layout == .list && $0.hasTracks }
        trackSectionID = main?.id
        tracks = (main?.items ?? []).filter(\.isTrack)
        continuation = main?.continuation
        page = p
        // The page's own rows were looked up with it (bridge browse): only later rows are asked.
        askedAlbums.formUnion(tracks.filter { $0.album == nil }.compactMap(\.videoId))
        fillArtists()
        fillLengths()
        fillPlays()
    }

    /// An album's own songs name no artist (only "4,3 Mn dinlenme"): the album's artists.
    private func fillArtists() {
        guard isAlbum, let artists = page?.header?.artists, !artists.isEmpty else { return }
        for i in tracks.indices where tracks[i].artists.isEmpty && PlayCount.without(tracks[i].subtitle).isEmpty {
            tracks[i].artists = artists
        }
    }

    /// Music videos further down a playlist come without an album (the page's first ones get
    /// theirs with it): from the list's play queue, once per video.
    private func fillAlbums() {
        guard !isAlbum, !isMix, !isPodcast, let list = contextPlaylist, list != "LM", list != "SE" else { return }
        let missing = tracks.filter { $0.album == nil }.compactMap(\.videoId).filter { !askedAlbums.contains($0) }
        guard !missing.isEmpty else { return }
        askedAlbums.formUnion(missing)
        Task {
            let found = await app.engine.albumsFor(playlistId: list, videoIds: missing)
            guard !found.isEmpty else { return }
            withAnimation(.soft) {
                for i in tracks.indices where tracks[i].album == nil {
                    if let v = tracks[i].videoId, let a = found[v] { tracks[i].album = a }
                }
            }
        }
    }

    /// Play counts the page left out (playlists), from the same list on YouTube. Asked once
    /// per song; what is found stays for reloads.
    private func fillPlays() {
        for i in tracks.indices where tracks[i].plays == nil {
            if let v = tracks[i].videoId, let n = foundPlays[v] { tracks[i].plays = n }
        }
        guard !isMix, !isPodcast, let list = contextPlaylist, list != "LM", list != "SE" else { return }
        let missing = tracks.filter { $0.plays == nil }.compactMap(\.videoId).filter { !askedPlays.contains($0) }
        guard !missing.isEmpty else { return }
        askedPlays.formUnion(missing)
        Task {
            var found = await app.engine.playCounts(playlistId: list, videoIds: missing,
                                                    albumId: isAlbum ? target.browseId : nil)
            let why = found.removeValue(forKey: "_why")
            EngineLog.write("Dinlenme sayıları: \(missing.count) istendi, \(found.count) bulundu"
                            + (why.map { " — \($0)" } ?? ""))
            guard !found.isEmpty else { return }
            foundPlays.merge(found) { old, _ in old }
            withAnimation(.soft) {
                for i in tracks.indices where tracks[i].plays == nil {
                    if let v = tracks[i].videoId, let n = found[v] { tracks[i].plays = n }
                }
            }
        }
    }

    /// Episodes come without their lengths: the list's play queue has them. Asked once per
    /// episode; what is found stays for reloads.
    private func fillLengths() {
        for i in tracks.indices where tracks[i].duration?.isEmpty != false {
            if let v = tracks[i].videoId, let l = foundLengths[v] { tracks[i].duration = l }
        }
        guard !isMix, let list = contextPlaylist else { return }
        let missing = tracks.filter { $0.duration?.isEmpty != false }.compactMap(\.videoId)
            .filter { !askedLengths.contains($0) }
        guard !missing.isEmpty else { return }
        askedLengths.formUnion(missing)
        Task {
            let found = await app.engine.lengths(playlistId: list, videoIds: missing)
            guard !found.isEmpty else { return }
            foundLengths.merge(found) { old, _ in old }
            withAnimation(.soft) {
                for i in tracks.indices where tracks[i].duration?.isEmpty != false {
                    if let v = tracks[i].videoId, let l = found[v] { tracks[i].duration = l }
                }
            }
        }
    }

    private func loadMore() {
        guard let token = continuation, !loadingMore else { return }
        loadingMore = true
        Task {
            defer { loadingMore = false }
            if let r = try? await app.engine.more(token) {
                let known = Set(tracks.map(\.id))
                tracks.append(contentsOf: r.items.filter { $0.isTrack && !known.contains($0.id) })
                continuation = r.continuation == token ? nil : r.continuation
                fillAlbums()
                fillArtists()
                fillLengths()
                fillPlays()
            } else {
                continuation = nil
            }
        }
    }
}

/// Made cover for an artist's popular songs list (Spotify / YouTube Music style): the
/// artist's colour (the same one as their station card), the list's name and the artist's
/// name in large type. Drawn, not downloaded.
private struct ArtistListCover: View {
    let artist: String
    let label: String

    var body: some View {
        GeometryReader { geo in
            let s = geo.size.width
            let color = HomePalette.color(for: artist)
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [color, color.opacity(0.78)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .background(Color.black)
                Image(systemName: "waveform")
                    .font(.system(size: s * 0.62, weight: .bold))
                    .foregroundStyle(.black.opacity(0.07))
                    .frame(width: s, height: s, alignment: .topTrailing)
                    .offset(x: s * 0.16, y: -s * 0.06)
                VStack(alignment: .leading, spacing: s * 0.03) {
                    HStack(spacing: s * 0.03) {
                        Rectangle().fill(.black.opacity(0.75)).frame(width: s * 0.02, height: s * 0.075)
                        Text(M.turkish ? label.uppercased(with: Locale(identifier: "tr_TR")) : label.uppercased())
                            .font(.system(size: s * 0.058, weight: .heavy))
                            .tracking(s * 0.004)
                            .foregroundStyle(.black.opacity(0.72))
                            .lineLimit(1)
                    }
                    Text(artist)
                        .font(.system(size: s * 0.15, weight: .heavy))
                        .foregroundStyle(.black)
                        .lineLimit(3)
                        .minimumScaleFactor(0.45)
                        .multilineTextAlignment(.leading)
                }
                .padding(s * 0.08)
            }
            .frame(width: s, height: s)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// A page header's soft background: its cover, blurred, spread across the whole width and
/// fading into the page downwards (or a colour, for a drawn cover).
private struct CoverWash: View {
    let url: String?
    let tint: Color?

    var body: some View {
        GeometryReader { g in
            Group {
                if let url {
                    Artwork(url: url, cornerRadius: 0, placeholder: "music.note.list")
                        .frame(width: g.size.width, height: g.size.height)
                        .clipped()
                        .blur(radius: 60)
                        .saturation(1.2)
                        .opacity(0.5)
                } else if let tint {
                    tint.opacity(0.3)
                }
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                         .init(color: .black.opacity(0.45), location: 0.6),
                                         .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
        }
        .allowsHitTesting(false)
    }
}
