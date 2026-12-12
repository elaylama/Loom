import XCTest
import AppKit
@testable import Loom2D
import LoomCompiler
import LoomCore
import LoomUI

final class PluginTests: XCTestCase {
    override func setUp() {
        Loom2D.install()
    }

    func view(_ source: String, trust: LoomTrust = .app, size: CGSize = CGSize(width: 400, height: 600)) throws -> LoomView {
        let doc = try LoomCompiler.compile(source)
        let v = LoomView(document: doc, frame: NSRect(origin: .zero, size: size), trust: trust)
        v.updateNow()
        return v
    }

    func run(_ p: LoomPhysicsPlugin, seconds: Double) {
        for _ in 0..<Int(seconds * 60) { p.tick(1 / 60.0) }
    }

    func testConfettiBurstLandsFadesAndReleasesItsLayer() throws {
        for forceLayers in [false, true] {
            Loom2D.forceLayerParticles = forceLayers
            defer { Loom2D.forceLayerParticles = false }
            let v = try view("""
            import p2d
            state n = 0
            on settle() { n += 1 }
            Physics {
                VStack { Text("Settings"); Button("Go") { p2d.burst(200, 300, 120) } }
            }.frame(width: 400, height: 600)
            """, trust: .untrusted)
            let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
            p.perform("p2d.burst", [.double(200), .double(300), .double(5000)])
            XCTAssertEqual(p.stats.particles, 300, "untrusted documents get at most 300 pieces")
            let layer = try XCTUnwrap(p.particleRenderer?.layer)
            XCTAssertNotNil(layer.superlayer)
            XCTAssertTrue(p.stats.running)
            run(p, seconds: 0.5)
            let ys = (0..<p.particles!.count).map { p.particles!.py[$0] }
            XCTAssertLessThan(ys.min() ?? 0, 300, "pieces fly up first")
            if forceLayers { XCTAssertEqual(layer.sublayers?.count, P2LayerParticleRenderer.maxLayers) }
            run(p, seconds: 5)
            XCTAssertEqual(p.stats.particles, 0)
            XCTAssertNil(layer.superlayer, "the particle layer is released once every piece has faded")
            XCTAssertFalse(p.stats.running)
            p.perform("p2d.confetti", [])
            XCTAssertEqual(p.stats.particles, 150)
            p.perform("p2d.burst", [.double(.nan), .double(1)])
            XCTAssertEqual(p.stats.particles, 150, "non-finite input is ignored")
        }
    }

    func testLayerParticlesUpdateColorWhenAHiddenSlotIsReused() throws {
        let particles = P2Particles(limit: 4)
        let renderer = P2LayerParticleRenderer()
        let size = CGSize(width: 100, height: 100)
        func spawn(_ count: Int, _ rgb: UInt32) {
            particles.spawn(count, colors: [rgb], random: { 0.1 }) { _ in (50, 50, 0, 0) }
            renderer.draw(particles, size: size, scale: 1)
        }

        spawn(2, 0xFF0000)
        let layers = try XCTUnwrap(renderer.layer.sublayers)
        XCTAssertEqual(layers[0].backgroundColor?.components, [1, 0, 0, 1])
        XCTAssertEqual(layers[1].backgroundColor?.components, [1, 0, 0, 1])
        particles.clear()
        renderer.draw(particles, size: size, scale: 1)
        XCTAssertTrue(layers[0].isHidden)

        spawn(1, 0x0000FF)
        XCTAssertFalse(layers[0].isHidden)
        XCTAssertTrue(layers[1].isHidden)
        XCTAssertEqual(layers[0].backgroundColor?.components, [0, 0, 1, 1])
        particles.step(2.1, gravity: .zero, floor: nil)
        renderer.draw(particles, size: size, scale: 1)
        let fading = try XCTUnwrap(layers[0].backgroundColor)
        XCTAssertLessThan(fading.alpha, 1)
        XCTAssertGreaterThan(fading.alpha, 0)
    }

    func testDocumentsWithoutPhysicsGetNoPlugin() throws {
        let v = try view("VStack { Text(\"a\"); Rect().frame(width: 10, height: 10) }")
        XCTAssertNil(v.plugin(LoomPhysicsPlugin.self))
    }

