import XCTest
@testable import EVSColorCore

final class MaskGeometryTests: XCTestCase {
    /// Coverage of a single mask at an image position, through the reference pipeline.
    func coverage(_ mask: MaskLayer, at p: MaskPoint, aspect: Float) -> Float {
        var settings = GradeSettings()
        var m = mask
        m.exposure = 1
        settings.masks = [m]
        let pipeline = ReferencePipeline(settings: settings, aspect: aspect)
        return pipeline.maskCoverage(0, uv: Vec2(Float(p.x), Float(p.y)), color: Vec3(repeating: 0.5))
    }

    func testRadialHandlesSitOnTheOuterEdge() {
        var m = MaskLayer(shape: .radial, name: "r")
        m.centerX = 0.4
        m.centerY = 0.55
        m.radiusX = 0.3
        m.radiusY = 0.15
        m.rotation = 25
        m.feather = 40
        let aspect = 16.0 / 9.0
        let handles = MaskGeometry.handles(for: m, aspect: aspect)
        XCTAssertEqual(handles.map { $0.handle }, [.center, .radiusX, .radiusY])
        XCTAssertEqual(coverage(m, at: handles[0].point, aspect: Float(aspect)), 1, accuracy: 1e-4)
        // On the outer edge the mask has just reached zero; slightly inside it has not.
        for h in handles.dropFirst() {
            XCTAssertEqual(coverage(m, at: h.point, aspect: Float(aspect)), 0, accuracy: 1e-3, "\(h.handle)")
            let inside = MaskPoint(x: m.centerX + (h.point.x - m.centerX) * 0.8, y: m.centerY + (h.point.y - m.centerY) * 0.8)
            XCTAssertGreaterThan(coverage(m, at: inside, aspect: Float(aspect)), 0.2, "\(h.handle)")
        }
        // The whole outline is on the edge, and the inner outline is where the fade starts.
        for p in MaskGeometry.ellipse(for: m, aspect: aspect, segments: 12) {
            XCTAssertEqual(coverage(m, at: p, aspect: Float(aspect)), 0, accuracy: 1e-3)
        }
        let inner = MaskGeometry.innerScale(for: m)
        XCTAssertEqual(inner, 0.6, accuracy: 1e-9)
        for p in MaskGeometry.ellipse(for: m, aspect: aspect, scale: inner * 0.999, segments: 12) {
            XCTAssertEqual(coverage(m, at: p, aspect: Float(aspect)), 1, accuracy: 1e-3)
        }
    }

    func testDraggingRadialHandlesRoundTrips() {
        var m = MaskLayer(shape: .radial, name: "r")
        m.rotation = 0
        let aspect = 1.5
        // Drag the width handle to a point down and to the right of the centre.
        MaskGeometry.move(&m, handle: .radiusX, to: MaskPoint(x: 0.5 + 0.2 / aspect, y: 0.7), aspect: aspect)
        XCTAssertEqual(m.radiusX, (0.2 * 0.2 + 0.2 * 0.2).squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(m.rotation, 45, accuracy: 1e-9)
        // The handle is now exactly where the pointer is.
        let hx = MaskGeometry.handles(for: m, aspect: aspect)[1].point
        XCTAssertEqual(hx.x, 0.5 + 0.2 / aspect, accuracy: 1e-9)
        XCTAssertEqual(hx.y, 0.7, accuracy: 1e-9)

        // The height handle changes only the height.
        let before = m
        let target = MaskGeometry.point(m, 0, -0.12, aspect: aspect)
        MaskGeometry.move(&m, handle: .radiusY, to: target, aspect: aspect)
        XCTAssertEqual(m.radiusY, 0.12, accuracy: 1e-9)
        XCTAssertEqual(m.rotation, before.rotation, accuracy: 1e-9)
        XCTAssertEqual(m.radiusX, before.radiusX, accuracy: 1e-9)

        // Moving the centre moves the mask and nothing else.
        MaskGeometry.move(&m, handle: .center, to: MaskPoint(x: 0.2, y: 0.9), aspect: aspect)
        XCTAssertEqual(m.centerX, 0.2, accuracy: 1e-9)
        XCTAssertEqual(m.centerY, 0.9, accuracy: 1e-9)
        XCTAssertEqual(m.radiusY, 0.12, accuracy: 1e-9)

        // A collapsed drag cannot produce a zero-sized mask.
        MaskGeometry.move(&m, handle: .radiusY, to: MaskPoint(x: 0.2, y: 0.9), aspect: aspect)
        XCTAssertEqual(m.radiusY, MaskGeometry.minimumRadius, accuracy: 1e-12)
    }

    func testLinearHandleMarksTheEndOfTheFade() {
        var m = MaskLayer(shape: .linear, name: "l")
        m.centerY = 0.4
        m.radiusX = 0.3
        m.rotation = 0
        let aspect = 16.0 / 9.0
        let handles = MaskGeometry.handles(for: m, aspect: aspect)
        XCTAssertEqual(handles.map { $0.handle }, [.center, .edge])
        // Unrotated, the gradient is full above the line and gone below it.
        XCTAssertEqual(handles[1].point.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(handles[1].point.y, 0.55, accuracy: 1e-9)
        XCTAssertEqual(coverage(m, at: handles[0].point, aspect: Float(aspect)), 0.5, accuracy: 1e-4)
        XCTAssertEqual(coverage(m, at: handles[1].point, aspect: Float(aspect)), 0, accuracy: 1e-4)
        XCTAssertEqual(coverage(m, at: MaskPoint(x: 0.5, y: 0.25), aspect: Float(aspect)), 1, accuracy: 1e-4)

        // Drag the edge handle to the right of the centre: the fade now runs left to right.
        MaskGeometry.move(&m, handle: .edge, to: MaskPoint(x: 0.5 + 0.1 / aspect, y: 0.4), aspect: aspect)
        XCTAssertEqual(m.radiusX, 0.2, accuracy: 1e-9)
        XCTAssertEqual(m.rotation, -90, accuracy: 1e-9)
        let moved = MaskGeometry.handles(for: m, aspect: aspect)[1].point
        XCTAssertEqual(moved.x, 0.5 + 0.1 / aspect, accuracy: 1e-9)
        XCTAssertEqual(moved.y, 0.4, accuracy: 1e-9)
        XCTAssertEqual(coverage(m, at: MaskPoint(x: 0.2, y: 0.4), aspect: Float(aspect)), 1, accuracy: 1e-4)
        XCTAssertEqual(coverage(m, at: MaskPoint(x: 0.8, y: 0.4), aspect: Float(aspect)), 0, accuracy: 1e-4)

        // The fade lines pass through the handle and its mirror image.
        let (a, b) = MaskGeometry.line(for: m, aspect: aspect, offset: m.radiusX / 2)
        XCTAssertEqual(a.x, moved.x, accuracy: 1e-9)
        XCTAssertEqual(b.x, moved.x, accuracy: 1e-9)
        XCTAssertLessThan(min(a.y, b.y), 0)
        XCTAssertGreaterThan(max(a.y, b.y), 1)
    }

    func testWholeFrameMaskHasNoHandles() {
        let m = MaskLayer(shape: .none, name: "luma")
        XCTAssertTrue(MaskGeometry.handles(for: m, aspect: 1.5).isEmpty)
    }
}
