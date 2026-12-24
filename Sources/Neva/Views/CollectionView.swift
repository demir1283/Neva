import SwiftUI

private struct CollectionPlayButton: View {
    @Environment(AppModel.self) private var app
    let index: CollectionTrackIndex
    let play: () -> Void

    private var isPlayingHere: Bool {
        guard let id = app.engine.track?.videoId else { return false }
        return app.engine.isPlaying && index.contains(videoId: id)
    }

    var body: some View {
        let playing = isPlayingHere
        CapsuleButton(title: playing ? M.t("Duraklat", "Pause") : M.t("Çal", "Play"),
                      systemImage: playing ? "pause.fill" : "play.fill", prominent: true) {
            if isPlayingHere { app.engine.togglePlay() } else { play() }
        }
    }
}

/// Playlist / album / podcast page in the Apple Music layout.
struct CollectionView: View {
    let target: BrowseTarget
    @Environment(AppModel.self) private var app
    @Environment(\.density) private var d

    @ViewState var page: BrowsePage? = nil
    @ViewState var tracks: [MediaItem] = []
    @ViewState var trackSectionID: String? = nil
    @ViewState private var cursor = CollectionCursor()
    @ViewState private var trackIndex = CollectionTrackIndex()
    @ViewState private var details = CollectionDetails()
    @ViewState var loadingMore = false
    @ViewState private var reads = PageReadTasks()
    @ViewState private var resumeMore = false
    @ViewState private var resumeDetails = false
    @ViewState private var retry = 0
    @ViewState var error: String? = nil
    @ViewState var actionError: String? = nil
    /// The library state just chosen with the button, until the page is read again.
    @ViewState var savedChoice: Bool? = nil
    @ViewState var saving = false
    /// The header's entrance has played (once per visit).
    @ViewState var headerShown = false
    /// A long description shown whole ("Devamı").
    @ViewState var aboutOpen = false
    private var isAlbum: Bool { target.kind == .album }
    private var isMix: Bool { target.kind == .mix }
    private var isPodcast: Bool { target.kind == .podcast }


    private var isLiked: Bool { target.browseId == "VLLM" }
    private var title: String { page?.header?.title.isEmpty == false ? (page?.header?.title ?? "") : (target.title ?? "") }