    func testViewsFallMoveByTransformOnlyAndSleep() throws {
        let v = try view("""
        state hits = 0
        state rests = 0
        on collide(a, b, speed) { hits += 1 }
        on settle() { rests += 1 }
        Physics(gravity: [0, 1000]) {
            Rect().frame(width: 60, height: 40).fill("#ff0000").offset(x: 100, y: 20).body(.dynamic, restitution: 0.1).id("box")
            Circle().frame(width: 30, height: 30).fill("#00ff00").offset(x: 250, y: 60).body(.dynamic).id("ball")
        }.frame(width: 400, height: 600)
        """)
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        XCTAssertEqual(p.bodies.count, 2)
        let box = try XCTUnwrap(v.element(withId: "box"))
        let frameBefore = box.frame
        let layer = try XCTUnwrap(box.renderObject as? CALayer)
        run(p, seconds: 4)
        XCTAssertEqual(box.frame, frameBefore, "physics never changes layout")
        XCTAssertGreaterThan(layer.transform.m42, 400, "the box fell to the floor by transform")
        XCTAssertLessThan(layer.transform.m42, 600 - 20 - 20 + 1)
        XCTAssertFalse(p.stats.running, "the world went to sleep and the frame link stopped")
        XCTAssertGreaterThanOrEqual(v.runtime.value(of: "hits")?.asInt ?? 0, 1)
        XCTAssertEqual(v.runtime.value(of: "rests")?.asInt, 1)
        let frames = p.stats.frames
        v.updateNow()
        XCTAssertEqual(p.stats.frames, frames, "an update of a sleeping world does no physics work")
        v.handle("ignored")
        XCTAssertEqual(layer.transform.m42, try XCTUnwrap(box.renderObject as? CALayer).transform.m42, "a re-render keeps the physics transform")
    }

    func testListRowsSpawnAndDestroyBodies() throws {
        let v = try view("""
        state balls = []
        Physics { for b in balls key b { Circle().frame(width: 10, height: 10).offset(x: b * 12, y: 0).body(.dynamic).id("b\\(b)") } }.frame(width: 400, height: 600)
        """)
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        XCTAssertEqual(p.bodies.count, 0)
        v.runtime.set("balls", .list((0..<20).map { .int($0) }))
        v.updateNow()
        XCTAssertEqual(p.bodies.count, 20)
        XCTAssertTrue(p.stats.running)
        v.runtime.set("balls", .list((0..<5).map { .int($0) }))
        v.updateNow()
        XCTAssertEqual(p.bodies.count, 5)
        XCTAssertEqual(p.world.bodyCount, 5 + 1, "removed rows destroy their bodies (plus the bounds)")
    }

    func testUntrustedDocumentsAreCapped() throws {
        let v = try view("""
        state n = range(400)
        Physics { for i in n key i { Rect().frame(width: 4, height: 4).offset(x: (i % 80) * 5, y: (i / 80) * 5).body(.dynamic) } }.frame(width: 400, height: 600)
        """, trust: .untrusted)
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        XCTAssertEqual(p.bodies.count, Loom2D.maxBodies[.untrusted])
    }

    func testActionsMoveBodies() throws {
        let v = try view("""
        import p2d
        Physics(gravity: [0, 0]) {
            Rect().frame(width: 40, height: 40).offset(x: 180, y: 280).body(.dynamic).id("a")
        }.frame(width: 400, height: 600)
        Button("go") { p2d.push("a", 300, 0) }.id("go")
        """)
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        run(p, seconds: 1)
        XCTAssertFalse(p.stats.running)
        p.perform("p2d.push", [.string("a"), .int(300), .int(0)])
        XCTAssertTrue(p.stats.running, "an action wakes the world")
        run(p, seconds: 0.5)
        let layer = try XCTUnwrap(v.element(withId: "a")?.renderObject as? CALayer)
        XCTAssertGreaterThan(layer.transform.m41, 100)
        p.perform("p2d.reset", [])
        XCTAssertEqual(p.bodies.count, 1)
        p.perform("p2d.push", [.string("missing"), .int(1), .int(1)])
        p.perform("p2d.velocity", [.string("a")])
        p.perform("p2d.gravity", [.string("x"), .null])
    }

