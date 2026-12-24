import SwiftUI

/// Only the modifier observes every listen. A stale page wakes HomeView.
private struct HomeListenObserver: ViewModifier {
    @Environment(AppModel.self) private var app
    let heard: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: app.engine.listenCount) { _, _ in heard() }
    }
}

private final class HomeFetch {
    var id: UUID?
    /// The page (its key) that was built to the end; until then a new build shows its steps.
    var whole: String?
}

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.density) private var d
    @ViewState private var content = HomePageState(session: 0)
    @ViewState var chip: FilterChip? = nil

    private var currentContent: HomePageState? {
        content.current(session: app.engine.sessionID)
    }

    private var cacheKey: String { PageCache.home(chip) }

    @ViewState private var listenRefresh = 0
    @ViewState private var fetchState = HomeFetch()

    private var taskKey: HomeLoadKey? {
        HomeLoadKey(session: app.engine.sessionID, chip: chip, refresh: app.refreshToken, listens: listenRefresh,
                    visible: AppActivity.shared.isVisible, atHome: app.section == .home && app.path.isEmpty)
    }

    private func accepts(_ request: HomeLoadKey) -> Bool {
        !Task.isCancelled && taskKey == request
    }

    /// What shows: the page built here, or the one kept in memory from before (at once,
    /// without the loading preview).
    private var shown: HomeSnapshot? {
        if let currentContent, currentContent.pageKey == cacheKey, let page = currentContent.page { return page }
        guard app.engine.sessionID > 0 else { return nil }
        return PageCache.shared.value(cacheKey, as: BrowsePage.self).map(HomeSnapshot.init)
    }

    private var shownChips: [FilterChip] {
        if let chips = currentContent?.chips, !chips.isEmpty { return chips }
        guard app.engine.sessionID > 0 else { return [] }
        return PageCache.shared.value(PageCache.home(nil), as: BrowsePage.self)?.chips ?? []
    }

    var body: some View {
        let request = taskKey
        let current = shown
        let rows = current?.visibleRows(hidden: app.hiddenKeys) ?? []
        let chipList = shownChips
        ScrollView {
            // Not lazy: a lazy stack builds a row in the middle of the scroll that reaches it,
            // and that costs frames. Each row here is built beforehand, when nothing moves,
            // and has its covers only while it is near the window (HomeRowSlot).
            VStack(alignment: .leading, spacing: d.sectionGap) {
                if !chipList.isEmpty {
                    FilterChips(chips: chipList, selected: chip) { chip = $0 }
                }
                if let current {
                    if !app.engine.loggedIn && chip == nil {
                        SignInBanner()
                    }
                    ForEach(Array(rows.enumerated()), id: \.element.id) { place, row in
                        HomeRowSlot(row: row, place: place)
                    }
                    if current.isEmpty {
                        EmptyStateView(systemImage: "music.note", title: M.t("Bu kategoride içerik bulunamadı", "Nothing found in this category"))
                    }
                } else if let error = currentContent?.error {
                    // Through the page task (not a loose Task that would outlive the page).
                    ErrorView(message: error) { app.refresh() }
                } else {
                    // Category chips load shelves of covers; the home page also starts with
                    // quick picks (and its chips, the first time).
                    PageSkeleton(layout: chip != nil ? .shelves : .home(chips: chipList.isEmpty))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, d.pageTop)
        }
        .navigationTitle(chip?.title ?? M.t("Ana Sayfa", "Home"))
        .onChange(of: app.homeResetToken) { _, _ in
            if chip != nil { chip = nil }
        }
        .pageChrome()
        .modifier(HomeListenObserver {
            guard taskKey != nil, fetchState.id == nil, !PageCache.shared.isFresh(cacheKey) else { return }
            listenRefresh += 1
        })
        .task(id: request) {
            guard let request, accepts(request), app.engine.accountTask.isCurrent else { return }
            await AccountTask.$origin.withValue(app.engine.accountEpoch) { await load(request) }
        }
    }

    /// Shows what is kept at once, fetches again only when it is no longer current (see
    /// PageCache), and while the page stays on screen checks again when it expires.
    private func load(_ request: HomeLoadKey) async {
        // Before the account is ready nothing loads (the preview shows): loading earlier
        // fetched YouTube Music's own home as if signed out, showed it for a moment, then
        // built the real page again once the account was known.
        guard accepts(request) else { return }
        let key = cacheKey
        let cache = PageCache.shared
        cache.visit(key)
        if currentContent == nil {
            content = HomePageState(session: request.session)
        } else if content.error != nil {
            content.error = nil
        }
        if content.pageKey != key, let kept = cache.value(key, as: BrowsePage.self) {
            show(kept, key)
        }
        while accepts(request) {
            if !(content.pageKey == key && cache.isFresh(key)) {
                // Diagnostics (rare: at most every few minutes): why the page is fetched.
                EngineLog.write("Ana sayfa alınıyor: \(key) — \(content.pageKey == key ? "yenileme" : "ilk kez")")
                guard await fetch(key, request) else { return }
            }
            // Only while someone can see it; hidden, the task stops (taskKey) and runs again
            // when the app is back.
            guard accepts(request), let until = cache.expiry(key) else { return }
            let wait = max(5, until.timeIntervalSinceNow)
            do { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) } catch { return }
        }
    }

    /// Builds the page and keeps it. A page already on screen changes only where its rows
    /// changed, with a short fade. The first time (nothing on screen yet) the page shows as
    /// soon as its first rows are in, and fills in as the rest come (PersonalHome.build).
    private func fetch(_ key: String, _ request: HomeLoadKey) async -> Bool {
        let first = content.page == nil || content.pageKey != key
        let id = UUID()
        let state = fetchState
        state.id = id
        defer { if state.id == id { state.id = nil } }
        do {
            let showPartial: @MainActor (BrowsePage) -> Void = { partial in
                // Only onto an empty page, and only for this load: a newer one (account
                // changed, chip picked) has taken over otherwise.
                guard accepts(request), state.id == id else { return }
                // Over an earlier build's steps: only what isn't less than they show.
                if !first, partial.sections.count < content.page?.rowCount ?? 0 { return }
                show(partial, key)
                // Shown at once if the page is left and opened again meanwhile; not current,
                // so it is built again then.
                PageCache.shared.store(partial, for: key, lifetime: 0)
            }
            let built = try await build(request, onPartial: first || state.whole != key ? showPartial : nil)
            // A newer load (account changed, chip picked) has taken over.
            guard accepts(request), state.id == id else { return false }
            PageCache.shared.store(built, for: key, lifetime: PageCache.Lifetime.home)
            state.whole = key
            show(built, key)
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard accepts(request), state.id == id else { return false }
            if first && shown == nil { content.error = error.localizedDescription }
            return false
        }
    }

    /// Puts `built` on screen. Over a page of the same key (an earlier build, or this
    /// build's first rows) only if its rows differ, and those fade over.
    private func show(_ built: BrowsePage, _ key: String) {
        if chip == nil && content.chips != built.chips { content.chips = built.chips }
        let next = HomeSnapshot(built)
        if content.pageKey != key || content.page == nil {
            content.page = next
            if content.pageKey != key { content.pageKey = key }
        } else if let old = content.page, !old.sameContent(as: next) {
            withAnimation(.easeInOut(duration: 0.35)) { content.page = next }
        }
    }

    private func build(_ request: HomeLoadKey, onPartial: (@MainActor (BrowsePage) -> Void)?) async throws -> BrowsePage {
        guard let c = chip else {
            // Signed in: the app's own home (YouTube's music feed + YouTube Music's history +
            // YouTube Music's official playlists), shown in steps. Signed out: YouTube
            // Music's home.
            if app.engine.loggedIn {
                return try await PersonalHome.build(app.engine, hidden: app.hiddenKeys, onPartial: onPartial)
            }
            return try await app.engine.home(params: nil)
        }
        // Mood chips (Enerjik, Rahatlama, Antrenman…) map to YouTube Music's own mood
        // pages, which hold the real playlists for that mood.
        // Either way only what fits the category is shown: official playlists and
        // songs, not "Yeniden dinleyin" / "Sizin için derlenenler" / community lists.
        let target = await categoryTarget(for: c)
        guard accepts(request) else { throw CancellationError() }
        if let target {
            return HomeContentRules.categoryPage(try await app.page(for: target))
        }
        return HomeContentRules.categoryPage(try await app.engine.home(params: c.params, browseId: c.browseId))
    }

    private func categoryTarget(for chip: FilterChip) async -> BrowseTarget? {
        let tr = Locale(identifier: "tr_TR")
        let name = chip.title.lowercased(with: tr)
        if name.contains("podcast") {
            return BrowseTarget(browseId: "FEmusic_podcasts", params: nil, kind: .browse, title: chip.title)
        }
        guard let moods = try? await app.page(for: BrowseTarget(browseId: "FEmusic_moods_and_genres", params: nil,
                                                                kind: .browse, title: nil)) else { return nil }
        let categories = moods.sections.flatMap(\.items).filter { $0.browseId != nil }
        func key(_ s: String) -> String { String(s.lowercased(with: tr).filter { $0.isLetter }.prefix(5)) }
        let k = key(chip.title)
        guard k.count >= 3 else { return nil }
        let match = categories.first { $0.title.lowercased(with: tr) == name }
            ?? categories.first { key($0.title) == k }
            ?? categories.first { $0.title.lowercased(with: tr).hasPrefix(String(name.prefix(4))) }
        guard let m = match, let id = m.browseId else { return nil }
        return BrowseTarget(browseId: id, params: m.params, kind: .category, title: chip.title)
    }
}

