import SwiftUI

/// The "Yeni Çıkanlar" page (built by `NewReleases`). Kept in memory for 15 minutes like
/// other pages: going back shows it at once, ⌘R builds it again.
struct NewReleasesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.density) private var d
    @ViewState var page: BrowsePage? = nil
    @ViewState private var loadedEpoch: Int? = nil
    @ViewState private var retry = 0
    @ViewState var error: String? = nil

    private static var key: String { PageCache.page(SidebarItem.newReleases.browseTarget!) }

    private var shown: BrowsePage? {
        if loadedEpoch == app.engine.accountEpoch, let page { return page }
        return PageCache.shared.value(Self.key, as: BrowsePage.self)
    }

    var body: some View {
        let current = shown
        ScrollView {
            LazyVStack(alignment: .leading, spacing: d.sectionGap) {
                if let current {
                    ForEach(current.sections) { s in
                        ShelfView(section: s).fadeSwap(s.contentKey, id: s.id)
                    }
                    if current.sections.isEmpty {
                        EmptyStateView(systemImage: "sparkles", title: M.t("Yeni çıkan bulunamadı", "No new releases found"),
                                       message: M.t("Biraz sonra yeniden dene.", "Try again in a little while."))
                    }
                } else if let error {
                    ErrorView(message: error) { retry += 1 }
                } else {
                    PageSkeleton(layout: .shelves)
                }
            }
            .padding(.vertical, d.pageTop)
        }
        .navigationTitle(M.t("Yeni Çıkanlar", "New Releases"))
        .pageChrome()
        .onChange(of: app.engine.accountEpoch) { _, _ in
            page = nil
            loadedEpoch = nil
            error = nil
        }
        .pageLoad(Self.key, retry: retry, load: load)
    }

    private func load(force: Bool) async {
        let session = app.engine.sessionID
        let epoch = app.engine.accountEpoch
        let cache = PageCache.shared
        if !force, cache.isFresh(Self.key), let kept = cache.value(Self.key, as: BrowsePage.self) {
            page = kept
            loadedEpoch = epoch
            return
        }
        do {
            let built = try await NewReleases.build(app.engine, hidden: app.hiddenKeys)
            guard !Task.isCancelled, epoch == app.engine.accountEpoch, session == app.engine.sessionID else { return }
            cache.store(built, for: Self.key, lifetime: PageCache.Lifetime.page)
            error = nil
            if let old = shown, !old.sameContent(as: built) {
                withAnimation(.easeInOut(duration: 0.35)) {
                    page = built
                    loadedEpoch = epoch
                }
            } else {
                page = built
                loadedEpoch = epoch
            }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled, session == app.engine.sessionID, epoch == app.engine.accountEpoch, shown == nil { self.error = error.localizedDescription }
        }
    }
}
