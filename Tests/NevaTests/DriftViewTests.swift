import AppKit
import QuartzCore
import XCTest
@testable import Neva

@MainActor
final class DriftViewTests: XCTestCase {
    private func fixture() throws -> (DriftView, CALayer) {
        _ = NSApplication.shared
        let view = DriftView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        // The picture stands in a layer that melts its left edge.
        let layer = try XCTUnwrap(view.layer?.sublayers?.first?.sublayers?.first)
        return (view, layer)
    }

    private func picture() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    func testMissingImageNeverStartsTheMotion() throws {
        let (view, layer) = try fixture()
        view.moving = true
        XCTAssertNil(layer.animation(forKey: "drift"))
        view.seconds = 10
        XCTAssertNil(layer.animation(forKey: "drift"))
    }

    func testUnchangedLayoutPreservesMotionAndStopClearsIt() throws {
        let (view, layer) = try fixture()
        layer.contents = try picture()
        view.moving = true
        let initial = try XCTUnwrap(layer.animation(forKey: "drift"))
        for _ in 0..<10 {
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(layer.animation(forKey: "drift")?.beginTime, initial.beginTime)
        view.moving = false
        XCTAssertNil(layer.animation(forKey: "drift"))
        view.setFrameSize(CGSize(width: 350, height: 200))
        view.layoutSubtreeIfNeeded()
        XCTAssertNil(layer.animation(forKey: "drift"))
        view.moving = true
        XCTAssertNotNil(layer.animation(forKey: "drift"))
        view.stop()
        XCTAssertNil(layer.animation(forKey: "drift"))
    }

    func testItPausesAndKeepsItsDuration() throws {
        let (view, layer) = try fixture()
        view.seconds = 10
        layer.contents = try picture()
        view.moving = true
        XCTAssertEqual(layer.animation(forKey: "drift")?.duration, 10)
        view.moving = false
        XCTAssertNil(layer.animation(forKey: "drift"))
        view.moving = true
        let animation = try XCTUnwrap(layer.animation(forKey: "drift"))
        XCTAssertFalse(animation.autoreverses)
        XCTAssertEqual(animation.duration, 10)
    }
}