    func testRandomBodySpecsNeverCrash() throws {
        var rng: UInt64 = 0x2545_F491_4F6C_DD1D
        func next() -> Int {
            rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
            return Int(rng % 1000)
        }
        let values = ["0", "-5", "1e30", "\"circle\"", "\"capsule\"", "\"rounded\"", "\"box\"", "true", "false", "nil", "[1, 2]", "[\"a\"]", "-1e30", "0.000001"]
        let labels = ["shape", "density", "friction", "restitution", "bullet", "sensor", "fixedRotation", "linearDamping", "angularDamping", "gravityScale", "velocity", "spin", "drag", "radius"]
        for _ in 0..<40 {
            var rows = ""
            for i in 0..<8 {
                var args = [[".dynamic", ".static", ".kinematic"][next() % 3]]
                for _ in 0..<(next() % 5) { args.append("\(labels[next() % labels.count]): \(values[next() % values.count])") }
                let w = [0, 1, 20, 300, 5000][next() % 5], h = [0, 2, 30, 800][next() % 4]
                rows += "Rect().frame(width: \(w), height: \(h)).offset(x: \(next() - 300), y: \(next() - 300)).body(\(args.joined(separator: ", "))).id(\"r\(i)\")\n"
            }
            let src = "Physics(gravity: [\(next() - 500), \(next())], scale: \(values[next() % values.count])) {\n\(rows)}.frame(width: 300, height: 300)"
            guard let v = try? view(src) else { continue }
            guard let p = v.plugin(LoomPhysicsPlugin.self) else { continue }
            run(p, seconds: 0.5)
            for b in p.bodies {
                let t = p.world.transform(b.id)
                XCTAssertTrue(t.p.x.isFinite && t.p.y.isFinite)
            }
        }
    }

    func testWatchdogPausesAWorldOverItsFrameBudget() throws {
        let v = try view("Physics { Rect().frame(width: 10, height: 10).body(.dynamic) }.frame(width: 300, height: 300)", trust: .untrusted)
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        XCTAssertTrue(p.stats.running)
        for _ in 0..<(LoomPhysicsPlugin.slowFramesToPause - 1) { XCTAssertFalse(p.overBudget(10, trust: .untrusted)) }
        XCTAssertFalse(p.overBudget(1, trust: .untrusted), "a fast frame resets the count")
        for _ in 0..<(LoomPhysicsPlugin.slowFramesToPause - 1) { XCTAssertFalse(p.overBudget(10, trust: .untrusted)) }
        XCTAssertTrue(p.overBudget(10, trust: .untrusted))
        XCTAssertTrue(p.stats.paused)
        XCTAssertFalse(p.stats.running)
        p.perform("p2d.wake", [])
        XCTAssertFalse(p.stats.running, "a paused world stays paused")
    }

    func testWaitingForAParticleDrawableDoesNotCountTowardsTheWatchdog() throws {
        var now: UInt64 = 1_000_000_000
        final class SlowRenderer: P2ParticleRenderer {
            let layer = CALayer()
            var drawableWaitMs: Double = 0
            let advance: (UInt64) -> Void
            init(advance: @escaping (UInt64) -> Void) { self.advance = advance }
            func draw(_ particles: P2Particles, size: CGSize, scale: CGFloat) {
                advance(6_000_000)
                drawableWaitMs = 6
            }
        }
        let v = try view("import p2d\nPhysics { Rect().frame(width: 10, height: 10).body(.dynamic) }.frame(width: 300, height: 300)", trust: .untrusted)
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        p.uptimeNanoseconds = { now }
        let slow = SlowRenderer { now &+= $0 }
        p.particleRenderer = slow
        p.perform("p2d.burst", [.int(150), .int(150), .int(40)])
        XCTAssertTrue(p.particleRenderer === slow)
        for _ in 0..<(LoomPhysicsPlugin.slowFramesToPause + 5) { p.tick(1 / 60.0) }
        XCTAssertGreaterThan(p.stats.drawableWaitMs, 5)
        XCTAssertLessThan(p.stats.lastFrameMs, 4)
        XCTAssertFalse(p.stats.paused)
    }

    func testRenderedFrameFollowsBodiesAndTheirDescendants() throws {
        let v = try view("""
        Physics(gravity: [0, 1500]) {
            VStack(spacing: 0) { Text("label").frame(width: 60, height: 20).id("label") }.frame(width: 80, height: 40).offset(x: 40, y: 20).body(.dynamic).id("box")
            Rect().frame(width: 400, height: 20).offset(x: 0, y: 500).body(.static).id("floor")
        }.frame(width: 400, height: 600)
        """)
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        run(p, seconds: 2)
        let box = try XCTUnwrap(v.elements { $0.style.id == "box" }.first)
        let label = try XCTUnwrap(v.elements { $0.style.id == "label" }.first)
        let rendered = v.renderedFrame(box)
        XCTAssertEqual(rendered.maxY, 500, accuracy: 2, "the box rests on the floor")
        XCTAssertEqual(rendered.width, 80, accuracy: 0.5)
        XCTAssertLessThan(v.absoluteFrame(box).maxY, 100, "the layout frame stays where the body started")
        let l = v.renderedFrame(label)
        XCTAssertEqual(l.minY - rendered.minY, v.absoluteFrame(label).minY - v.absoluteFrame(box).minY, accuracy: 0.5)
    }

