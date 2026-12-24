import SwiftUI

/// A hidden window has no active read. Only an explicit action supersedes
/// a pending read. An expired page can join another caller's refresh.
struct PageLoadKey: Equatable {
    let session: Int
    let page: String
    let refresh, retry, revision: Int

    init?(session: Int, visible: Bool, page: String, refresh: Int, retry: Int, revision: Int = 0) {
        guard visible, session > 0 else { return nil }
        self.session = session
        self.page = page
        self.refresh = refresh
        self.retry = retry
        self.revision = revision
    }

    func forcesRead(after previous: Self?) -> Bool {
        guard let previous, session == previous.session, page == previous.page else { return false }
        return refresh != previous.refresh || retry != previous.retry || revision != previous.revision
    }
}

@MainActor
private struct PageLoad: ViewModifier {
    @Environment(AppModel.self) private var app
    @ViewState private var previous: PageLoadKey? = nil
    let page: String
    let retry, revision: Int
    let load: @MainActor (Bool) async -> Void

    func body(content: Content) -> some View {
        let key = PageLoadKey(session: app.engine.sessionID, visible: AppActivity.shared.isVisible,
                              page: page, refresh: app.refreshToken, retry: retry, revision: revision)
        return content.task(id: key) {
            guard let key, !Task.isCancelled, AppActivity.shared.isVisible,
                  key.session == app.engine.sessionID else { return }
            PageCache.shared.visit(key.page)
            let force = key.forcesRead(after: previous)
            if previous != key { previous = key }
            await AccountTask.$origin.withValue(app.engine.accountEpoch) { await load(force) }
        }
    }
}

/// Only supplementary reads belong here. Edits and playback outlive navigation.
@MainActor
final class PageReadTasks {
    private var running: [UUID: (task: Task<Void, Never>, undo: () -> Void)] = [:]

    func start(_ account: AccountTask, undo: @escaping () -> Void,
               work: @escaping @MainActor (AccountTask) async -> Void) {
        let id = UUID()
        let task = account.start { [weak self] current in
            defer { self?.running[id] = nil }
            await work(current)
        }
        running[id] = (task, undo)
    }

    func cancel() {
        let jobs = running
        running.removeAll()
        for job in jobs.values {
            job.task.cancel()
            job.undo()
        }
    }
}

extension View {
    @MainActor
    func pageLoad(_ page: String, retry: Int, revision: Int = 0,
                  load: @escaping @MainActor (Bool) async -> Void) -> some View {
        modifier(PageLoad(page: page, retry: retry, revision: revision, load: load))
    }
}