/// One row's place on the home page. The first ones are built with the page; the others one
/// after another while nothing scrolls, or at once when they come near the window. A row
/// that got other items changes in the same way, so a refresh doesn't rebuild the whole
/// page in one go.
private struct HomeRowSlot: View {
    let row: HomeSnapshot.Row
    let place: Int
    @ViewState private var built: HomeSnapshot.Row? = nil
    /// nil until it is laid out.
    @ViewState private var nearWindow: Bool? = nil
    @ViewState private var farAway = false
    /// The same, for the covers in the row.
    @ViewState private var nearness = RowNearness()
    private var near: Bool { nearWindow ?? (place < Self.atOnce) }
    @Environment(\.density) private var d

    /// Rows that fill the window at first.
    private static let atOnce = 4
    /// How far beyond the window a row counts as near.
    nonisolated private static let margin: CGFloat = 900

    private struct Turn: Equatable {
        let key: String
        let near: Bool
    }

    /// The row as it is now while its content is the built one (an item just hidden leaves at
    /// once), else what was built before.
    private var shown: HomeSnapshot.Row? {
        guard let built else { return place < Self.atOnce ? row : nil }
        return built.key == row.key ? row : built
    }

    var body: some View {
        Group {
            if let shown {
                // A row refreshed with other items fades over; the rest stay put. The
                // showcase takes other picks in itself (PickShowcase).
                BuiltRow(row: shown, nearness: nearness)
                    .equatable()
                    .fadeSwap(shown.shelf.layout == .picks ? "picks" : shown.key, id: shown.id)
            } else {
                Color.clear.frame(height: height)
            }
        }
        // The pointer isn't looked for in rows far away (it is, on every scroll event).
        .allowsHitTesting(near)
        .onGeometryChange(for: Bool.self) { proxy in
            guard let window = proxy.bounds(of: .scrollView) else { return true }
            return window.insetBy(dx: 0, dy: -Self.margin).intersects(CGRect(origin: .zero, size: proxy.size))
        } action: { value in
            // Coming near counts at once. Going away waits for a pause: letting go of a row's
            // covers in the middle of a scroll costs a frame and gains nothing.
            farAway = !value
            if value || nearWindow == nil { turn(near: value) }
        }
        .task(id: farAway) {
            guard farAway, nearWindow == true else { return }
            await RowTurns.next()
            guard !Task.isCancelled else { return }
            turn(near: false)
        }
        .task(id: Turn(key: row.key, near: near)) {
            guard built?.key != row.key else { return }
            // A row that only gets other items waits for a pause too, even on screen.
            if built != nil || (!near && place >= Self.atOnce) {
                await RowTurns.next()
                guard !Task.isCancelled else { return }
            }
            if near, built != nil {
                withAnimation(.easeInOut(duration: 0.35)) { built = row }
            } else {
                built = row
            }
        }
    }