    func testRemovingABodyWhileAnotherShrinksToZero() throws {
        let v = try view("""
        state show = true
        state width = 24
        Physics {
            if show {
                Rect().frame(width: 20, height: 20).body(.dynamic).id("first")
            }
            Rect().frame(width: width, height: 20).body(.dynamic).id("second")
        }.frame(width: 300, height: 200)
        """)
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        XCTAssertEqual(p.bodies.count, 2)
        let first = try XCTUnwrap(v.element(withId: "first"))
        v.runtime.set("show", .bool(false))
        v.runtime.set("width", .int(0))
        v.updateNow()
        XCTAssertNil(v.element(withId: "first"))
        XCTAssertEqual(p.bodies.count, 0)
        XCTAssertEqual(p.world.bodyCount, 1)
        v.runtime.set("width", .int(24))
        v.updateNow()
        XCTAssertNil(p.index[ObjectIdentifier(first)])
        XCTAssertEqual(p.bodies.count, 1)
        XCTAssertNotNil(p.body(named: "second"))
    }

    func testRefusedReplacementDoesNotKeepARemovedBodyAtTheLimit() throws {
        let v = try view("""
        state items = [1]
        Physics(maxBodies: 1) {
            for i in items key i {
                Rect().frame(width: 20, height: 20).body(.dynamic).id("item\\(i)")
            }
        }.frame(width: 300, height: 200)
        """)
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        let first = try XCTUnwrap(v.element(withId: "item1"))
        v.runtime.set("items", .list([.int(2)]))
        v.updateNow()
        guard p.index[ObjectIdentifier(first)] == nil else { return XCTFail("Removed body still occupies the only slot") }
        v.updateNow()
        XCTAssertEqual(p.bodies.count, 1)
        XCTAssertNotNil(p.body(named: "item2"))
    }

    func testUnchangedBodiesStillFollowOffsetsAndJointEdits() throws {
        let v = try view("""
        state x = 20
        state speed = 0
        Physics(gravity: [0, 0]) {
            Rect().frame(width: 20, height: 20).offset(x: x, y: 120).body(.static).id("pad")
            Circle().frame(width: 30, height: 30).offset(x: 180, y: 50).body(.dynamic).joint(kind: .revolute, motor: speed).id("wheel")
        }.frame(width: 400, height: 300)
        """)
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        let pad = p.bodies[try XCTUnwrap(p.body(named: "pad"))].id
        let wheel = p.bodies[try XCTUnwrap(p.body(named: "wheel"))].id
        let start = p.world.position(pad)
        p.world.setLinearVelocity(wheel, SIMD2<Float>(1, 2))
        v.runtime.set("x", .int(100))
        v.runtime.set("speed", .int(90))
        v.updateNow()
        v.updateNow()
        XCTAssertEqual(p.bodies[try XCTUnwrap(p.body(named: "pad"))].id, pad)
        XCTAssertEqual(p.bodies[try XCTUnwrap(p.body(named: "wheel"))].id, wheel)
        XCTAssertEqual(p.world.position(pad).x, start.x + 80 / p.config.scale, accuracy: 0.0001)
        XCTAssertEqual(p.world.linearVelocity(wheel), SIMD2<Float>(1, 2))
        XCTAssertEqual(p.world.jointCount, 1)
        run(p, seconds: 0.25)
        XCTAssertGreaterThan(abs(p.world.angularVelocity(wheel)), 0.5)
    }

    func testReclassifiesTheSameElementWhenItsBodyChangesKind() throws {
        let v = try view("""
        state soft = false
        Physics {
            Circle().frame(width: 40, height: 40).body(soft ? .soft : .dynamic).id("shape")
        }.frame(width: 200, height: 200)
        """)
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        let shape = try XCTUnwrap(v.element(withId: "shape"))
        for soft in [false, true, false] {
            v.runtime.set("soft", .bool(soft))
            v.updateNow()
            XCTAssertTrue(shape === v.element(withId: "shape"))
            XCTAssertEqual(p.bodies.count, soft ? 0 : 1)
            XCTAssertEqual(p.deformables.count, soft ? 1 : 0)
            XCTAssertEqual(p.index[ObjectIdentifier(shape)] != nil, !soft)
        }
    }
}
