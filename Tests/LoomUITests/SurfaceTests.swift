import AppKit
import XCTest
import SpriteKit
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class SurfaceTests: XCTestCase {
    func render(_ source: String, trust: LoomTrust = .app, size: CGFloat = 300) throws -> (LoomView, NSWindow) {
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: size, height: size))
        view.trust = trust
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.updateNow()
        return (view, window)
    }

    func layer(_ view: LoomView, _ id: String) throws -> LoomLayer {
        try XCTUnwrap(view.element(id: id)?.renderObject as? LoomLayer)
    }

    func testParticlesBuildAnEmitterAndStayWithinUntrustedLimits() throws {
        let (view, window) = try render("""
        ZStack { Rect().frame(width: 100, height: 100).particles(birthRate: 1000, lifetime: 5, velocity: 30, color: "red", shape: "circle", y: 1, cells: [["birthRate": 1000, "lifetime": 5], ["birthRate": 10, "image": "star"]]).id("fx") }
        """, trust: .untrusted)
        let l = try layer(view, "fx")
        let emitter = try XCTUnwrap(l.surface?.emitter)
        XCTAssertEqual(emitter.emitterShape, .circle)
        XCTAssertEqual(emitter.emitterPosition, CGPoint(x: 50, y: 100))
        let cells = try XCTUnwrap(emitter.emitterCells)
        XCTAssertEqual(cells.count, 2)
        let live = cells.reduce(Float(0)) { $0 + $1.birthRate * $1.lifetime }
        XCTAssertLessThanOrEqual(live, LoomLimits.of(.untrusted).particles + 0.5)
        XCTAssertNotNil(cells[0].contents)
        XCTAssertEqual(cells[0].color, LoomTheme.light.colors["red"])
        _ = window
    }

    func testStationaryDustMatchesTheMediaBoundsAndFreezesWithTheWindow() throws {
        let (view, window) = try render("""
        state stationary = true
        ZStack { Rect().frame(width: 80, height: 80).particles(style: "spoiler", stationary: stationary).id("dust") }
        """)
        let host = try layer(view, "dust")
        let dust = try XCTUnwrap(host.surface?.emitter as? LoomMediaDustLayer)
        let cell = try XCTUnwrap(dust.emitterCells?.first)
        XCTAssertEqual(dust.frame, host.bounds)
        XCTAssertEqual(dust.emitterPosition, CGPoint(x: 40, y: 40))
        XCTAssertEqual(dust.emitterShape, .rectangle)
        XCTAssertEqual(cell.birthRate, 102.4, accuracy: 0.01)
        XCTAssertEqual(cell.lifetime, 8)
        XCTAssertNil(dust.mask)
        XCTAssertTrue(dust.animationKeys()?.isEmpty ?? true)

        dust.windowFrozen = true
        XCTAssertEqual(dust.speed, 0)
        dust.windowFrozen = false
        XCTAssertEqual(dust.speed, 1)

        view.runtime.set("stationary", .bool(false))
        view.updateNow()
        let moving = try XCTUnwrap(host.surface?.emitter as? LoomMediaDustLayer)
        XCTAssertNil(dust.superlayer)
        XCTAssertEqual(moving.frame, host.bounds.insetBy(dx: -20, dy: -20))
        XCTAssertNotNil(moving.mask)
        _ = window
    }

    func testParticlesNodeUsesCoreAnimationByDefaultAndSpriteKitOnRequest() throws {
        let (view, window) = try render("""
        state sprite = false
        VStack {
            Particles(birthRate: 20).frame(width: 80, height: 80).id("ca")
            if sprite { Particles(engine: "spritekit", birthRate: 20, colors: ["red", "blue"], scales: [1, 0.2], field: "vortex").frame(width: 80, height: 80).id("sk") }
        }
        """)
        XCTAssertNotNil(try layer(view, "ca").surface?.emitter)
        XCTAssertTrue(view.spriteViews.isEmpty)
        view.runtime.set("sprite", .bool(true))
        view.updateNow()
        XCTAssertNil(try layer(view, "sk").surface?.emitter)
        XCTAssertEqual(view.spriteViews.count, 1)
        let sprite = try XCTUnwrap(view.spriteViews.values.first)
        let emitter = try XCTUnwrap(sprite.scene?.children.compactMap { $0 as? SKEmitterNode }.first)
        XCTAssertNotNil(emitter.particleColorSequence)
        XCTAssertNotNil(emitter.particleScaleSequence)
        XCTAssertEqual(sprite.scene?.children.filter { $0 is SKFieldNode }.count, 1)
        XCTAssertTrue(sprite.isPaused, "a window that isn't on screen keeps SpriteKit paused")
        view.runtime.set("sprite", .bool(false))
        view.updateNow()
        XCTAssertTrue(view.spriteViews.isEmpty, "hidden emitters are released")
        XCTAssertNil(sprite.superview)
        _ = window
    }

    func testReplicatorHostsTheChildrenAndCapsTheCount() throws {
        let (view, window) = try render("""
        state on = true
        ZStack { Circle().frame(width: 6, height: 6).fill("red").offset(y: -20).id("dot") }.frame(width: 60, height: 60).replicate(count: on ? 5000 : 0, rotation: 30, delay: 0.1, opacity: -0.05).id("ring")
        """, trust: .untrusted)
        let ring = try layer(view, "ring")
        let r = try XCTUnwrap(ring.surface?.replicator)
        XCTAssertEqual(r.instanceCount, LoomLimits.of(.untrusted).replicas)
        XCTAssertEqual(r.instanceDelay, 0.1, accuracy: 0.0001)
        XCTAssertTrue(try layer(view, "dot").superlayer === r)
        view.runtime.set("on", .bool(false))
        view.updateNow()
        XCTAssertEqual(r.instanceCount, 1)
        _ = window
    }

    func testReplicatorRemovalRehostsChildren() throws {
        let (view, window) = try render("""
        state on = true
        ZStack { Rect().frame(width: 6, height: 6).fill("red").id("dot") }.frame(width: 60, height: 60).replicate(on ? 4 : null).id("ring")
        """)
        let ring = try layer(view, "ring")
        let r = try XCTUnwrap(ring.surface?.replicator)
        view.runtime.set("on", .bool(false))
        view.updateNow()
        XCTAssertNil(r.superlayer)
        XCTAssertFalse(try layer(view, "dot").superlayer is CAReplicatorLayer)
        XCTAssertNotNil(try layer(view, "dot").superlayer)
        _ = window
    }

    func testScene3DUsesATransformLayerWithPerspective() throws {
        let (view, window) = try render("""
        Scene3D(perspective: 400) { Rect().frame(width: 50, height: 50).fill("red").rotation3D(40, axis: "y", perspective: 0).id("card") }.frame(width: 100, height: 100).id("scene")
        """)
        let scene = try layer(view, "scene")
        let host = try XCTUnwrap(scene.surface?.scene)
        XCTAssertEqual(scene.sublayerTransform.m34, -1.0 / 400, accuracy: 1e-9)
        XCTAssertTrue(try layer(view, "card").superlayer === host)
        _ = window
    }

    func testTransformMatrixAnchorBlendAndBackdrop() throws {
        let (view, window) = try render("""
        ZStack {
            Rect().frame(width: 40, height: 20).fill("red").transform(matrix: [1, 0, 0, 1, 10, 5]).anchor(x: 0, y: 0).id("m")
            Rect().frame(width: 40, height: 20).fill("blue").anchor(.trailing).blend("multiply").id("b")
            Rect().frame(width: 40, height: 20).backdrop(blur: 500, saturation: 1.8).id("g")
        }
        """, trust: .untrusted)
        let m = try layer(view, "m")
        XCTAssertEqual(m.anchorPoint, .zero)
        XCTAssertEqual(m.transform.m41, 10)
        XCTAssertEqual(m.transform.m42, 5)
        XCTAssertEqual(m.frame.size, CGSize(width: 40, height: 20))
        let b = try layer(view, "b")
        XCTAssertEqual(b.anchorPoint, CGPoint(x: 1, y: 0.5))
        let g0 = try layer(view, "g")
        XCTAssertEqual(b.frame, g0.frame, "anchors don't move the frame")
        XCTAssertNotNil(b.compositingFilter)
        let g = try layer(view, "g")
        let filters = try XCTUnwrap(g.backgroundFilters as? [CIFilter])
        XCTAssertEqual(filters.count, 2)
        XCTAssertEqual(filters[0].value(forKey: kCIInputRadiusKey) as? CGFloat, LoomLimits.of(.untrusted).blur)
        _ = window
    }

    func testPathStrokeDashCapsAndMorph() throws {
        let (view, window) = try render("""
        state t = false
        Path(t ? "M0 0 L10 10 L20 0" : "M0 0 L10 0 L20 0").frame(width: 40, height: 40).border("blue", 2).stroke(start: 0, end: t ? 1 : 0.5).dash([4, 2]).lineCap("round").lineJoin("bevel").fillRule("evenOdd").animation(0.3).id("p")
        """)
        let l = try layer(view, "p")
        let shape = try XCTUnwrap(l.sublayers?.first { $0 is LoomPathLayer } as? LoomPathLayer)
        XCTAssertEqual(shape.strokeEnd, 0.5)
        XCTAssertEqual(shape.lineDashPattern, [4, 2])
        XCTAssertEqual(shape.lineCap, .round)
        XCTAssertEqual(shape.lineJoin, .bevel)
        XCTAssertEqual(shape.fillRule, .evenOdd)
        view.runtime.set("t", .bool(true))
        view.updateNow()
        XCTAssertNotNil(shape.animation(forKey: "path"), "paths with the same commands morph")
        XCTAssertNotNil(shape.animation(forKey: "strokeEnd"))
        XCTAssertEqual(shape.strokeEnd, 1)
        _ = window
    }

    func testTextRevealKeepsMultilineMaskBandsWhenPlayedInReverse() throws {
        let phrase = "A quiet dawn\nThe train leaves"
        let count = (phrase as NSString).length
        let (view, window) = try render("""
        state reverse = false
        on flip() { reverse = !reverse }
        Text("A quiet dawn\\nThe train leaves").lineLimit(0).frame(width: 180).id("reveal")
            .keyframes(reveal: reverse ? [\(count), 0] : [0, \(count)], duration: 2)
        """)
        let text = try XCTUnwrap(try layer(view, "reveal") as? TextLayer)
        let box = try XCTUnwrap(text.box)
        XCTAssertEqual(box.lines.count, 2)
        func installedPaths() throws -> [CGPath] {
            let mask = try XCTUnwrap(text.mask as? LoomRevealMask)
            let animation = try XCTUnwrap(mask.animation(forKey: "loom.kf.reveal") as? CAKeyframeAnimation)
            XCTAssertEqual(animation.calculationMode, .discrete)
            return try XCTUnwrap(animation.values as? [CGPath])
        }

        let forward = try installedPaths()
        XCTAssertEqual(forward.count, count + 1)
        let first = try XCTUnwrap(forward.first)
        let last = try XCTUnwrap(forward.last)
        XCTAssertTrue(first.isEmpty)
        XCTAssertEqual(last.boundingBoxOfPath, text.bounds)
        XCTAssertEqual((text.mask as? LoomRevealMask)?.path, last)
        let boundary = NSMaxRange(box.lineRange(0))
        let completeFirstLine = forward[boundary].boundingBoxOfPath
        XCTAssertEqual(completeFirstLine.width, text.bounds.width)
        XCTAssertLessThan(completeFirstLine.height, text.bounds.height)
        XCTAssertFalse(forward[boundary].contains(CGPoint(x: 2, y: completeFirstLine.maxY + 1)))
        XCTAssertTrue(forward[boundary + 1].contains(CGPoint(x: 2, y: completeFirstLine.maxY + 1)))
        XCTAssertFalse(forward[boundary + 1].contains(CGPoint(x: 170, y: completeFirstLine.maxY + 1)))

        XCTAssertTrue(view.handle("flip"))
        XCTAssertEqual(Array(try installedPaths().reversed()), forward)
        XCTAssertEqual((text.mask as? LoomRevealMask)?.path, first)
        _ = window
    }

    func testTimingAndScrubDriveTheLayerClock() throws {
        let (view, window) = try render("""
        state p = 0.25
        VStack {
            Rect().frame(width: 20, height: 20).speed(0.5).timeOffset(0.2).id("s")
            Rect().frame(width: 20, height: 20).keyframes(opacity: [0, 1], duration: 2).scrub(by: p).id("k")
        }
        """)
        let s = try layer(view, "s")
        XCTAssertEqual(s.speed, 0.5)
        XCTAssertEqual(s.timeOffset, 0.2, accuracy: 1e-6)
        let k = try layer(view, "k")
        XCTAssertEqual(k.speed, 0)
        XCTAssertEqual(k.timeOffset, 0.5, accuracy: 1e-6)
        let a = try XCTUnwrap(k.animation(forKey: "loom.kf.opacity"))
        XCTAssertFalse(a.isRemovedOnCompletion)
        view.runtime.set("p", .double(1))
        view.updateNow()
        XCTAssertEqual(k.timeOffset, 2, accuracy: 1e-6)
        _ = window
    }

    func testUntrustedKeyframesAreCapped() throws {
        let (view, window) = try render("""
        Rect().frame(width: 20, height: 20).keyframes(opacity: [0, 1], duration: 1000, repeat: true).id("k")
        """, trust: .untrusted)
        let a = try XCTUnwrap(try layer(view, "k").animation(forKey: "loom.kf.opacity"))
        XCTAssertEqual(a.duration, LoomLimits.of(.untrusted).duration)
        XCTAssertEqual(a.repeatCount, LoomLimits.of(.untrusted).repeats)
        _ = window
    }

    func testTrustSetAfterTheFirstRenderLiftsTheLimits() throws {
        let (view, window) = try render("""
        VStack { Rect().frame(width: 20, height: 20).keyframes(opacity: [0, 1], duration: 1, repeat: true).id("k") }
        """, trust: .untrusted)
        XCTAssertEqual(try layer(view, "k").animation(forKey: "loom.kf.opacity")?.repeatCount, LoomLimits.of(.untrusted).repeats)
        view.trust = .app
        XCTAssertEqual(try layer(view, "k").animation(forKey: "loom.kf.opacity")?.repeatCount, .infinity)
        _ = window
    }

    func testSubtreeMask() throws {
        let (view, window) = try render("""
        state wide = false
        VStack { Rect().frame(width: 100, height: 60).fill("red").mask { Circle().frame(width: wide ? 60 : 30, height: wide ? 60 : 30).id("hole") }.id("masked") }
        """)
        let hole = try layer(view, "hole")
        let wrapper = try layer(view, "masked")
        let mask = try XCTUnwrap(wrapper.mask)
        XCTAssertTrue(hole.superlayer?.superlayer === mask)
        XCTAssertEqual(mask.frame, wrapper.bounds)
        XCTAssertEqual(wrapper.bounds.size, CGSize(width: 100, height: 60))
        view.runtime.set("wide", .bool(true))
        view.updateNow()
        XCTAssertEqual(hole.bounds.size, CGSize(width: 60, height: 60))
        _ = window
    }

    func testSurfaceStaysRareRoundTripsAndResetsOnRecycle() throws {
        let doc = try LoomCompiler.compile("""
        VStack { Rect().particles(birthRate: 3).replicate(count: 2).transform(matrix: [1, 0, 0, 1, 0, 0]).anchor(x: 0, y: 1).blend("screen").backdrop(blur: 3).stroke(end: 0.5).dash([1]).lineCap("round").lineJoin("round").fillRule("evenOdd").speed(2).timeOffset(1).beginTime(0.5).scrub(0.3); Scene3D { Text("a") }; Particles("fire.sks"); Text("plain") }
        """)
        XCTAssertEqual(try Document(data: doc.encoded()), doc)
        let rt = LoomRuntime(document: doc)
        _ = rt.flush()
        var rect: Element?
        var plain: Element?
        rt.root.forEachDescendant { if $0.kind == .rect { rect = $0 } else if $0.kind == .text, $0.style.text == "plain" { plain = $0 } }
        XCTAssertTrue(rect?.style.hasSurface ?? false)
        XCTAssertFalse(plain?.style.hasSurface ?? true)
        XCTAssertFalse(Flattener.isFlattenable(rect!))
        XCTAssertLessThanOrEqual(class_getInstanceSize(Element.self), 600)
    }

    func testLayersFromThePoolCarryNoSurface() throws {
        let (view, window) = try render("""
        state on = true
        VStack { if on { ZStack { Rect().frame(width: 4, height: 4) }.frame(width: 40, height: 40).replicate(3).anchor(x: 0, y: 0).blend("screen").speed(2).particles(birthRate: 1).id("a") } }
        """)
        let a = try layer(view, "a")
        view.runtime.set("on", .bool(false))
        view.updateNow()
        XCTAssertNil(a.surface)
        XCTAssertEqual(a.anchorPoint, CGPoint(x: 0.5, y: 0.5))
        XCTAssertNil(a.compositingFilter)
        XCTAssertEqual(a.speed, 1)
        XCTAssertTrue(a.sublayers?.isEmpty ?? true)
        _ = window
    }

    func testTextRevealKeepsEarlierPathsIndependentOfLaterLines() throws {
        let (view, window) = try render("""
        Text("First\\nSecond\\nThird\\nFinal line").lineLimit(0).frame(width: 180).id("copy")
            .keyframes(reveal: [0, 8], duration: 1)
        """)
        let text = try XCTUnwrap(try layer(view, "copy") as? TextLayer)
        let box = try XCTUnwrap(text.box)
        guard box.lines.count == 4 else { return XCTFail("Expected four lines") }
        let start = box.lineRange(3).location
        let origin = TextLayer.origin(box, bounds: text.bounds, inset: text.inset, align: text.align)
        let counts = [box.string.length, start, 1, start + 1, 0, start, -1]
        let paths = box.revealPaths(counts, origin: origin, bounds: text.bounds)
        for (index, count) in counts.enumerated() {
            XCTAssertEqual(paths[index], box.revealPaths([count], origin: origin, bounds: text.bounds)[0])
        }
        let prefix = paths[1].boundingBoxOfPath
        XCTAssertEqual(paths[0].boundingBoxOfPath, text.bounds)
        XCTAssertLessThan(prefix.height, text.bounds.height)
        XCTAssertTrue(paths[3].contains(CGPoint(x: 2, y: prefix.maxY + 1)))
        XCTAssertFalse(paths[3].contains(CGPoint(x: 170, y: prefix.maxY + 1)))
        XCTAssertTrue(paths[4].isEmpty)
        XCTAssertTrue(paths[6].isEmpty)
        _ = window
    }
}