    private var contextPlaylist: String? {
        if target.browseId.hasPrefix("VL") { return String(target.browseId.dropFirst(2)) }
        // A podcast ("MPSP" + the playlist of its episodes).
        if target.browseId.hasPrefix("MPSP") { return String(target.browseId.dropFirst(4)) }
        return playlistId(inEndpoint: page?.header?.play) ?? tracks.first?.playlistId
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
                        .onAppear {
                            guard !headerShown else { return }
                            withAnimation(.smooth(duration: 0.7).delay(0.05)) { headerShown = true }
                        }
                    if tracks.isEmpty {
                        EmptyStateView(systemImage: "music.note.list", title: M.t("Burada henüz şarkı yok", "No songs here yet"))
                    } else {
                        TrackList(items: tracks, numbered: isAlbum, showArtwork: !isAlbum, showAlbum: !isAlbum,
                                  context: contextPlaylist, onReachEnd: { loadMore() }, summary: trackIndex.columns)
                            .padding(.horizontal, d.pad)
                            .environment(\.playlistEdit, editContext)
                            .environment(\.ownerHidden, ownerHidden)
                        if loadingMore {
                            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding()
                                .transition(.softReveal)
                        } else if let prompt = cursor.prompt {
                            Button(prompt == .retry ? M.t("Yeniden Dene", "Retry") : M.t("Daha Fazla Göster", "Show More")) {
                                loadMore(manual: true)
                            }
                            .frame(maxWidth: .infinity).padding()
                            .transition(.softReveal)
                        }
                        footer
                    }
                    VStack(alignment: .leading, spacing: d.sectionGap) {
                        ForEach(extraSections) { ShelfView(section: $0) }
                    }
                    .padding(.top, d.v(24, 36))
                } else if let error {
                    ErrorView(message: error) { retry += 1 }
                } else {
                    PageSkeleton(layout: .collection(album: isAlbum))
                }
            }
            .padding(.bottom, 24)
        }
        .navigationTitle(title)
        .pageChrome()
        .pageLoad(PageCache.page(target), retry: retry, revision: app.engine.playlistRevision, load: load)
        .onChange(of: AppActivity.shared.isVisible) { _, visible in
            if !visible { reads.cancel() }
        }
        .onDisappear { reads.cancel() }
    }

    // MARK: Editing (playlists the account owns, and Beğenilen Müzikler)

    private var ownedPlaylistId: String? {
        guard page?.header?.editable == true else { return nil }
        return page?.header?.playlistId ?? (target.browseId.hasPrefix("VL") ? String(target.browseId.dropFirst(2)) : nil)
    }

    /// An album or single of a disliked artist: its songs may not name them.
    private var ownerHidden: Bool {
        isAlbum && page?.header?.artists.contains { app.engine.hiddenContent.isHidden($0.id) } == true
    }

    private var editContext: PlaylistEditContext? {
        if isLiked {
            return PlaylistEditContext(title: title, canMove: false, removeLabel: M.t("Beğenilenlerden Kaldır", "Remove from Liked Music"),
                                       remove: { item in
                                           guard let v = item.videoId else { return }
                                           app.engine.rate(videoId: v, status: .indifferent) {
                                               withAnimation(.soft) { tracks.removeAll { $0.id == item.id } }
                                               trackIndex.rebuild(tracks)
                                           }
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
        trackIndex.rebuild(tracks)
        app.engine.accountTask.start { account in
            do {
                try await app.engine.removeFromPlaylist(pl, videoId: v, setVideoId: set)
            } catch {
                guard account.isCurrent else { return }
                withAnimation { tracks.insert(item, at: min(i, tracks.count)) }
                trackIndex.rebuild(tracks)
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
        trackIndex.rebuild(tracks)
        app.engine.accountTask.start { account in
            do {
                try await app.engine.movePlaylistItem(pl, setVideoId: set, before: before)
            } catch {
                guard account.isCurrent, tracks.indices.contains(i), tracks.indices.contains(j),
                      tracks[j].setVideoId == set else { return }
                withAnimation { tracks.swapAt(i, j) }
                trackIndex.rebuild(tracks)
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
                    CollectionPlayButton(index: trackIndex) { playAll() }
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
                        .accessibilityAddTraits(kept ? .isSelected : [])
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
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint(M.t("Hata mesajını kapat", "Dismiss error"))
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
        app.engine.accountTask.start { account in
            let ok = await app.engine.setInLibrary(item, on)
            guard account.isCurrent else { return }
            saving = false
            if !ok {
                withAnimation(.soft) { savedChoice = !on }
                actionError = on ? M.t("Kitaplığa eklenemedi. Yeniden dene.", "Couldn't add to your Library. Try again.")
                                 : M.t("Kitaplıktan kaldırılamadı. Yeniden dene.", "Couldn't remove from your Library. Try again.")
            }
        }
    }

    // MARK: Actions

    private func playAll(shuffle: Bool = false) {
        if let ep = page?.header?.play {
            app.engine.play(endpoint: ep, shuffle: shuffle)
        } else if let first = tracks.first {
            app.play(first, context: contextPlaylist, shuffle: shuffle)
        }
    }

    private func shufflePlay() {
        if let ep = page?.header?.shuffle {
            app.engine.play(endpoint: ep, shuffle: true)
        } else if let pl = contextPlaylist, !isMix {
            app.engine.play(endpoint: watchPlaylistEndpoint(pl), shuffle: true)
        } else {
            playAll(shuffle: true)
        }
    }

    // MARK: Loading

    /// Shows the page kept in memory at once and fetches it again only when it is no
    /// longer current (`force`: in any case, e.g. after the playlist was edited).
    private func load(force: Bool) async {
        let account = app.engine.accountTask
        guard account.isCurrent else { return }
        error = nil
        if page == nil, let kept = app.keptPage(for: target) { apply(kept) }
        defer {
            if account.isCurrent, AppActivity.shared.isVisible {
                if resumeMore {
                    resumeMore = false
                    loadMore(manual: true)
                }
                if resumeDetails {
                    resumeDetails = false
                    fillDetails(from: 0)
                }
            }
        }
        if !force, page != nil, PageCache.shared.isFresh(PageCache.page(target)) { return }
        do {
            let p = try await app.page(for: target, force: force)
            guard account.isCurrent, AppActivity.shared.isVisible else { return }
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
            if account.isCurrent, page == nil { self.error = error.localizedDescription }
        }
    }

    private func apply(_ p: BrowsePage) {
        reads.cancel()
        resumeMore = false
        resumeDetails = false
        let main = p.sections.first { $0.layout == .list && $0.hasTracks }
        trackSectionID = main?.id
        var initial = (main?.items ?? []).filter(\.isTrack)
        details.apply(to: &initial, artists: isAlbum ? p.header?.artists ?? [] : [])
        tracks = initial
        trackIndex.rebuild(tracks)
        cursor = CollectionCursor(main?.continuation)
        page = p
        // The page's own rows were looked up with it (bridge browse): only later rows are asked.
        details.askedAlbums = Set(tracks.filter { $0.album == nil }.compactMap(\.videoId))
        fillDetails(from: 0)
    }

    private func fillDetails(from start: Int) {
        fillAlbums(from: start)
        fillLengths(from: start)
        fillPlays(from: start)
    }

    /// Music videos further down a playlist come without an album (the page's first ones get
    /// theirs with it): from the list's play queue, once per video.
    private func fillAlbums(from start: Int) {
        guard !isAlbum, !isMix, !isPodcast, let list = contextPlaylist, list != "LM", list != "SE" else { return }
        let missing = CollectionTrackIndex.missing(in: tracks[start...], excluding: details.askedAlbums) { $0.album == nil }
        guard !missing.isEmpty else { return }
        details.askedAlbums.formUnion(missing)
        reads.start(app.engine.accountTask, undo: {
            details.askedAlbums.subtract(missing)
            resumeDetails = true
        }) { account in
            let found = await app.engine.albumsFor(playlistId: list, videoIds: missing)
            guard account.isCurrent, !found.isEmpty else { return }
            details.foundAlbums.merge(found) { old, _ in old }
            withAnimation(.soft) {
                trackIndex.apply(found, to: &tracks) { row, value in
                    if row.album == nil { row.album = value }
                }
            }
        }
    }

    /// Play counts the page left out (playlists), from the same list on YouTube. Asked once
    /// per song; what is found stays for reloads.
    private func fillPlays(from start: Int) {
        guard !isMix, !isPodcast, let list = contextPlaylist, list != "LM", list != "SE" else { return }
        let missing = CollectionTrackIndex.missing(in: tracks[start...], excluding: details.askedPlays) { $0.plays == nil }
        guard !missing.isEmpty else { return }
        details.askedPlays.formUnion(missing)
        reads.start(app.engine.accountTask, undo: {
            details.askedPlays.subtract(missing)
            resumeDetails = true
        }) { account in
            var found = await app.engine.playCounts(playlistId: list, videoIds: missing,
                                                    albumId: isAlbum ? target.browseId : nil)
            guard account.isCurrent else { return }
            let why = found.removeValue(forKey: "_why")
            EngineLog.write("Dinlenme sayıları: \(missing.count) istendi, \(found.count) bulundu"
                            + (why.map { " — \($0)" } ?? ""))
            guard !found.isEmpty else { return }
            details.foundPlays.merge(found) { old, _ in old }
            withAnimation(.soft) {
                trackIndex.apply(found, to: &tracks) { row, value in
                    if row.plays == nil { row.plays = value }
                }
            }
        }
    }

    /// Episodes come without their lengths: the list's play queue has them. Asked once per
    /// episode; what is found stays for reloads.
    private func fillLengths(from start: Int) {
        guard !isMix, let list = contextPlaylist else { return }
        let missing = CollectionTrackIndex.missing(in: tracks[start...], excluding: details.askedLengths) { $0.duration?.isEmpty != false }
        guard !missing.isEmpty else { return }
        details.askedLengths.formUnion(missing)
        reads.start(app.engine.accountTask, undo: {
            details.askedLengths.subtract(missing)
            resumeDetails = true
        }) { account in
            let found = await app.engine.lengths(playlistId: list, videoIds: missing)
            guard account.isCurrent, !found.isEmpty else { return }
            details.foundLengths.merge(found) { old, _ in old }
            withAnimation(.soft) {
                trackIndex.apply(found, to: &tracks) { row, value in
                    if row.duration?.isEmpty != false { row.duration = value }
                }
            }
        }
    }

    private func loadMore(manual: Bool = false) {
        guard let token = cursor.request(manual: manual), !loadingMore else { return }
        guard AppActivity.shared.isVisible else { resumeMore = true; return }
        withAnimation(.soft) { loadingMore = true }
        reads.start(app.engine.accountTask, undo: {
            loadingMore = false
            resumeMore = cursor.token == token
        }) { account in
            defer { if account.isCurrent { withAnimation(.soft) { loadingMore = false } } }
            guard cursor.token == token else { return }
            do {
                let response = try await app.engine.more(token)
                guard account.isCurrent, cursor.token == token else { return }
                let start = tracks.count
                var batch = response.items
                details.apply(to: &batch, artists: isAlbum ? page?.header?.artists ?? [] : [])
                trackIndex.append(batch, to: &tracks)
                cursor.advance(to: response.continuation, added: tracks.count - start)
                if tracks.count > start { fillDetails(from: start) }
            } catch {
                guard account.isCurrent, cursor.token == token else { return }
                cursor.failed()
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
                        Text(label.uppercased(with: M.language.locale))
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
