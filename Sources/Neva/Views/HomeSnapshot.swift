import Foundation

/// A normal refresh may keep showing the previous page. Another session doesn't.
struct HomePageState {
    let session: Int
    var page: HomeSnapshot?
    var pageKey: String?
    var chips: [FilterChip] = []
    var error: String?

    func current(session: Int) -> Self? {
        guard session > 0, self.session == session else { return nil }
        return self
    }
}

/// One published home page. Keys describe unfiltered content so hiding an item
/// does not replace the identity of the entire shelf.
@MainActor
final class HomeSnapshot {
    struct Row: Identifiable {
        let shelf: Shelf
        let key: String
        var id: String { shelf.id }
    }

    private let page: BrowsePage
    private let rows: [Row]
    private var filtered: (hidden: Set<String>, rows: [Row])?

    init(_ page: BrowsePage) {
        self.page = page
        rows = page.sections.map { Row(shelf: $0, key: $0.contentKey) }
    }

    var isEmpty: Bool { rows.isEmpty }
    var rowCount: Int { rows.count }

    func sameContent(as other: HomeSnapshot) -> Bool {
        page.sameMetadata(as: other.page) && rows.elementsEqual(other.rows) { $0.key == $1.key }
    }

    /// Keep only the last filter result. Navigation shelves retain ShelfView's
    /// own filtering and empty-row handling.
    func visibleRows(hidden: Set<String>) -> [Row] {
        guard !hidden.isEmpty else {
            filtered = nil
            return rows
        }
        if let filtered, filtered.hidden == hidden { return filtered.rows }
        let visible = rows.compactMap { row -> Row? in
            guard row.shelf.layout != .nav else { return row }
            let items = row.shelf.items
            guard !items.isEmpty else { return nil }
            guard let first = items.firstIndex(where: { hidden.hides($0) }) else {
                return row
            }
            var shelf = row.shelf
            shelf.items = Array(items.prefix(first))
            for item in items.dropFirst(first + 1) where !hidden.hides(item) {
                shelf.items.append(item)
            }
            return shelf.items.isEmpty ? nil : Row(shelf: shelf, key: row.key)
        }
        filtered = (hidden, visible)
        return visible
    }
}
