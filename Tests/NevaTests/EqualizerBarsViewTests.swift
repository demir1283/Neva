import AppKit
import QuartzCore
import XCTest
@testable import Neva

@MainActor
final class EqualizerBarsViewTests: XCTestCase {
    private func makeWindow(width: CGFloat = 420, height: CGFloat = 300) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let root = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        window.contentView = root
        window.orderBack(nil)
        window.layoutIfNeeded()
        return window
    }

    private func makeBars(in parent: NSView, frame: NSRect = NSRect(x: 10, y: 10, width: 15, height: 13)) -> EqualizerBarsView {
        let view = EqualizerBarsView(frame: frame)
        parent.addSubview(view)
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        return view
    }

    func testVisualContractAndDetachedViewDoesNotAnimate() throws {
        _ = NSApplication.shared
        let detached = EqualizerBarsView(frame: NSRect(x: 0, y: 0, width: 15, height: 13))
        detached.layoutSubtreeIfNeeded()
        detached.update(color: .white, moving: true)
        XCTAssertFalse(detached.isEffectivelyVisible)
        XCTAssertFalse(detached.isMoving)
        XCTAssertNil(detached.hitTest(NSPoint(x: 5, y: 5)))
        let bars = try XCTUnwrap(detached.layer?.sublayers)
        XCTAssertEqual(bars.count, 4)
        for bar in bars {
            XCTAssertNil(bar.animation(forKey: "eq"))
            XCTAssertEqual(bar.cornerRadius, 1)
            XCTAssertEqual(bar.bounds.width, 2.5)
            XCTAssertEqual(bar.bounds.height, 13)
        }

        let window = makeWindow(width: 100, height: 100)
        defer { window.orderOut(nil) }
        let content = try XCTUnwrap(window.contentView)
        content.addSubview(detached)
        window.layoutIfNeeded()
        detached.refreshVisibility()
        XCTAssertTrue(detached.isEffectivelyVisible)
        XCTAssertTrue(detached.isMoving)
        let durations = [0.42, 0.57, 0.36, 0.5]
        let lows: [CGFloat] = [0.25, 0.35, 0.2, 0.3]
        for (i, bar) in bars.enumerated() {
            let anim = try XCTUnwrap(bar.animation(forKey: "eq") as? CABasicAnimation)
            XCTAssertEqual(anim.keyPath, "transform.scale.y")
            XCTAssertEqual(anim.duration, durations[i], accuracy: 0.001)
            XCTAssertEqual(anim.fromValue as? CGFloat ?? 0, lows[i], accuracy: 0.001)
            XCTAssertEqual(anim.toValue as? Double ?? 0, 1.0, accuracy: 0.001)
            XCTAssertTrue(anim.autoreverses)
            XCTAssertEqual(anim.repeatCount, .infinity)
            XCTAssertEqual(anim.timeOffset, Double(i) * 0.13, accuracy: 0.001)
        }
    }

    func testHiddenAncestorAndZeroBoundsStopMotion() throws {
        let window = makeWindow(width: 200, height: 200)
        defer { window.orderOut(nil) }
        let content = try XCTUnwrap(window.contentView)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        content.addSubview(container)
        let view = makeBars(in: container)
        view.update(color: .white, moving: true)
        XCTAssertTrue(view.isMoving)

        container.isHidden = true
        view.refreshVisibility()
        XCTAssertFalse(view.isEffectivelyVisible)
        XCTAssertFalse(view.isMoving)

        container.isHidden = false
        view.refreshVisibility()
        XCTAssertTrue(view.isEffectivelyVisible)
        XCTAssertTrue(view.isMoving)

        view.setFrameSize(.zero)
        view.layoutSubtreeIfNeeded()
        XCTAssertFalse(view.isEffectivelyVisible)
        XCTAssertFalse(view.isMoving)
    }

    func testNestedTwoAxisScrollAndOnePointBoundary() throws {
        let window = makeWindow(width: 420, height: 300)
        defer { window.orderOut(nil) }
        let content = try XCTUnwrap(window.contentView)

        let outer = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 300))
        let outerDoc = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 1200))
        outer.documentView = outerDoc
        content.addSubview(outer)

        let inner = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 60))
        let innerDoc = NSView(frame: NSRect(x: 0, y: 0, width: 1600, height: 60))
        inner.documentView = innerDoc
        outerDoc.addSubview(inner)

        let view = makeBars(in: innerDoc, frame: NSRect(x: 20, y: 20, width: 15, height: 13))
        view.update(color: .white, moving: true)
        XCTAssertEqual(view.observedClipCount, 2)
        XCTAssertTrue(view.isMoving)

        // 1 pt still visible horizontally (x = 20..35, scroll to x = 34 leaves 1 pt).
        inner.contentView.scroll(to: NSPoint(x: 34, y: 0))
        inner.reflectScrolledClipView(inner.contentView)
        XCTAssertTrue(view.isEffectivelyVisible)
        XCTAssertTrue(view.isMoving)

        // 0 pt visible horizontally (scroll to x = 35).
        inner.contentView.scroll(to: NSPoint(x: 35, y: 0))
        inner.reflectScrolledClipView(inner.contentView)
        XCTAssertFalse(view.isEffectivelyVisible)
        XCTAssertFalse(view.isMoving)

        // Return horizontally -> restarts.
        inner.contentView.scroll(to: NSPoint(x: 0, y: 0))
        inner.reflectScrolledClipView(inner.contentView)
        XCTAssertTrue(view.isEffectivelyVisible)
        XCTAssertTrue(view.isMoving)

        // Hide vertically via outer scroll -> stops.
        outer.contentView.scroll(to: NSPoint(x: 0, y: 200))
        outer.reflectScrolledClipView(outer.contentView)
        XCTAssertFalse(view.isEffectivelyVisible)
        XCTAssertFalse(view.isMoving)

        // Pause while off-screen, then return -> stays stopped.
        view.update(color: .white, moving: false)
        outer.contentView.scroll(to: NSPoint(x: 0, y: 0))
        outer.reflectScrolledClipView(outer.contentView)
        XCTAssertTrue(view.isEffectivelyVisible)
        XCTAssertFalse(view.isMoving)
    }

    func testAppearanceAndColorUpdateWithoutChangingMotion() throws {
        let window = makeWindow(width: 100, height: 100)
        defer { window.orderOut(nil) }
        let content = try XCTUnwrap(window.contentView)
        let view = makeBars(in: content)
        let dynamic = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .black
        }

        view.appearance = NSAppearance(named: .aqua)
        view.update(color: dynamic, moving: true)
        let bars = try XCTUnwrap(view.layer?.sublayers)
        let lightColor = try XCTUnwrap(bars.first?.backgroundColor)

        view.appearance = NSAppearance(named: .darkAqua)
        view.viewDidChangeEffectiveAppearance()
        let darkColor = try XCTUnwrap(bars.first?.backgroundColor)
        XCTAssertNotEqual(lightColor, darkColor)
        XCTAssertTrue(view.isMoving)
    }

    func testTearDownIsIdempotentAndCleansUp() throws {
        let window = makeWindow(width: 200, height: 200)
        defer { window.orderOut(nil) }
        let content = try XCTUnwrap(window.contentView)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let doc = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 600))
        scroll.documentView = doc
        content.addSubview(scroll)

        let view = makeBars(in: doc)
        view.update(color: .white, moving: true)
        XCTAssertEqual(view.observedClipCount, 1)
        XCTAssertTrue(view.isMoving)

        view.tearDown()
        view.tearDown()
        XCTAssertEqual(view.observedClipCount, 0)
        XCTAssertFalse(view.isEffectivelyVisible)
        XCTAssertFalse(view.isMoving)
        for bar in view.layer?.sublayers ?? [] {
            XCTAssertNil(bar.animation(forKey: "eq"))
        }

        // Re-requesting while still attached after tearDown does not crash and works after re-attach.
        view.removeFromSuperview()
        doc.addSubview(view)
        view.update(color: .white, moving: true)
        XCTAssertEqual(view.observedClipCount, 1)
        XCTAssertTrue(view.isMoving)
    }
}
