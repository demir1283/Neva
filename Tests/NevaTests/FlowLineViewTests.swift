import AppKit
import QuartzCore
import XCTest
@testable import Neva

@MainActor
final class FlowLineViewTests: XCTestCase {
    private func fixture() throws -> (FlowLineView, CALayer) {
        _ = NSApplication.shared
        let view = FlowLineView(frame: CGRect(x: 0, y: 0, width: 600, height: 2.5))
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        return (view, try XCTUnwrap(view.layer?.sublayers?.last))
    }

    private func resize(_ view: FlowLineView, width: CGFloat, height: CGFloat) {
        view.setFrameSize(CGSize(width: width, height: height))
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
    }

    func testHoverAndRoundingKeepHorizontalAnimation() throws {
        let (view, fill) = try fixture()
        let motion = FlowLineView.Motion(fraction: 0.25, at: Date(), rate: 1.0 / 240)
        view.configure(motion, track: .gray, fill: .white, rounded: true)
        let animation = try XCTUnwrap(fill.animation(forKey: "flow")?.copy() as? CABasicAnimation)
        // Tag a copy so a restart is detectable even within one transaction.
        animation.setValue("original", forKey: "testMarker")
        fill.add(animation, forKey: "flow")
        for height: CGFloat in [2.5, 2.5, 3, 4, 5, 5, 2.5] {
            resize(view, width: 600, height: height)
            XCTAssertEqual(fill.bounds.height, height)
            XCTAssertEqual(fill.cornerRadius, height / 2)
            XCTAssertEqual(fill.position.y, height / 2)
        }
        view.configure(motion, track: .gray, fill: .blue, rounded: false)
        XCTAssertEqual(fill.cornerRadius, 0)
        XCTAssertEqual(fill.animation(forKey: "flow")?.value(forKey: "testMarker") as? String, "original")
    }

    func testPauseScrubAndResume() throws {
        let (view, fill) = try fixture()
        view.configure(.init(fraction: 0, at: Date(), rate: 1.0 / 240), track: .gray, fill: .white, rounded: true)
        for fraction in [0.45, 0.8, 0.1, 0, 1] {
            view.configure(.init(fraction: fraction, at: .distantPast, rate: 0), track: .gray, fill: .white, rounded: true)
            XCTAssertNil(fill.animation(forKey: "flow"))
            XCTAssertEqual(fill.bounds.width, 600 * fraction)
        }
        view.configure(.init(fraction: 0.45, at: Date(), rate: 1.0 / 240), track: .gray, fill: .white, rounded: true)
        let resumed = try XCTUnwrap(fill.animation(forKey: "flow"))
        XCTAssertTrue(abs(resumed.duration - 132) < 1)
    }

    func testResizeUsesElapsedTimeAndRecoversFromZeroWidth() throws {
        let (view, fill) = try fixture()
        let motion = FlowLineView.Motion(fraction: 0.1, at: Date().addingTimeInterval(-12), rate: 1.0 / 240)
        view.configure(motion, track: .gray, fill: .white, rounded: true)
        resize(view, width: 0, height: 5)
        XCTAssertNil(fill.animation(forKey: "flow"))
        resize(view, width: 500, height: 5)
        let flow = try XCTUnwrap(fill.animation(forKey: "flow") as? CABasicAnimation)
        XCTAssertEqual(flow.toValue as? Double, 500)
        XCTAssertTrue(abs(flow.duration - 204) < 1)
    }

    func testShowcaseStopsFinishesAndStartsAgain() throws {
        let (view, fill) = try fixture()
        func show(_ age: Double) {
            view.configure(.init(fraction: 0, at: Date().addingTimeInterval(-age), rate: 1.0 / 8),
                           track: .gray, fill: .white, rounded: false)
        }
        show(2)
        let first = try XCTUnwrap(fill.animation(forKey: "flow"))
        XCTAssertTrue(abs(first.duration - 6) < 1)
        XCTAssertEqual(fill.cornerRadius, 0)
        show(9)
        XCTAssertNil(fill.animation(forKey: "flow"))
        XCTAssertEqual(fill.bounds.width, 600)
        view.configure(.init(fraction: 0, at: .distantPast, rate: 0), track: .gray, fill: .white, rounded: false)
        XCTAssertEqual(fill.bounds.width, 0)
        show(0)
        XCTAssertNotNil(fill.animation(forKey: "flow"))
    }
}
