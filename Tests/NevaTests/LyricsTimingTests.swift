import SwiftUI
import XCTest
@testable import Neva

final class LyricsTimingTests: XCTestCase {
    private let lines = [LyricLine(time: 1, text: "A"), LyricLine(time: 4, text: "B"),
                         LyricLine(time: 7, text: "C")]

    @MainActor
    func testEqualityIncludesMiddleTextAndSeekTime() {
        func view(_ rows: [LyricLine]) -> SyncedLyricsLines {
            SyncedLyricsLines(lines: rows, current: 0, fontSize: 21, seek: { _ in })
        }
        let original = view(lines)
        XCTAssertEqual(original, view(lines))
        var changed = lines
        changed[1] = LyricLine(time: 4, text: "D")
        XCTAssertNotEqual(original, view(changed))
        changed[1] = LyricLine(time: 5, text: "B")
        XCTAssertNotEqual(original, view(changed))
    }

    func testHighlightAndScrollFollowForwardAndBackwardSeeks() {
        XCTAssertEqual(LyricsTiming(lines: lines).marks, [0.75, 3.75, 6.75])
        for (position, expected) in [(0.0, -1), (0.75, 0), (3.749, 0), (3.75, 1),
                                     (7.0, 2), (1.0, 0), (0.0, -1)] {
            let current = LyricsTiming.current(in: lines, at: position)
            XCTAssertEqual(current, expected)
            XCTAssertEqual(LyricsTiming.scrollTarget(current), max(expected, 0))
        }
        XCTAssertEqual(lines[1].time, 4)
    }

    func testUntimedRowsKeepTheirPlaceAndDoNotTakeFocus() {
        let entries = [SetlistEntry(t: 0, title: "A"), SetlistEntry(t: -1, title: "B"),
                       SetlistEntry(t: 90, title: "C")]
        XCTAssertEqual(LyricsTiming(entries: entries).marks, [-0.25, 89.75])
        XCTAssertEqual(LyricsTiming.current(in: entries, at: 89.74), 0)
        XCTAssertEqual(LyricsTiming.current(in: entries, at: 89.75), 2)
        XCTAssertTrue(LyricsTiming(entries: [entries[1]]).marks.isEmpty)
        XCTAssertEqual(LyricsTiming.current(in: [entries[1]], at: 100), -1)
    }

    func testScheduleResumesAfterSeekAndStopsWhenPaused() {
        let base = Date(timeIntervalSinceReferenceDate: 500)
        let timing = LyricsTiming(lines: lines)
        for running in [true, false] {
            let schedule = PlaybackSchedule(position: 4, date: base, running: running, marks: timing.marks)
            let dates = schedule.entries(from: base, mode: .normal)
            XCTAssertEqual(dates.next(), base)
            if running {
                XCTAssertEqual(dates.next(), base.addingTimeInterval(2.77))
            }
            XCTAssertNil(dates.next())
        }
    }
}