    private func turn(near value: Bool) {
        guard nearWindow != value else { return }
        nearWindow = value
        nearness.near = value
    }

    /// About as high as it will be, so the page's length hardly changes as rows are built.
    private var height: CGFloat {
        let title: CGFloat = 38
        let shelf = row.shelf
        if shelf.layout == .list && shelf.hasTracks {
            return title + CGFloat(min(4, shelf.items.count)) * d.songRow
        }
        return title + (shelf.items.contains { $0.wide } ? d.cardMixed : d.card) + d.v(44, 50)
    }
}

/// A row's content, made again only when that content changes: coming near the window or
/// leaving it touches the row's covers alone.
private struct BuiltRow: View, Equatable {
    let row: HomeSnapshot.Row
    /// The slot's, the same for as long as the row is there.
    let nearness: RowNearness

    nonisolated static func == (a: BuiltRow, b: BuiltRow) -> Bool {
        a.row.id == b.row.id && a.row.key == b.row.key
            && a.row.shelf.continuation == b.row.shelf.continuation
            && a.row.shelf.items == b.row.shelf.items
    }

    var body: some View {
        ShelfView(section: row.shelf, alreadyFiltered: row.shelf.layout != .nav)
            .environment(\.rowNearness, nearness)
    }
}

/// Lets the home page's rows be built one at a time, between scrolls.
@MainActor
private enum RowTurns {
    private static var last: Task<Void, Never>?

    static func next() async {
        let before = last
        let mine = Task { @MainActor in
            await before?.value
            while ScrollActivity.isScrolling { try? await Task.sleep(nanoseconds: 100_000_000) }
            // Room for a few frames between two rows.
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        last = mine
        await mine.value
    }
}

struct SignInBanner: View {
    @Environment(AppModel.self) private var app
    @Environment(\.density) private var d

    var body: some View {
        HStack(spacing: 14) {
            AppGlyph(size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(M.t("YouTube Music hesabınla oturum aç", "Sign in with your YouTube Music account"))
                    .font(.system(size: 15, weight: .semibold))
                Text(M.t("Kişisel önerilerin, kitaplığın ve Premium ses kalitesi için.", "For your recommendations, your library and Premium audio quality."))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            CapsuleButton(title: M.t("Oturum Aç", "Sign In"), systemImage: "person.crop.circle", prominent: true) {
                app.engine.showLogin()
            }
        }
        .padding(d.v(12, 16))
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
        .padding(.horizontal, d.pad)
    }
}
