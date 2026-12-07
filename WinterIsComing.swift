// WinterIsComing — snow on your Mac desktop.
// Snow piles up on top of windows, the Dock and the bottom of the screen and flies off when you drag a
// window. Hover over the snow to roll snowballs, push them into each other, drag them with the mouse and
// stack three of them into a snowman. See README.md for the full list.
// Build: swiftc -O WinterIsComing.swift -o WinterIsComing
// Run:   ./WinterIsComing   (a ❄︎ icon appears in the menu bar: pause / snow amount / quit)

import Cocoa
import SpriteKit
import Network

// MARK: - Settings (feel free to tweak)

enum Cfg {
    static var targetFlakes = 260            // number of flakes falling at the same time
    static let colW: CGFloat = 3             // width of one column of the snow height map (px)
    static let windowPileMax: CGFloat = 16   // max snow height on top of a window
    static let groundPileMax: CGFloat = 34   // max snow height at the bottom of the screen
    static let gravity: CGFloat = 900        // gravity for snow sliding off
    static let pollInterval = 1.0 / 30.0     // how often window positions are checked (s)
    static let maxClumps = 900               // max number of falling snow clumps at once
    static let dockPileMax: CGFloat = 18     // max snow height on the Dock
    static let dockPad: CGFloat = 4          // extra width of the Dock pile on each side of the icon area
    static let dockSnowInset: CGFloat = 18   // snow on the Dock stops this far in from its ends (they're rounded)
    static let meltRate: CGFloat = 0.03      // snow melts this many px per second, plus a little more where it's deep
    static let dockTopOffset: CGFloat = -1   // lower it if the snow floats above the Dock, raise it if it sinks in
    static let fallSpeed: CGFloat = 1.5      // falling speed multiplier (1 = original, bigger = faster)
    static let flakesInFront = true          // some of the smallest flakes fall in front of windows, so they can reach the Dock
    static let inFrontFraction: CGFloat = 0.4 // share of the smallest layer that falls in front (0...1)
    static let ballStartRadius: CGFloat = 3  // a new snowball starts this small
    static let ballMaxRadius: CGFloat = 28   // and stops growing at this size
    static let snowmanMeltTime: CGFloat = 25 * 60   // a snowman standing still melts away over this many seconds
    static let maxBalls = 30                 // loose snowballs beyond this are removed, smallest first (snowmen don't count)
    static let elfZone: CGFloat = 260        // width of the area under the menu bar clock that the elf keeps clear
    static let elfReach: CGFloat = 60        // he works on a window whose top is at most this far below the menu bar
    static let elfScale: CGFloat = 1.1       // size of the elf
    static let elfSpeed: CGFloat = 40        // walking speed (px/s)
    static let lightSpacing: CGFloat = 24    // distance between fairy light bulbs
    static let lightSpan: CGFloat = 130      // distance between the points where the wire is "hooked"
    static let lightSag: CGFloat = 14        // how far the wire droops between hooks
    static let lightInset: CGFloat = 14      // keep clear of the window's rounded corners
    static let bulbGlow: CGFloat = 26        // size of a bulb's soft glow
    static let bulbCore: CGFloat = 3.5       // size of a bulb's hot, almost white center
    static let bulbWidth: CGFloat = 6        // width of a glass bulb
    static let bulbLength: CGFloat = 9       // length of a glass bulb
    static let capHeight: CGFloat = 3        // height of the green socket that clips the bulb onto the wire
    static let dockGain: CGFloat = 3.0       // snow landing on the Dock counts this many times more, so it builds up
    static let frostIdleDelay: Double = 120  // seconds without mouse/keyboard before frost starts creeping in
    static let frostMeltTime: CGFloat = 120  // seconds of use to melt full frost (a thin rim is gone in seconds)
    static let frostFullTime: CGFloat = 20 * 60  // seconds away until the frost reaches its full size
    static let frostMaxDepth: CGFloat = 0.38 // how far frost reaches in at most (share of the screen's shorter side)
    static let maxShards = 90                // ice shards when one direction shatters
    static let splatScaleSmall: CGFloat = 2  // a small thrown snowball splats this many times its own size…
    static let splatMaxHeight: CGFloat = 0.7 // …and a max-size one covers this share of the screen's height
    static let throwSpeed: CGFloat = 1000    // fling a snowball faster than this (pt/s) to throw it to a friend
    static let gunMinRadius: CGFloat = 10    // snowballs smaller than this don't count towards a gun's shape
    static let cannonBallRadius: CGFloat = ballMaxRadius * 1.5   // the cannon fires balls bigger than you can roll
    static let fuseTime: CGFloat = 3         // seconds the cannon's fuse burns before it fires
}

// MARK: - Find the Dock (needs Accessibility permission)

@MainActor final class DockTracker {
    private var trusted = false
    private var warned = false
    var lastError = ""

    init() {
        // On first run macOS shows a prompt asking you to grant the permission
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        trusted = AXIsProcessTrustedWithOptions(opts)
    }

    /// Frame of the Dock icon area (global macOS coordinates, origin top-left); nil if unavailable
    func frame() -> CGRect? {
        if !trusted {
            trusted = AXIsProcessTrusted()
            if !trusted {
                if !warned {
                    warned = true
                    print("❄︎ For snow on the Dock: System Settings → Privacy & Security → Accessibility, enable Terminal (or whichever app you run this from), then restart.")
                }
                lastError = "no Accessibility permission"
                return nil
            }
        }
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            lastError = "Dock process not found"
            return nil
        }
        let axApp = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.25)   // never wait long on a busy Dock (e.g. right after waking up)
        var childrenRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(axApp, kAXChildrenAttribute as CFString, &childrenRef)
        guard err == .success, let children = childrenRef as? [AXUIElement] else {
            lastError = "could not read Dock children (AXError \(err.rawValue))"
            return nil
        }
        var roles: [String] = []
        for child in children {
            var roleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef)
            let role = (roleRef as? String) ?? "?"
            roles.append(role)
            guard role == kAXListRole else { continue }
            var posRef: CFTypeRef?
            var sizeRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(child, kAXPositionAttribute as CFString, &posRef) == .success,
                  AXUIElementCopyAttributeValue(child, kAXSizeAttribute as CFString, &sizeRef) == .success,
                  let pv = posRef, let sv = sizeRef,
                  CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { continue }
            var pos = CGPoint.zero
            var sz = CGSize.zero
            AXValueGetValue(pv as! AXValue, .cgPoint, &pos)
            AXValueGetValue(sv as! AXValue, .cgSize, &sz)
            return CGRect(origin: pos, size: sz)
        }
        lastError = "no AXList among Dock children (roles: \(roles))"
        return nil
    }
}

// Three depth layers: far = small, faint, slow; near = big, bright, fast
struct Layer {
    let size: ClosedRange<CGFloat>
    let speed: ClosedRange<CGFloat>
    let alpha: ClosedRange<CGFloat>
    let sway: ClosedRange<CGFloat>
    let wind: CGFloat
    let z: CGFloat
}

let layers: [Layer] = [
    Layer(size: 1.8...3.0, speed: 22...38,  alpha: 0.30...0.50, sway: 5...10,  wind: 0.5, z: 1),
    Layer(size: 3.0...4.8, speed: 40...65,  alpha: 0.60...0.80, sway: 9...16,  wind: 0.8, z: 2),
    Layer(size: 4.8...7.5, speed: 70...105, alpha: 0.85...1.00, sway: 14...24, wind: 1.1, z: 7),
]

@inline(__always) func rnd(_ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat.random(in: a...b) }

// Soft round flake texture: solid center, fading edge
@MainActor func makeFlakeTexture() -> SKTexture {
    let s: CGFloat = 64
    let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        let colors = [
            CGColor(red: 1, green: 1, blue: 1, alpha: 1.0),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.6),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
        ] as CFArray
        let locs: [CGFloat] = [0, 0.45, 1]
        guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) else { return false }
        let c = CGPoint(x: s / 2, y: s / 2)
        ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: s / 2, options: [])
        return true
    }
    return SKTexture(image: img)
}

// Snowball body: lit from the top-left, bluish shade at the bottom-right (this part never rotates)
@MainActor func makeSnowballTexture() -> SKTexture {
    let s: CGFloat = 128
    let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        ctx.addEllipse(in: CGRect(x: 1, y: 1, width: s - 2, height: s - 2))
        ctx.clip()
        let colors = [
            CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 1),
            CGColor(red: 0.94, green: 0.96, blue: 1.00, alpha: 1),
            CGColor(red: 0.68, green: 0.75, blue: 0.88, alpha: 1),
        ] as CFArray
        let locs: [CGFloat] = [0, 0.55, 1]
        guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) else { return false }
        ctx.drawRadialGradient(grad,
                               startCenter: CGPoint(x: s * 0.38, y: s * 0.64), startRadius: 0,
                               endCenter: CGPoint(x: s * 0.5, y: s * 0.5), endRadius: s * 0.55,
                               options: [.drawsAfterEndLocation])
        return true
    }
    return SKTexture(image: img)
}

// A snowball splatted on the glass: packed, lumpy snow with grainy specks and crumbs sprayed outwards.
// R is the core radius in points; the image is 4.8R wide so the outer crumbs fit.
@MainActor func makeSplatTexture(_ R: CGFloat) -> SKTexture {
    let S = (R * 4.8).rounded(.up)
    let img = NSImage(size: NSSize(width: S, height: S), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
                  CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 1),
                  CGColor(red: 0.95, green: 0.97, blue: 1.00, alpha: 1),
                  CGColor(red: 0.84, green: 0.89, blue: 0.97, alpha: 1),
              ] as CFArray, locations: [0, 0.6, 1]) else { return false }
        let c = CGPoint(x: S / 2, y: S / 2)
        var clumps: [(CGPoint, CGFloat)] = []
        for _ in 0..<150 {                                   // the packed mass, densest in the middle
            let a = rnd(0, 2 * .pi), d = R * 1.45 * pow(rnd(0, 1), 0.75)
            clumps.append((CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d), R * rnd(0.14, 0.34) * (1 - 0.45 * d / (R * 1.45))))
        }
        for _ in 0..<8 {                                     // sprays of crumbs, smaller the farther they flew
            let a = rnd(0, 2 * .pi)
            for _ in 0..<Int.random(in: 3...7) {
                let d = R * rnd(1.4, 2.3), aa = a + rnd(-0.12, 0.12)
                clumps.append((CGPoint(x: c.x + cos(aa) * d, y: c.y + sin(aa) * d), R * rnd(0.025, 0.09) * (2.6 - d / R)))
            }
        }
        for _ in 0..<40 {                                    // loose crumbs all around
            let a = rnd(0, 2 * .pi), d = R * rnd(1.3, 2.25)
            clumps.append((CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d), R * rnd(0.02, 0.06)))
        }
        // Edge grit: lots of tiny lumps around the rim so the outline is crumbly, not smooth
        for _ in 0..<160 {
            let a = rnd(0, 2 * .pi), d = R * rnd(1.15, 1.6)
            clumps.append((CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d), R * rnd(0.02, 0.07)))
        }
        func silhouette(_ dx: CGFloat, _ dy: CGFloat) {
            for (q, rr) in clumps { ctx.addEllipse(in: CGRect(x: q.x - rr + dx, y: q.y - rr + dy, width: rr * 2, height: rr * 2)) }
        }
        // One solid mass: a soft blue shadow just below-right, then the snow itself lit from the top-left
        ctx.setFillColor(CGColor(red: 0.55, green: 0.63, blue: 0.78, alpha: 0.35))
        silhouette(R * 0.015, -R * 0.025); ctx.fillPath()
        ctx.saveGState()
        silhouette(0, 0); ctx.clip()
        ctx.drawRadialGradient(grad, startCenter: CGPoint(x: c.x - R * 0.5, y: c.y + R * 0.55), startRadius: 0,
                               endCenter: c, endRadius: R * 1.7, options: [.drawsAfterEndLocation])
        // Packed-snow texture: faint dimples, blue grain and sparkly highlights, all inside the mass
        let soft = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
            CGColor(red: 0.62, green: 0.70, blue: 0.86, alpha: 0.22), CGColor(red: 0.62, green: 0.70, blue: 0.86, alpha: 0),
        ] as CFArray, locations: [0, 1])!
        for _ in 0..<90 {
            let a = rnd(0, 2 * .pi), d = R * 1.3 * pow(rnd(0, 1), 0.6), rr = R * rnd(0.06, 0.2)
            let q = CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d)
            ctx.drawRadialGradient(soft, startCenter: q, startRadius: 0, endCenter: q, endRadius: rr, options: [])
        }
        for _ in 0..<Int(R * R / 12 + 80) {
            let a = rnd(0, 2 * .pi), d = R * 1.6 * rnd(0, 1).squareRoot(), g = rnd(0.4, 1.4)
            let q = CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d)
            let bright = Bool.random()
            ctx.setFillColor(bright ? CGColor(red: 1, green: 1, blue: 1, alpha: 0.9)
                                    : CGColor(red: 0.58, green: 0.67, blue: 0.84, alpha: rnd(0.25, 0.55)))
            ctx.fillEllipse(in: CGRect(x: q.x - g, y: q.y - g, width: g * 2, height: g * 2))
        }
        ctx.restoreGState()
        return true
    }
    return SKTexture(image: img)
}

/// A synthesized ice-shatter sound (WAV): a sharp crack, a burst of breaking ice, then shards tinkling down
func makeShatterWAV() -> Data {
    let sr = 44100.0, n = Int(sr * 1.5)
    var buf = [Double](repeating: 0, count: n)
    var prev = 0.0
    for i in 0..<n {
        let t = Double(i) / sr
        let w = Double.random(in: -1...1), hp = w - prev   // high-passed noise sounds icy and glassy
        prev = w
        let burst = min(1, max(0, t - 0.008) / 0.01) * exp(-max(0, t - 0.018) / 0.14)
        buf[i] = hp * (0.9 * exp(-t / 0.01) + 0.45 * burst) + 0.5 * sin(2 * .pi * 75 * t) * exp(-t / 0.045)
    }
    for _ in 0..<80 {                                       // shards clinking as they fall, thinning out over time
        let start = 0.012 - log(Double.random(in: 0.001...1)) * 0.22
        guard start < 1.3 else { continue }
        let amp = 0.3 * exp(-start / 0.55) * Double.random(in: 0.35...1)
        let f = Double.random(in: 2200...8000), tau = Double.random(in: 0.012...0.08)
        let s0 = Int(start * sr), len = min(n - s0, Int(tau * 6 * sr))
        for j in 0..<max(0, len) {
            let t = Double(j) / sr
            let e = exp(-t / tau) * min(1, t / 0.0004)
            buf[s0 + j] += amp * e * (sin(2 * .pi * f * t) + 0.6 * sin(2 * .pi * f * 1.73 * t) + 0.3 * sin(2 * .pi * f * 2.41 * t))
        }
    }
    return wavData(buf)
}

/// 16-bit mono 44.1 kHz WAV from samples, normalized so the loudest sample is at 90%
func wavData(_ buf: [Double]) -> Data {
    let n = buf.count, peak = max(0.001, buf.map(abs).max() ?? 1)
    var d = Data()
    func u32(_ x: UInt32) { withUnsafeBytes(of: x.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ x: UInt16) { withUnsafeBytes(of: x.littleEndian) { d.append(contentsOf: $0) } }
    d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + n * 2)); d.append(contentsOf: Array("WAVEfmt ".utf8))
    u32(16); u16(1); u16(1); u32(44100); u32(88200); u16(2); u16(16)
    d.append(contentsOf: Array("data".utf8)); u32(UInt32(n * 2))
    for v in buf { u16(UInt16(bitPattern: Int16(max(-1, min(1, v / peak * 0.9)) * 32767))) }
    return d
}

/// Machine-gun shot: a punchy, muffled "pok" with a little thump
func makeGunshotWAV() -> Data {
    let sr = 44100.0, n = Int(sr * 0.25)
    var buf = [Double](repeating: 0, count: n), lp = 0.0
    for i in 0..<n {
        let t = Double(i) / sr
        lp += (Double.random(in: -1...1) - lp) * 0.35          // softened noise: snow, not gunpowder
        let f = 150 * exp(-t * 18) + 55
        buf[i] = lp * 1.6 * exp(-t / 0.028) + 0.9 * sin(2 * .pi * f * t) * exp(-t / 0.04)
    }
    return wavData(buf)
}

/// A lit fuse: hissing with little crackles, one second long
func makeSizzleWAV() -> Data {
    let sr = 44100.0, n = Int(sr * Double(Cfg.fuseTime))
    var buf = [Double](repeating: 0, count: n), prev = 0.0, pop = 0.0
    for i in 0..<n {
        let t = Double(i) / sr
        let w = Double.random(in: -1...1), hp = w - prev
        prev = w
        if Double.random(in: 0...1) < 0.0015 { pop = Double.random(in: 0.6...1.4) }   // a crackle
        pop *= 0.985
        let env = min(1, t / 0.03) * (0.75 + 0.25 * sin(t * 37))
        buf[i] = hp * (0.35 * env + pop)
    }
    return wavData(buf)
}

/// Cannon shot: a deep boom that rumbles away
func makeBoomWAV() -> Data {
    let sr = 44100.0, n = Int(sr * 1.6)
    var buf = [Double](repeating: 0, count: n), lp = 0.0, prev = 0.0
    for i in 0..<n {
        let t = Double(i) / sr
        let w = Double.random(in: -1...1)
        lp += (w - lp) * 0.06
        let f = 70 * exp(-t * 2) + 32
        buf[i] = lp * 5 * exp(-t / 0.35) * min(1, t / 0.003)
            + 0.9 * sin(2 * .pi * f * t) * exp(-t / 0.4)
            + 0.5 * (w - prev) * exp(-t / 0.02)                 // the crack at the start
        prev = w
    }
    return wavData(buf)
}

@MainActor let gunshotSounds: [NSSound] = (0..<3).compactMap { _ in NSSound(data: makeGunshotWAV()) }
@MainActor let sizzleSound = NSSound(data: makeSizzleWAV())
@MainActor let boomSound = NSSound(data: makeBoomWAV())

/// A few takes of the shatter sound, so breaking ice doesn't sound the same every time (built on first use)
@MainActor let shatterSounds: [NSSound] = (0..<3).compactMap { _ in NSSound(data: makeShatterWAV()) }

// Little grey-blue specks on top of the body; this layer rotates so you can see the ball roll
@MainActor func makeSpeckTexture() -> SKTexture {
    let s: CGFloat = 128
    let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        ctx.addEllipse(in: CGRect(x: 6, y: 6, width: s - 12, height: s - 12))
        ctx.clip()
        for _ in 0..<30 {
            let d = rnd(3, 8)
            ctx.setFillColor(CGColor(red: 0.66, green: 0.73, blue: 0.87, alpha: rnd(0.25, 0.55)))
            ctx.fillEllipse(in: CGRect(x: rnd(6, s - 14), y: rnd(6, s - 14), width: d, height: d))
        }
        return true
    }
    return SKTexture(image: img)
}

// Glass bulb of a string light: wide near the socket, tapering to a rounded tip that points down.
// Drawn in white and grey so it can be tinted any color; the darker edge makes the glass look round.
@MainActor func makeBulbTexture() -> SKTexture {
    let w: CGFloat = 32, h: CGFloat = 48
    let img = NSImage(size: NSSize(width: w, height: h), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: w * 0.5, y: 1))                                        // tip (bottom)
        path.addCurve(to: CGPoint(x: w - 1, y: h * 0.62),
                      control1: CGPoint(x: w * 0.80, y: h * 0.10), control2: CGPoint(x: w - 1, y: h * 0.36))
        path.addCurve(to: CGPoint(x: w * 0.5, y: h - 1),                                // base (top, at the socket)
                      control1: CGPoint(x: w - 1, y: h * 0.88), control2: CGPoint(x: w * 0.80, y: h - 1))
        path.addCurve(to: CGPoint(x: 1, y: h * 0.62),
                      control1: CGPoint(x: w * 0.20, y: h - 1), control2: CGPoint(x: 1, y: h * 0.88))
        path.addCurve(to: CGPoint(x: w * 0.5, y: 1),
                      control1: CGPoint(x: 1, y: h * 0.36), control2: CGPoint(x: w * 0.20, y: h * 0.10))
        path.closeSubpath()
        ctx.addPath(path)
        ctx.clip()
        let colors = [
            CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 1.0),
            CGColor(red: 0.92, green: 0.92, blue: 0.92, alpha: 0.95),
            CGColor(red: 0.55, green: 0.55, blue: 0.55, alpha: 0.9),
        ] as CFArray
        let locs: [CGFloat] = [0, 0.5, 1]
        guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) else { return false }
        ctx.drawRadialGradient(grad,
                               startCenter: CGPoint(x: w * 0.5, y: h * 0.45), startRadius: 0,
                               endCenter: CGPoint(x: w * 0.5, y: h * 0.5), endRadius: h * 0.6,
                               options: [.drawsAfterEndLocation])
        // a small shine on the glass, top left
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
        ctx.fillEllipse(in: CGRect(x: w * 0.22, y: h * 0.55, width: w * 0.16, height: h * 0.22))
        return true
    }
    return SKTexture(image: img)
}

// MARK: - Snowball

@MainActor final class Snowball {
    let node = SKNode()
    let body: SKSpriteNode
    let specks: SKSpriteNode
    var x: CGFloat = 0
    var y: CGFloat = 0
    var r: CGFloat = Cfg.ballStartRadius
    weak var pile: Pile?         // the surface it rests on (nil while falling, dragged or stacked)
    weak var below: Snowball?    // the ball it is stacked on (snowman), if any
    var falling = false
    var dragging = false
    var vel = CGVector.zero
    var decor: SKNode?           // snowman face / scarf / buttons drawn on this ball
    var look: (face: Int, outfit: Int)?   // on a snowman's head: which face and outfit it wears
    var name: String?                     // on a snowman's head: its name
    var said: [String] = []               // on a snowman's head: what it said when it was built
    var r0: CGFloat = 0                   // size when it became part of a snowman (melting shrinks it from here)
    var puddle: SKShapeNode?              // on a snowman's bottom ball: the meltwater around its base
    var dripIn: CGFloat = 0               // seconds until the next drop of meltwater
    var lastWords = false                 // on a snowman's head: has it said goodbye yet
    var carried = false          // bottom ball of a whole snowman that is being carried or falling in one piece
    weak var gun: Gun?           // the hidden ball a gun's ammo stacks on
    var fired = false            // shot out of a gun (so another gun's magazine doesn't catch it)
    var placed = false           // set down on purpose beside another ball (rolling it clears this)

    init(body bodyTex: SKTexture, specks speckTex: SKTexture) {
        body = SKSpriteNode(texture: bodyTex)
        specks = SKSpriteNode(texture: speckTex)
        specks.zPosition = 0.1
        specks.zRotation = rnd(0, 6.28)
        node.zPosition = 6.5
        node.addChild(body)
        node.addChild(specks)
    }

    func layout() {
        node.position = CGPoint(x: x, y: y)
        let d = CGSize(width: r * 2, height: r * 2)
        body.size = d
        specks.size = d
    }

    func drop(vel v: CGVector) {
        falling = true
        dragging = false
        pile = nil
        below = nil
        vel = v
    }
}

// MARK: - Snow guns

/// A gun sculpted out of packed snow, drawn facing right with the ground at y = 0. Points are in the image's own
/// coordinates (points, bottom-left origin): where the ammo sits, where shots leave and where the fuse is.
struct SnowGunArt {
    let image: NSImage
    let seat: CGPoint
    let muzzle: CGPoint
    let fuse: CGPoint
}

func makeSnowGunArt(cannon: Bool, width W: CGFloat) -> SnowGunArt {
    let uw: CGFloat = 300, uh: CGFloat = cannon ? 220 : 170       // design units
    let u = W / uw, H = uh * u
    let barrelT = CGAffineTransform(translationX: 165, y: 105).rotated(by: .pi * 25 / 180)
    let seat = cannon ? CGPoint(x: 49, y: 41) : CGPoint(x: 105, y: 133)
    let muzzle = cannon ? CGPoint(x: 120, y: 0).applying(barrelT) : CGPoint(x: 296, y: 83)
    let fuse = cannon ? CGPoint(x: -48, y: 34).applying(barrelT) : .zero
    let img = NSImage(size: NSSize(width: W, height: H), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        ctx.scaleBy(x: u, y: u)
        let space = CGColorSpaceCreateDeviceRGB()
        let grad = CGGradient(colorsSpace: space, colors: [
            CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 1),
            CGColor(red: 0.95, green: 0.97, blue: 1.00, alpha: 1),
            CGColor(red: 0.79, green: 0.84, blue: 0.92, alpha: 1),
        ] as CFArray, locations: [0, 0.55, 1])!
        let deep = CGColor(red: 0.52, green: 0.60, blue: 0.74, alpha: 0.85)

        /// One chiselled block of packed snow: shaded body, carved facets, grain, a bright bevel on the lit edges and a soft rim
        func ice(_ p: CGPath, facets: Int = 5) {
            let bb = p.boundingBox
            ctx.saveGState()
            ctx.addPath(p); ctx.clip()
            ctx.drawLinearGradient(grad, start: CGPoint(x: bb.minX, y: bb.maxY), end: CGPoint(x: bb.maxX, y: bb.minY),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            for _ in 0..<facets {                                  // flat facets left by the chisel
                let a = CGPoint(x: rnd(bb.minX, bb.maxX), y: rnd(bb.minY, bb.maxY))
                let tri = CGMutablePath()
                tri.move(to: a)
                tri.addLine(to: CGPoint(x: a.x + rnd(-1, 1) * bb.width * 0.6, y: a.y + rnd(-1, 1) * bb.height * 0.6))
                tri.addLine(to: CGPoint(x: a.x + rnd(-1, 1) * bb.width * 0.6, y: a.y + rnd(-1, 1) * bb.height * 0.6))
                tri.closeSubpath()
                ctx.addPath(tri)
                ctx.setFillColor(Bool.random() ? CGColor(red: 1, green: 1, blue: 1, alpha: rnd(0.2, 0.45))
                                               : CGColor(red: 0.55, green: 0.63, blue: 0.78, alpha: rnd(0.06, 0.14)))
                ctx.fillPath()
                ctx.addPath(tri)
                ctx.setStrokeColor(CGColor(red: 0.62, green: 0.69, blue: 0.82, alpha: 0.22))
                ctx.setLineWidth(0.6)
                ctx.strokePath()
            }
            for _ in 0..<Int(bb.width * bb.height / 40) {           // snow grain
                let g = rnd(0.35, 0.9)
                ctx.setFillColor(CGColor(red: 0.58, green: 0.66, blue: 0.80, alpha: rnd(0.2, 0.45)))
                ctx.fillEllipse(in: CGRect(x: rnd(bb.minX, bb.maxX) - g, y: rnd(bb.minY, bb.maxY) - g, width: g * 2, height: g * 2))
            }
            for (dx, dy, c) in [(1.4, -1.4, CGColor(red: 1, green: 1, blue: 1, alpha: 1)),          // lit bevel (top-left)
                                (-1.4, 1.4, CGColor(red: 0.6, green: 0.67, blue: 0.8, alpha: 0.55))] as [(CGFloat, CGFloat, CGColor)] {
                ctx.saveGState()
                ctx.translateBy(x: dx, y: dy)
                ctx.addPath(p)
                ctx.setStrokeColor(c)
                ctx.setLineWidth(2.2)
                ctx.strokePath()
                ctx.restoreGState()
            }
            ctx.restoreGState()
            ctx.addPath(p)
            ctx.setStrokeColor(deep)
            ctx.setLineWidth(1.1)
            ctx.strokePath()
        }
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, cut c: CGFloat = 0) -> CGPath {
            guard c > 0 else { return CGPath(rect: CGRect(x: x, y: y, width: w, height: h), transform: nil) }
            let p = CGMutablePath()                                // chamfered corners, like cut stone
            p.addLines(between: [CGPoint(x: x + c, y: y), CGPoint(x: x + w - c, y: y), CGPoint(x: x + w, y: y + c),
                                 CGPoint(x: x + w, y: y + h - c), CGPoint(x: x + w - c, y: y + h), CGPoint(x: x + c, y: y + h),
                                 CGPoint(x: x, y: y + h - c), CGPoint(x: x, y: y + c)])
            p.closeSubpath()
            return p
        }
        func poly(_ pts: [CGPoint], _ t: CGAffineTransform = .identity) -> CGPath {
            let p = CGMutablePath()
            p.addLines(between: pts, transform: t)
            p.closeSubpath()
            return p
        }
        func slot(_ p: CGPath) {                                    // a groove carved into the snow
            ctx.addPath(p)
            ctx.setFillColor(CGColor(red: 0.55, green: 0.62, blue: 0.76, alpha: 0.7))
            ctx.fillPath()
            ctx.saveGState(); ctx.translateBy(x: 0.8, y: -0.8)
            ctx.addPath(p); ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.6)); ctx.setLineWidth(0.8); ctx.strokePath()
            ctx.restoreGState()
        }
        func glint(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat) {      // a little sparkle on the snow
            let p = CGMutablePath()
            p.move(to: CGPoint(x: x - s, y: y)); p.addLine(to: CGPoint(x: x + s, y: y))
            p.move(to: CGPoint(x: x, y: y - s)); p.addLine(to: CGPoint(x: x, y: y + s))
            ctx.addPath(p); ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95)); ctx.setLineWidth(1); ctx.strokePath()
            ctx.fillEllipse(in: CGRect(x: x - 1.2, y: y - 1.2, width: 2.4, height: 2.4))
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))

        if !cannon {
            // Tripod (the far leg first)
            ice(poly([CGPoint(x: 104, y: 58), CGPoint(x: 112, y: 58), CGPoint(x: 114, y: 0), CGPoint(x: 106, y: 0)]), facets: 2)
            ice(poly([CGPoint(x: 92, y: 60), CGPoint(x: 101, y: 56), CGPoint(x: 46, y: 0), CGPoint(x: 34, y: 0)]), facets: 3)
            ice(poly([CGPoint(x: 120, y: 56), CGPoint(x: 129, y: 60), CGPoint(x: 186, y: 0), CGPoint(x: 174, y: 0)]), facets: 3)
            ice(rect(28, 0, 22, 5, cut: 2), facets: 1); ice(rect(170, 0, 22, 5, cut: 2), facets: 1); ice(rect(101, 0, 18, 4, cut: 1.5), facets: 1)
            ice(rect(86, 50, 50, 16, cut: 4), facets: 3)                                   // cradle
            // Spade grips and thumb trigger at the back
            ice(rect(40, 64, 9, 40, cut: 3), facets: 2)
            ice(rect(36, 98, 28, 8, cut: 3), facets: 1)
            ice(rect(36, 62, 28, 7, cut: 3), facets: 1)
            ice(rect(52, 79, 10, 9, cut: 2), facets: 1)
            // Receiver, feed cover, sights
            ice(rect(60, 60, 92, 46, cut: 7), facets: 7)
            slot(rect(72, 70, 50, 4, cut: 2)); slot(rect(72, 80, 34, 3, cut: 1.5))
            ice(rect(118, 66, 12, 10, cut: 2), facets: 1)                                  // charging handle
            ice(rect(66, 104, 80, 11, cut: 4), facets: 3)
            ice(poly([CGPoint(x: 138, y: 114), CGPoint(x: 146, y: 114), CGPoint(x: 145, y: 127), CGPoint(x: 140, y: 127)]), facets: 1)
            // Barrel jacket with cooling slots, barrel, flash hider, front sight
            ice(rect(150, 70, 102, 26, cut: 6), facets: 6)
            for i in 0..<7 { slot(rect(160 + CGFloat(i) * 12.5, 76, 6, 14, cut: 3)) }
            ice(rect(252, 77, 30, 12, cut: 3), facets: 2)
            ice(rect(280, 72, 16, 22, cut: 4), facets: 2)
            slot(rect(284, 76, 8, 3, cut: 1)); slot(rect(284, 87, 8, 3, cut: 1))
            ice(poly([CGPoint(x: 238, y: 95), CGPoint(x: 245, y: 95), CGPoint(x: 244, y: 108), CGPoint(x: 239, y: 108)]), facets: 1)
            // The magazine hopper on top, where the snowballs go
            ice(poly([CGPoint(x: 80, y: 114), CGPoint(x: 130, y: 114), CGPoint(x: 140, y: 133), CGPoint(x: 70, y: 133)]), facets: 4)
            slot(rect(82, 122, 46, 3, cut: 1.5))
            glint(96, 102, 4); glint(205, 93, 5); glint(132, 130, 3.5); glint(70, 100, 3)
        } else {
            // A car wheel under the carriage (behind it, clear of the barrel): darker tyre with tread, flat rim
            let hub = CGPoint(x: 165, y: 38)
            func disc(_ r: CGFloat) -> CGPath { CGPath(ellipseIn: CGRect(x: hub.x - r, y: hub.y - r, width: r * 2, height: r * 2), transform: nil) }
            ice(disc(38), facets: 4)
            ctx.addPath(disc(38)); ctx.setFillColor(CGColor(red: 0.30, green: 0.35, blue: 0.45, alpha: 0.5)); ctx.fillPath()
            for i in 0..<24 {
                let a = CGFloat(i) * .pi / 12
                let tread = CGMutablePath()
                tread.move(to: CGPoint(x: hub.x + cos(a) * 33.5, y: hub.y + sin(a) * 33.5))
                tread.addLine(to: CGPoint(x: hub.x + cos(a) * 37.5, y: hub.y + sin(a) * 37.5))
                ctx.addPath(tread); ctx.setStrokeColor(CGColor(red: 0.28, green: 0.32, blue: 0.42, alpha: 0.7)); ctx.setLineWidth(2); ctx.strokePath()
            }
            ice(disc(25), facets: 2)
            ctx.addPath(disc(25)); ctx.setFillColor(CGColor(red: 0.45, green: 0.50, blue: 0.60, alpha: 0.16)); ctx.fillPath()
            ctx.addPath(disc(21)); ctx.setStrokeColor(CGColor(red: 0.6, green: 0.67, blue: 0.8, alpha: 0.5)); ctx.setLineWidth(1); ctx.strokePath()
            for i in 0..<5 {                                    // lug nuts
                let a = CGFloat(i) * 2 * .pi / 5 + .pi / 2
                slot(CGPath(ellipseIn: CGRect(x: hub.x + cos(a) * 11 - 1.8, y: hub.y + sin(a) * 11 - 1.8, width: 3.6, height: 3.6), transform: nil))
            }
            ice(disc(6), facets: 0)                              // centre cap
            // Trail of the carriage, reaching back to the ground
            ice(poly([CGPoint(x: 42, y: 0), CGPoint(x: 66, y: 0), CGPoint(x: 140, y: 80), CGPoint(x: 136, y: 96), CGPoint(x: 122, y: 96)]), facets: 4)
            ice(poly([CGPoint(x: 126, y: 77), CGPoint(x: 202, y: 77), CGPoint(x: 198, y: 100), CGPoint(x: 132, y: 110)]), facets: 4)   // cheek, resting on the wheel
            // Barrel: cascabel knob, tapered body with reinforcing bands and a swelled muzzle, aimed 25° up
            let t = barrelT
            ice(CGPath(ellipseIn: CGRect(x: -86, y: -9, width: 18, height: 18), transform: [t]), facets: 1)
            ice(poly([CGPoint(x: -72, y: -5), CGPoint(x: -60, y: -6), CGPoint(x: -60, y: 6), CGPoint(x: -72, y: 5)], t), facets: 1)
            ice(poly([CGPoint(x: -62, y: -21), CGPoint(x: 108, y: -13), CGPoint(x: 108, y: 13), CGPoint(x: -62, y: 21)], t), facets: 8)
            for x in [-48, -10, 30, 70] as [CGFloat] {
                let h = 21 - (x + 62) / 170 * 8 + 2.5
                ice(poly([CGPoint(x: x, y: -h), CGPoint(x: x + 7, y: -h), CGPoint(x: x + 7, y: h), CGPoint(x: x, y: h)], t), facets: 1)
            }
            ice(poly([CGPoint(x: 100, y: -17), CGPoint(x: 120, y: -16), CGPoint(x: 120, y: 16), CGPoint(x: 100, y: 17)], t), facets: 2)
            slot(poly([CGPoint(x: 118, y: -7), CGPoint(x: 121, y: -7), CGPoint(x: 121, y: 7), CGPoint(x: 118, y: 7)], t))   // the bore
            ice(poly([CGPoint(x: -52, y: 20), CGPoint(x: -44, y: 20), CGPoint(x: -44, y: 26), CGPoint(x: -52, y: 26)], t), facets: 1)  // vent
            // Fuse (string, so not ice)
            let f0 = CGPoint(x: -48, y: 25).applying(t)
            let fp = CGMutablePath(); fp.move(to: f0); fp.addQuadCurve(to: fuse, control: CGPoint(x: f0.x + 7, y: f0.y + 6))
            ctx.addPath(fp); ctx.setStrokeColor(CGColor(red: 0.35, green: 0.25, blue: 0.15, alpha: 1)); ctx.setLineWidth(2); ctx.strokePath()
            // The ammo crate behind the cannon, where the snowballs go
            ice(rect(20, 0, 58, 41, cut: 3), facets: 4)
            for y in [13, 27] as [CGFloat] { slot(rect(22, y, 54, 1.6)) }
            ice(rect(17, 37, 64, 5, cut: 2), facets: 1)
            glint(140, 140, 5); glint(120, 105, 4); glint(205, 72, 3.5); glint(30, 34, 3)
        }
        return true
    }
    return SnowGunArt(image: img, seat: CGPoint(x: seat.x * u, y: seat.y * u),
                     muzzle: CGPoint(x: muzzle.x * u, y: muzzle.y * u), fuse: CGPoint(x: fuse.x * u, y: fuse.y * u))
}

/// A machine gun or cannon sculpted from snow, standing on a snow surface. Snowballs stacked on it are its ammo.
@MainActor final class Gun {
    enum Kind { case machineGun, cannon }
    let kind: Kind
    let dir: CGFloat               // +1 fires to the right, -1 to the left
    var x: CGFloat                 // middle of the gun
    weak var pile: Pile?
    let node = SKNode()            // at the gun's bottom-middle
    let art: SKSpriteNode          // the snow sculpture, mirrored when dir is -1
    let info: SnowGunArt
    let mag: Snowball              // invisible ball the ammo stacks on, kept at the magazine's seat
    var lit = false
    var size: CGSize { info.image.size }

    init(kind: Kind, x: CGFloat, width: CGFloat, dir: CGFloat, pile: Pile?, mag: Snowball) {
        self.kind = kind
        self.x = x
        self.dir = dir
        self.pile = pile
        self.mag = mag
        info = makeSnowGunArt(cannon: kind == .cannon, width: width)
        art = SKSpriteNode(texture: SKTexture(image: info.image))
        art.size = info.image.size
        art.anchorPoint = CGPoint(x: 0.5, y: 0)
        art.xScale = dir
        node.zPosition = 6.45      // just behind the snowballs, so the ammo sits on top of it
        node.addChild(art)
        mag.r = 0
    }

    /// A point on the art (image coordinates, facing right) in the gun node's coordinates
    func local(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - size.width / 2) * dir, y: p.y) }
}

// MARK: - Flake

@MainActor final class Flake {
    let node: SKSpriteNode
    var vel = CGVector.zero
    var size: CGFloat = 4
    var swayAmp: CGFloat = 0
    var swayFreq: CGFloat = 1
    var phase: CGFloat = 0
    var windFactor: CGFloat = 1
    var inFront = false          // true = falls in front of windows (ignores them), lands on Dock / ground
    var isClump = false          // true = clump sliding off a surface (affected by gravity)
    var ignoreID = -1            // don't land right back on the surface it came from
    var ignoreUntil: CGFloat = 0

    init(texture: SKTexture) { node = SKSpriteNode(texture: texture) }
}

// MARK: - Snow pile (a height map drawn as a smooth white mound)

@MainActor final class Pile {
    var minX: CGFloat
    var topY: CGFloat
    let width: CGFloat
    let maxH: CGFloat
    var h: [CGFloat]
    var caps: [CGFloat]          // max height per column, tapering at both ends so it looks rounded
    var occ: [Bool]              // whether this column is hidden behind a window in front
    let body = SKShapeNode()
    let shade = SKShapeNode()
    var dirty = false

    init(minX: CGFloat, topY: CGFloat, width: CGFloat, maxH: CGFloat, parent: SKNode) {
        self.minX = minX
        self.topY = topY
        self.width = width
        self.maxH = maxH
        let n = max(1, Int((width / Cfg.colW).rounded(.up)))
        h = Array(repeating: 0, count: n)
        occ = Array(repeating: false, count: n)
        caps = (0..<n).map { i in
            let edgeDist = min(CGFloat(i) + 0.5, CGFloat(n - i) - 0.5) * Cfg.colW
            let t = min(1, edgeDist / (maxH * 2.2))
            return maxH * t.squareRoot()
        }
        body.fillColor = NSColor(calibratedWhite: 1, alpha: 0.97)
        body.strokeColor = .clear
        body.lineWidth = 0
        body.zPosition = 5
        // light blue-grey layer underneath, like a shadow
        shade.fillColor = NSColor(calibratedRed: 0.70, green: 0.78, blue: 0.92, alpha: 0.9)
        shade.strokeColor = .clear
        shade.lineWidth = 0
        shade.zPosition = 4
        shade.position = CGPoint(x: 0, y: -1.5)
        parent.addChild(shade)
        parent.addChild(body)
    }

    var count: Int { h.count }
    var total: CGFloat { h.reduce(0, +) }

    func col(at x: CGFloat) -> Int? {
        let c = Int((x - minX) / Cfg.colW)
        return (c >= 0 && c < count) ? c : nil
    }
    func colX(_ c: Int) -> CGFloat { minX + (CGFloat(c) + 0.5) * Cfg.colW }
    func surface(_ c: Int) -> CGFloat { topY + h[c] }

    func add(at c: Int, amount: CGFloat) {
        let spread: [(Int, CGFloat)] = [(0, 1), (-1, 0.75), (1, 0.75), (-2, 0.45), (2, 0.45), (-3, 0.2), (3, 0.2)]
        for (o, w) in spread {
            let i = c + o
            guard i >= 0, i < count, !occ[i] else { continue }
            h[i] = min(caps[i], h[i] + amount * w)
        }
        dirty = true
    }

    // let snow slump sideways where the slope is too steep
    func relax() -> Bool {
        guard count > 1 else { return false }
        var moved = false
        for i in 0..<(count - 1) where !occ[i] && !occ[i + 1] {
            let d = h[i] - h[i + 1]
            if abs(d) > 1.0 {
                let m = (abs(d) - 1.0) * 0.3 * (d > 0 ? 1 : -1)
                h[i] = max(0, min(caps[i], h[i] - m))
                h[i + 1] = max(0, min(caps[i + 1], h[i + 1] + m))
                if abs(m) > 0.02 { moved = true }
            }
        }
        return moved
    }

    func clear() {
        for i in 0..<count { h[i] = 0 }
        dirty = true
    }

    func redraw() {
        guard dirty else { return }
        dirty = relax()
        if total < 0.5 {
            body.path = nil
            shade.path = nil
            return
        }
        let p = CGMutablePath()
        p.move(to: CGPoint(x: minX, y: topY))
        for c in 0..<count { p.addLine(to: CGPoint(x: colX(c), y: topY + h[c])) }
        p.addLine(to: CGPoint(x: minX + width, y: topY))
        p.closeSubpath()
        body.path = p
        shade.path = p
    }

    func remove() {
        body.removeFromParent()
        shade.removeFromParent()
    }
}

// MARK: - Fairy lights

/// One bulb of a string of lights: a small glass bulb clipped onto the wire by a green socket, lighting up
/// the window around it. Each bulb hangs at a slightly different angle and swings a little, like a real string.
@MainActor final class Bulb {
    let node = SKNode()          // sits where the socket clips onto the wire; rotates so the bulb can swing
    let halo: SKSpriteNode       // wide, faint light spilling onto the window
    let glow: SKSpriteNode       // tighter glow around the glass
    let glass: SKSpriteNode      // the colored glass
    let core: SKSpriteNode       // hot, almost white center where the filament is
    let cap: SKSpriteNode        // little green plastic socket
    let phase = rnd(0, 6.28)
    let speed = rnd(0.6, 1.4)    // slow, gentle breathing
    let tilt = rnd(-0.28, 0.28)  // resting angle
    var pos = CGPoint.zero
    private var flickerAt: CGFloat = -1   // next moment this bulb flickers
    private var flickerEnd: CGFloat = 0

    init(glowTexture: SKTexture, glassTexture: SKTexture, color: NSColor) {
        let L = Cfg.bulbLength, W = Cfg.bulbWidth
        let mid = CGPoint(x: 0, y: -Cfg.capHeight - L * 0.5 + 0.5)   // center of the glass, just below the socket

        halo = SKSpriteNode(texture: glowTexture)
        halo.color = color
        halo.colorBlendFactor = 1
        halo.size = CGSize(width: Cfg.bulbGlow * 2, height: Cfg.bulbGlow * 2)
        halo.position = mid

        glow = SKSpriteNode(texture: glowTexture)
        glow.color = color.blended(withFraction: 0.15, of: .white) ?? color
        glow.colorBlendFactor = 1
        glow.size = CGSize(width: Cfg.bulbGlow, height: Cfg.bulbGlow)
        glow.position = mid
        glow.zPosition = 0.05

        glass = SKSpriteNode(texture: glassTexture)
        glass.color = color
        glass.colorBlendFactor = 1
        glass.size = CGSize(width: W, height: L)
        glass.position = mid
        glass.zPosition = 0.1

        core = SKSpriteNode(texture: glowTexture)
        core.color = color.blended(withFraction: 0.7, of: .white) ?? .white
        core.colorBlendFactor = 1
        core.size = CGSize(width: Cfg.bulbCore, height: Cfg.bulbCore * 1.3)
        core.position = CGPoint(x: 0, y: mid.y + 0.5)
        core.zPosition = 0.15

        cap = SKSpriteNode(color: NSColor(calibratedRed: 0.07, green: 0.20, blue: 0.10, alpha: 1),
                           size: CGSize(width: W * 0.7, height: Cfg.capHeight))
        cap.position = CGPoint(x: 0, y: -Cfg.capHeight * 0.5)
        cap.zPosition = 0.2

        for n in [halo, glow, glass, core, cap] { node.addChild(n) }
        node.zRotation = tilt
    }

    /// reveal goes 0 → 1 as the bulb lights up after being hung
    func twinkle(_ t: CGFloat, reveal: CGFloat) {
        // Real bulbs mostly glow steadily, breathing just a little...
        var k = 0.9 + 0.06 * sin(t * speed + phase) + 0.04 * sin(t * speed * 2.7 + phase * 1.3)
        // ...and every now and then one flickers for a moment
        if flickerAt < 0 { flickerAt = t + rnd(2, 15) }
        if t >= flickerAt {
            flickerEnd = t + rnd(0.06, 0.2)
            flickerAt = t + rnd(6, 22)
        }
        if t < flickerEnd { k *= rnd(0.3, 0.65) }
        halo.alpha = 0.22 * k * reveal
        glow.alpha = 0.6 * k * reveal
        core.alpha = k * reveal
        glass.alpha = 0.45 + 0.55 * k * reveal   // unlit glass is still faintly visible
    }

    /// The middle of the glass in scene coordinates (used to hide bulbs behind other windows)
    var center: CGPoint {
        let d = Cfg.capHeight + Cfg.bulbLength * 0.5
        return CGPoint(x: pos.x + d * sin(node.zRotation), y: pos.y - d * cos(node.zRotation))
    }
}

/// A string of fairy lights hanging just below the top edge of one window
@MainActor final class LightString {
    // Warm, slightly softened colors, like classic glass Christmas bulbs
    static let colors: [NSColor] = [
        NSColor(calibratedRed: 0.95, green: 0.18, blue: 0.15, alpha: 1),   // red
        NSColor(calibratedRed: 1.00, green: 0.60, blue: 0.15, alpha: 1),   // amber
        NSColor(calibratedRed: 0.15, green: 0.72, blue: 0.35, alpha: 1),   // green
        NSColor(calibratedRed: 0.22, green: 0.45, blue: 0.98, alpha: 1),   // blue
        NSColor(calibratedRed: 1.00, green: 0.84, blue: 0.45, alpha: 1),   // warm white
    ]
    let node = SKNode()
    let wire = SKShapeNode()
    var bulbs: [Bulb] = []
    var rect = CGRect.null
    var hungAt: CGFloat = 0      // when this string was hung up
    var swing: CGFloat = 0       // extra droop while it bounces
    var sway: CGFloat = 0        // sideways swing of the bulbs
    static let swingTime: CGFloat = 1.4

    func animating(_ t: CGFloat) -> Bool { t - hungAt < LightString.swingTime }

    /// Just after being hung, the string bounces and the bulbs swing, then settle down (a damped wobble)
    func updateSwing(_ t: CGFloat) {
        let tau = t - hungAt
        guard tau < LightString.swingTime else { swing = 0; sway = 0; return }
        let e = exp(-4.0 * tau)
        swing = 0.9 * e * sin(13 * tau)
        sway = 3.5 * e * sin(9.5 * tau)
    }

    /// Bulbs light up one after another from left to right as the string is hung
    func reveal(_ i: Int, _ t: CGFloat) -> CGFloat {
        max(0, min(1, (t - hungAt - CGFloat(i) * 0.015) / 0.08))
    }

    init(parent: SKNode) {
        wire.strokeColor = NSColor(calibratedRed: 0.08, green: 0.18, blue: 0.10, alpha: 0.9)   // dark green cord
        wire.lineWidth = 1.5
        node.zPosition = 5.5
        node.addChild(wire)
        parent.addChild(node)
    }

    /// Height of the wire at x: it droops between hooks like a real string of lights
    func wireY(_ x: CGFloat) -> CGFloat {
        let x0 = rect.minX + Cfg.lightInset
        let w = max(1, rect.width - 2 * Cfg.lightInset)
        let span = w / max(1, (w / Cfg.lightSpan).rounded())
        let f = max(0, min(1, ((x - x0) / span).truncatingRemainder(dividingBy: 1)))
        return rect.maxY - 3 - Cfg.lightSag * (1 + swing) * sin(.pi * f)
    }

    /// Follow the window; new bulbs are only made when its width changes
    func place(in r: CGRect, texture: SKTexture, glassTexture: SKTexture) {
        let w = max(0, r.width - 2 * Cfg.lightInset)
        let count = max(2, Int(w / Cfg.lightSpacing))
        rect = r
        if bulbs.count != count {
            for b in bulbs { b.node.removeFromParent() }
            bulbs = (0..<count).map {
                Bulb(glowTexture: texture, glassTexture: glassTexture, color: LightString.colors[$0 % LightString.colors.count])
            }
            for b in bulbs { node.addChild(b.node) }
        }
        for (i, b) in bulbs.enumerated() {
            let x = r.minX + Cfg.lightInset + (CGFloat(i) + 0.5) * w / CGFloat(bulbs.count)
            let dx = sway * (0.6 + 0.4 * sin(b.phase))      // each bulb swings a little differently
            b.pos = CGPoint(x: x + dx, y: wireY(x) + 0.5)   // the socket clips onto the wire
            b.node.position = b.pos
            b.node.zRotation = b.tilt + sway * 0.07          // the bulb swings with the string
        }
    }

    /// Redraw the wire and hide the parts that are behind a window in front
    func applyVisibility(hidden: (CGPoint) -> Bool) {
        let p = CGMutablePath()
        var pen = false
        var x = rect.minX + Cfg.lightInset * 0.5
        while x <= rect.maxX - Cfg.lightInset * 0.5 {
            let pt = CGPoint(x: x, y: wireY(x))
            if hidden(pt) { pen = false }
            else if pen { p.addLine(to: pt) }
            else { p.move(to: pt); pen = true }
            x += 4
        }
        wire.path = p
        for b in bulbs { b.node.isHidden = hidden(b.center) }
    }

    func remove() { node.removeFromParent() }
}

// MARK: - Snowman looks
// Every snowman gets a random face and a random outfit, so no two look quite the same.
// An outfit is a hat, something around the neck, something on the back, something in the hand and face extras.
// Add your own: write a new case in face(_:) or outfit(_:) and raise faceCount / outfitCount.

enum Hat {
    case none
    case topHat(NSColor, band: NSColor, holly: Bool)
    case beanie(NSColor, cuff: NSColor, pompom: NSColor)
    case santa
    case earmuffs(NSColor, band: NSColor)
    case bowler(NSColor)
    case crown
    case wizard(NSColor)
    case pirate
    case viking
    case chef
    case party(NSColor, dots: NSColor)
    case cowboy(NSColor)
    case propeller
    case gradCap
    case witch
    case antlers
    case halo
    case unicorn
    case flowerCrown
    case trafficCone
    case jester
    case astronaut
    case sailor
}

enum Neck {
    case none
    case scarf(NSColor, stripes: NSColor?)
    case bowTie(NSColor)
    case necktie(NSColor)
    case bandana(NSColor)
    case pearls
    case lights
    case bells
    case lei
    case medal
    case ruff
}

enum Back {
    case none
    case cape(NSColor, edge: NSColor)
    case royalCape
    case wings
    case fur
}

enum HandItem {
    case none
    case wand
    case candyCane
    case balloon(NSColor)
    case broom
    case lollipop(NSColor)
    case cutlass
    case spoon
    case lantern
    case flag(NSColor)
    case scroll
}

enum FaceExtra {
    case mustache(NSColor)
    case beard(NSColor)
    case eyepatch
    case monocle
    case glasses
    case redNose
}

struct Outfit {
    var hat: Hat = .none
    var neck: Neck = .none
    var buttons: NSColor? = nil      // nil = coal
    var mittens: NSColor? = nil
    var back: Back = .none
    var item: HandItem = .none
    var extras: [FaceExtra] = []
}

@MainActor enum SnowmanLook {
    static let coal = NSColor(calibratedWhite: 0.08, alpha: 1)
    static let carrotColor = NSColor(calibratedRed: 0.96, green: 0.52, blue: 0.13, alpha: 1)
    static let pink = NSColor(calibratedRed: 1.00, green: 0.45, blue: 0.55, alpha: 1)
    static let blushColor = NSColor(calibratedRed: 1.00, green: 0.50, blue: 0.55, alpha: 0.45)
    static let mouthDark = NSColor(calibratedRed: 0.25, green: 0.05, blue: 0.08, alpha: 1)
    static let white = NSColor(calibratedWhite: 1, alpha: 1)
    static let gold = NSColor(calibratedRed: 1.00, green: 0.78, blue: 0.20, alpha: 1)
    static let wood = NSColor(calibratedRed: 0.55, green: 0.36, blue: 0.20, alpha: 1)
    static let silver = NSColor(calibratedRed: 0.78, green: 0.80, blue: 0.84, alpha: 1)
    static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
        NSColor(calibratedRed: r, green: g, blue: b, alpha: a)
    }

    // MARK: Drawing helpers

    @discardableResult
    static func dot(_ p: SKNode, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ c: NSColor? = nil) -> SKShapeNode {
        let n = SKShapeNode(circleOfRadius: max(0.6, r))
        n.fillColor = c ?? coal
        n.strokeColor = .clear
        n.position = CGPoint(x: x, y: y)
        p.addChild(n)
        return n
    }

    @discardableResult
    static func fill(_ p: SKNode, _ path: CGPath, _ c: NSColor, outline: NSColor? = nil, width: CGFloat = 1) -> SKShapeNode {
        let n = SKShapeNode(path: path)
        n.fillColor = c
        n.strokeColor = outline ?? .clear
        n.lineWidth = max(0.6, width)
        p.addChild(n)
        return n
    }

    @discardableResult
    static func stroke(_ p: SKNode, _ path: CGPath, _ c: NSColor, _ w: CGFloat) -> SKShapeNode {
        let n = SKShapeNode(path: path)
        n.strokeColor = c
        n.fillColor = .clear
        n.lineWidth = max(0.8, w)
        n.lineCap = .round
        n.lineJoin = .round
        p.addChild(n)
        return n
    }

    @discardableResult
    static func box(_ p: SKNode, _ r: CGRect, _ c: NSColor, corner: CGFloat = 0) -> SKShapeNode {
        let n = SKShapeNode(rect: r, cornerRadius: corner)
        n.fillColor = c
        n.strokeColor = .clear
        p.addChild(n)
        return n
    }

    @discardableResult
    static func oval(_ p: SKNode, _ r: CGRect, _ c: NSColor) -> SKShapeNode {
        let n = SKShapeNode(ellipseIn: r)
        n.fillColor = c
        n.strokeColor = .clear
        p.addChild(n)
        return n
    }

    static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    /// Arc drawn counterclockwise from a0 to a1 (angles in radians, 0 = right, π/2 = up)
    static func arc(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ a0: CGFloat, _ a1: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.addArc(center: pt(cx, cy), radius: r, startAngle: a0, endAngle: a1, clockwise: false)
        return p
    }

    static func line(_ a: CGPoint, _ b: CGPoint) -> CGPath {
        let p = CGMutablePath()
        p.move(to: a)
        p.addLine(to: b)
        return p
    }

    static func poly(_ pts: [CGPoint], closed: Bool = true) -> CGPath {
        let p = CGMutablePath()
        p.addLines(between: pts)
        if closed { p.closeSubpath() }
        return p
    }

    static func heart(_ cx: CGFloat, _ cy: CGFloat, _ s: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: pt(cx, cy - s * 0.9))
        p.addCurve(to: pt(cx - s, cy + s * 0.15), control1: pt(cx - s * 0.4, cy - s * 0.5), control2: pt(cx - s, cy - s * 0.3))
        p.addArc(center: pt(cx - s * 0.5, cy + s * 0.15), radius: s * 0.5, startAngle: .pi, endAngle: 0, clockwise: true)
        p.addArc(center: pt(cx + s * 0.5, cy + s * 0.15), radius: s * 0.5, startAngle: .pi, endAngle: 0, clockwise: true)
        p.addCurve(to: pt(cx, cy - s * 0.9), control1: pt(cx + s, cy - s * 0.3), control2: pt(cx + s * 0.4, cy - s * 0.5))
        p.closeSubpath()
        return p
    }

    static func star(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, points: Int = 5, inner: CGFloat = 0.45) -> CGPath {
        var pts: [CGPoint] = []
        for k in 0..<(points * 2) {
            let a = CGFloat.pi / 2 + CGFloat(k) * .pi / CGFloat(points)
            let rr = k % 2 == 0 ? r : r * inner
            pts.append(pt(cx + cos(a) * rr, cy + sin(a) * rr))
        }
        return poly(pts)
    }

    static func spiral(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, turns: CGFloat = 2.5) -> CGPath {
        var pts: [CGPoint] = []
        let n = 40
        for k in 0...n {
            let f = CGFloat(k) / CGFloat(n)
            let a = f * turns * 2 * .pi
            pts.append(pt(cx + cos(a) * r * f, cy + sin(a) * r * f))
        }
        return poly(pts, closed: false)
    }

    /// A little five-petal flower
    static func flower(_ p: SKNode, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ c: NSColor) {
        for k in 0..<5 {
            let a = CGFloat(k) * 2 * .pi / 5
            dot(p, x + cos(a) * r * 0.55, y + sin(a) * r * 0.55, r * 0.45, c)
        }
        dot(p, x, y, r * 0.35, gold)
    }

    // MARK: Little animations

    static func forever(_ n: SKNode, _ a: [SKAction]) {
        for x in a { x.timingMode = .easeInEaseOut }
        n.run(.repeatForever(.sequence(a)))
    }
    static func twinkle(_ n: SKNode, _ d: TimeInterval) {
        n.run(.sequence([.wait(forDuration: Double.random(in: 0...d)),
                         .repeatForever(.sequence([.fadeAlpha(to: 0.25, duration: d), .fadeAlpha(to: 1, duration: d)]))]))
    }
    static func bob(_ n: SKNode, _ dy: CGFloat, _ d: TimeInterval) {
        forever(n, [.moveBy(x: 0, y: dy, duration: d), .moveBy(x: 0, y: -dy, duration: d)])
    }
    static func swing(_ n: SKNode, _ a: CGFloat, _ d: TimeInterval) {
        let base = n.zRotation
        forever(n, [.rotate(toAngle: base + a, duration: d, shortestUnitArc: true),
                    .rotate(toAngle: base - a, duration: d, shortestUnitArc: true)])
    }
    static func pulse(_ n: SKNode, _ s: CGFloat, _ d: TimeInterval) {
        forever(n, [.scale(to: s, duration: d), .scale(to: 1, duration: d)])
    }

    // MARK: Face parts (head center is 0,0 and its radius is R)

    static let eyeX: CGFloat = 0.3, eyeY: CGFloat = 0.22

    static func coalEyes(_ h: SKNode, _ R: CGFloat, size k: CGFloat = 1) {
        for sx in [-1.0, 1.0] as [CGFloat] { dot(h, sx * R * eyeX, R * eyeY, R * 0.09 * k) }
    }

    /// Round coal eye with a little white shine
    static func sparkleEye(_ h: SKNode, _ R: CGFloat, _ sx: CGFloat, size k: CGFloat = 1) {
        dot(h, sx * R * eyeX, R * eyeY, R * 0.12 * k)
        dot(h, sx * R * eyeX - R * 0.035 * k, R * eyeY + R * 0.04 * k, R * 0.04 * k, white)
    }
    static func sparkleEyes(_ h: SKNode, _ R: CGFloat, size k: CGFloat = 1) {
        sparkleEye(h, R, -1, size: k)
        sparkleEye(h, R, 1, size: k)
    }

    /// Closed, smiling eye: ^
    static func happyEye(_ h: SKNode, _ R: CGFloat, _ sx: CGFloat) {
        stroke(h, arc(sx * R * eyeX, R * (eyeY - 0.06), R * 0.11, 0.4, .pi - 0.4), coal, R * 0.06)
    }

    /// Closed, sleepy eye: ‿
    static func sleepyEye(_ h: SKNode, _ R: CGFloat, _ sx: CGFloat) {
        stroke(h, arc(sx * R * eyeX, R * (eyeY + 0.06), R * 0.11, .pi + 0.4, 2 * .pi - 0.4), coal, R * 0.06)
    }

    static func googlyEyes(_ h: SKNode, _ R: CGFloat) {
        let look = pt(rnd(-0.05, 0.05) * R, rnd(-0.05, 0.03) * R)   // every googly snowman looks somewhere else
        for sx in [-1.0, 1.0] as [CGFloat] {
            let ring = dot(h, sx * R * eyeX, R * eyeY, R * 0.15, white)
            ring.strokeColor = coal
            ring.lineWidth = max(0.8, R * 0.03)
            dot(h, sx * R * eyeX + look.x, R * eyeY + look.y, R * 0.07)
        }
    }

    static func heartEyes(_ h: SKNode, _ R: CGFloat) {
        for sx in [-1.0, 1.0] as [CGFloat] {
            let e = SKNode()
            e.position = pt(sx * R * eyeX, R * eyeY)
            fill(e, heart(0, 0, R * 0.12), rgb(0.88, 0.12, 0.22))
            h.addChild(e)
            pulse(e, 1.12, 0.35)
        }
    }

    static func starEyes(_ h: SKNode, _ R: CGFloat) {
        for sx in [-1.0, 1.0] as [CGFloat] {
            fill(h, star(sx * R * eyeX, R * eyeY, R * 0.15), gold, outline: rgb(0.6, 0.4, 0.05), width: R * 0.02)
        }
    }

    static func spiralEyes(_ h: SKNode, _ R: CGFloat) {
        for sx in [-1.0, 1.0] as [CGFloat] {
            let n = SKNode()
            n.position = pt(sx * R * eyeX, R * eyeY)
            stroke(n, spiral(0, 0, R * 0.13), coal, R * 0.035)
            n.run(.repeatForever(.rotate(byAngle: -sx * 2 * .pi, duration: 1.6)))
            h.addChild(n)
        }
    }

    static func sunglasses(_ h: SKNode, _ R: CGFloat) {
        for sx in [-1.0, 1.0] as [CGFloat] {
            box(h, CGRect(x: sx * R * eyeX - R * 0.2, y: R * (eyeY - 0.12), width: R * 0.4, height: R * 0.24), coal, corner: R * 0.08)
            dot(h, sx * R * eyeX - R * 0.1, R * (eyeY + 0.04), R * 0.035, rgb(1, 1, 1, 0.6))
        }
        stroke(h, line(pt(-R * 0.1, R * (eyeY + 0.04)), pt(R * 0.1, R * (eyeY + 0.04))), coal, R * 0.05)
    }

    /// Eyes half closed: -_-
    static func flatEyes(_ h: SKNode, _ R: CGFloat) {
        for sx in [-1.0, 1.0] as [CGFloat] {
            let c = pt(sx * R * eyeX, R * eyeY)
            let p = CGMutablePath()
            p.addArc(center: c, radius: R * 0.09, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
            p.closeSubpath()
            fill(h, p, coal)
            stroke(h, line(pt(c.x - R * 0.14, c.y), pt(c.x + R * 0.14, c.y)), coal, R * 0.05)
        }
    }

    /// Half-closed eyes glancing to one side
    static func sideEyes(_ h: SKNode, _ R: CGFloat) {
        let look: CGFloat = Bool.random() ? 1 : -1
        for sx in [-1.0, 1.0] as [CGFloat] {
            let c = pt(sx * R * eyeX + look * R * 0.05, R * (eyeY - 0.02))
            let p = CGMutablePath()
            p.addArc(center: c, radius: R * 0.1, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
            p.closeSubpath()
            fill(h, p, coal)
            stroke(h, line(pt(sx * R * eyeX - R * 0.15, c.y + R * 0.01), pt(sx * R * eyeX + R * 0.15, c.y + R * 0.01)), coal, R * 0.05)
        }
    }

    /// Big shiny cartoon eyes
    static func bigShinyEyes(_ h: SKNode, _ R: CGFloat) {
        for sx in [-1.0, 1.0] as [CGFloat] {
            let x = sx * R * eyeX
            oval(h, CGRect(x: x - R * 0.14, y: R * (eyeY - 0.17), width: R * 0.28, height: R * 0.36), coal)
            dot(h, x - R * 0.05, R * (eyeY + 0.07), R * 0.06, white)
            dot(h, x + R * 0.05, R * (eyeY - 0.07), R * 0.03, white)
        }
    }

    /// tilt > 0: angry (inner ends down), tilt < 0: worried (inner ends up), 0: raised in surprise
    static func brows(_ h: SKNode, _ R: CGFloat, tilt: CGFloat) {
        for sx in [-1.0, 1.0] as [CGFloat] {
            let y = R * (eyeY + 0.2)
            if tilt == 0 {
                stroke(h, arc(sx * R * eyeX, R * (eyeY + 0.08), R * 0.16, 0.6, .pi - 0.6), coal, R * 0.045)
            } else {
                stroke(h, line(pt(sx * R * 0.14, y - tilt * R * 0.08), pt(sx * R * 0.44, y + tilt * R * 0.08)), coal, R * 0.06)
            }
        }
    }

    static func blush(_ h: SKNode, _ R: CGFloat) {
        for sx in [-1.0, 1.0] as [CGFloat] {
            oval(h, CGRect(x: sx * R * 0.52 - R * 0.13, y: -R * 0.12, width: R * 0.26, height: R * 0.16), blushColor)
        }
    }

    static func tears(_ h: SKNode, _ R: CGFloat) {
        for sx in [-1.0, 1.0] as [CGFloat] {
            let x = sx * R * 0.46
            let p = CGMutablePath()
            p.move(to: pt(x, R * 0.12))
            p.addQuadCurve(to: pt(x, -R * 0.08), control: pt(x + sx * R * 0.12, -R * 0.02))
            p.addQuadCurve(to: pt(x, R * 0.12), control: pt(x - sx * R * 0.1, -R * 0.02))
            let t = fill(h, p, rgb(0.45, 0.70, 1.0, 0.9))
            forever(t, [.moveBy(x: 0, y: -R * 0.08, duration: 0.5), .moveBy(x: 0, y: R * 0.08, duration: 0.01)])
        }
    }

    /// Carrot nose; dir = 1 points right, -1 left; droop tips it downwards
    static func carrot(_ h: SKNode, _ R: CGFloat, length: CGFloat = 0.75, dir: CGFloat = 1, droop: CGFloat = 0) {
        let n = SKNode()
        n.name = "nose"
        n.xScale = dir
        n.zRotation = -droop * dir
        n.position = pt(0, -R * 0.03)
        fill(n, poly([pt(R * 0.02, R * 0.09), pt(R * length, 0), pt(R * 0.02, -R * 0.09)]), carrotColor)
        for k in 1...2 {   // a couple of little ridges make it look like a real carrot
            let x = R * length * CGFloat(k) * 0.3
            let half = R * 0.09 * (1 - x / (R * length))
            stroke(n, line(pt(x, half * 0.9), pt(x + R * 0.03, half * 0.2)), rgb(0.80, 0.38, 0.08), R * 0.025)
        }
        h.addChild(n)
    }

    static func buttonNose(_ h: SKNode, _ R: CGFloat, _ c: NSColor) {
        let n = SKNode()
        n.name = "nose"
        dot(n, 0, -R * 0.02, R * 0.1, c)
        dot(n, -R * 0.03, R * 0.01, R * 0.03, rgb(1, 1, 1, 0.6))
        h.addChild(n)
    }

    /// The classic mouth: a curve of little coal pieces
    static func coalSmile(_ h: SKNode, _ R: CGFloat) {
        for k in 0..<5 {
            let a = CGFloat.pi * (1.2 + 0.15 * CGFloat(k))
            dot(h, cos(a) * R * 0.42, sin(a) * R * 0.42 - R * 0.05, R * 0.05)
        }
    }

    static func grin(_ h: SKNode, _ R: CGFloat, width w: CGFloat = 1) {
        stroke(h, arc(0, -R * 0.08, R * 0.32 * w, .pi + 0.55, 2 * .pi - 0.55), coal, R * 0.065)
    }

    /// Wide open, laughing mouth with a tongue
    static func laugh(_ h: SKNode, _ R: CGFloat) {
        let p = CGMutablePath()
        p.addArc(center: pt(0, -R * 0.2), radius: R * 0.3, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
        p.closeSubpath()
        fill(h, p, mouthDark)
        oval(h, CGRect(x: -R * 0.14, y: -R * 0.47, width: R * 0.28, height: R * 0.16), pink)
    }

    static func ohMouth(_ h: SKNode, _ R: CGFloat, size k: CGFloat = 1) {
        let o = oval(h, CGRect(x: -R * 0.09 * k, y: -R * (0.33 + 0.11 * k), width: R * 0.18 * k, height: R * 0.22 * k), mouthDark)
        o.strokeColor = coal
        o.lineWidth = max(0.8, R * 0.03)
    }

    static func smirk(_ h: SKNode, _ R: CGFloat) {
        stroke(h, arc(R * 0.08, -R * 0.12, R * 0.24, .pi * 1.35, .pi * 1.92), coal, R * 0.06)
    }

    static func frown(_ h: SKNode, _ R: CGFloat) {
        stroke(h, arc(0, -R * 0.58, R * 0.26, .pi * 0.25, .pi * 0.75), coal, R * 0.065)
    }

    static func flatMouth(_ h: SKNode, _ R: CGFloat) {
        stroke(h, line(pt(-R * 0.17, -R * 0.33), pt(R * 0.17, -R * 0.33)), coal, R * 0.055)
    }

    static func wavyMouth(_ h: SKNode, _ R: CGFloat) {
        var pts: [CGPoint] = []
        for k in 0...6 { pts.append(pt(-R * 0.24 + R * 0.08 * CGFloat(k), -R * 0.32 + (k % 2 == 0 ? 0 : R * 0.05))) }
        stroke(h, poly(pts, closed: false), coal, R * 0.05)
    }

    static func tongueOut(_ h: SKNode, _ R: CGFloat) {
        box(h, CGRect(x: R * 0.02, y: -R * 0.5, width: R * 0.17, height: R * 0.2), pink, corner: R * 0.08)
        grin(h, R)
    }

    static func kiss(_ h: SKNode, _ R: CGFloat) {
        dot(h, 0, -R * 0.3, R * 0.075, rgb(0.90, 0.25, 0.35))
        let hp = fill(h, heart(R * 0.32, -R * 0.38, R * 0.07), rgb(0.95, 0.30, 0.40))
        forever(hp, [.moveBy(x: R * 0.06, y: R * 0.1, duration: 0.8), .moveBy(x: -R * 0.06, y: -R * 0.1, duration: 0.8)])
    }

    static func buckTeeth(_ h: SKNode, _ R: CGFloat) {
        grin(h, R)
        for x in [-0.085, 0.005] as [CGFloat] {
            let t = box(h, CGRect(x: R * x, y: -R * 0.52, width: R * 0.08, height: R * 0.13), white, corner: R * 0.02)
            t.strokeColor = coal
            t.lineWidth = max(0.6, R * 0.02)
        }
    }

    static func fangs(_ h: SKNode, _ R: CGFloat) {
        grin(h, R)
        for sx in [-1.0, 1.0] as [CGFloat] {
            let x = sx * R * 0.12, y = -R * 0.375
            let f = fill(h, poly([pt(x - R * 0.05, y), pt(x + R * 0.05, y), pt(x, y - R * 0.14)]), white)
            f.strokeColor = coal
            f.lineWidth = max(0.5, R * 0.015)
        }
    }

    static func toothyGrin(_ h: SKNode, _ R: CGFloat) {
        let p = CGMutablePath()
        p.move(to: pt(-R * 0.32, -R * 0.2))
        p.addLine(to: pt(R * 0.32, -R * 0.2))
        p.addArc(center: pt(0, -R * 0.2), radius: R * 0.32, startAngle: 0, endAngle: .pi, clockwise: true)
        p.closeSubpath()
        fill(h, p, white, outline: coal, width: R * 0.04)
        stroke(h, line(pt(-R * 0.29, -R * 0.32), pt(R * 0.29, -R * 0.32)), coal, R * 0.025)
        for x in [-0.2, -0.07, 0.07, 0.2] as [CGFloat] {
            stroke(h, line(pt(R * x, -R * 0.2), pt(R * x, -R * 0.44)), coal, R * 0.025)
        }
    }

    /// A cute "w" mouth
    static func catMouth(_ h: SKNode, _ R: CGFloat) {
        for sx in [-1.0, 1.0] as [CGFloat] {
            stroke(h, arc(sx * R * 0.07, -R * 0.27, R * 0.07, .pi, 2 * .pi), coal, R * 0.045)
        }
    }

    // MARK: Faces

    nonisolated static let faceCount = 24

    static func face(_ i: Int, on h: SKNode, R: CGFloat) {
        let dir: CGFloat = Bool.random() ? 1 : -1      // carrot points left or right
        let red = rgb(0.85, 0.15, 0.18)
        switch i {
        case 0:   // classic
            coalEyes(h, R); carrot(h, R, dir: dir); coalSmile(h, R)
        case 1:   // cheerful
            sparkleEyes(h, R); carrot(h, R, length: 0.6, dir: dir); grin(h, R); blush(h, R)
        case 2:   // laughing
            happyEye(h, R, -1); happyEye(h, R, 1); carrot(h, R, length: 0.6, dir: dir); laugh(h, R)
        case 3:   // winking
            dot(h, -R * eyeX, R * eyeY, R * 0.1); happyEye(h, R, 1); carrot(h, R, length: 0.7, dir: dir); smirk(h, R)
        case 4:   // sleepy
            sleepyEye(h, R, -1); sleepyEye(h, R, 1); carrot(h, R, length: 0.65, dir: dir, droop: 0.35); ohMouth(h, R, size: 0.7)
        case 5:   // surprised
            sparkleEyes(h, R, size: 1.25); brows(h, R, tilt: 0); carrot(h, R, length: 0.5, dir: dir); ohMouth(h, R)
        case 6:   // grumpy
            coalEyes(h, R); brows(h, R, tilt: 1); carrot(h, R, length: 0.7, dir: dir, droop: 0.2); frown(h, R)
        case 7:   // shy
            coalEyes(h, R, size: 0.8); blush(h, R); buttonNose(h, R, pink); grin(h, R, width: 0.6)
        case 8:   // cool
            sunglasses(h, R); carrot(h, R, length: 0.8, dir: dir); smirk(h, R)
        case 9:   // in love
            heartEyes(h, R); carrot(h, R, length: 0.6, dir: dir); grin(h, R); blush(h, R)
        case 10:  // silly
            googlyEyes(h, R); carrot(h, R, length: 0.9, dir: dir); tongueOut(h, R)
        case 11:  // worried
            coalEyes(h, R); brows(h, R, tilt: -1); carrot(h, R, length: 0.6, dir: dir, droop: 0.15); wavyMouth(h, R)
        case 12:  // blowing a kiss
            happyEye(h, R, -1); happyEye(h, R, 1); blush(h, R); buttonNose(h, R, red); kiss(h, R)
        case 13:  // goofy
            googlyEyes(h, R); buttonNose(h, R, red); laugh(h, R)
        case 14:  // starstruck
            starEyes(h, R); carrot(h, R, length: 0.65, dir: dir); laugh(h, R)
        case 15:  // dizzy (the spirals spin)
            spiralEyes(h, R); carrot(h, R, length: 0.6, dir: dir, droop: 0.3); wavyMouth(h, R)
        case 16:  // laughing so hard it cries
            happyEye(h, R, -1); happyEye(h, R, 1); tears(h, R); carrot(h, R, length: 0.6, dir: dir); laugh(h, R)
        case 17:  // unimpressed
            flatEyes(h, R); carrot(h, R, length: 0.7, dir: dir); flatMouth(h, R)
        case 18:  // buck teeth
            sparkleEyes(h, R, size: 0.9); carrot(h, R, length: 0.55, dir: dir); buckTeeth(h, R); blush(h, R)
        case 19:  // vampire
            sparkleEyes(h, R); brows(h, R, tilt: 1); carrot(h, R, length: 0.6, dir: dir); fangs(h, R)
        case 20:  // big toothy grin
            coalEyes(h, R, size: 1.1); brows(h, R, tilt: 0); carrot(h, R, length: 0.7, dir: dir); toothyGrin(h, R)
        case 21:  // mismatched eyes
            sparkleEye(h, R, -1, size: 1.3); dot(h, R * eyeX, R * eyeY, R * 0.06); carrot(h, R, length: 0.8, dir: dir); tongueOut(h, R)
        case 22:  // cute
            bigShinyEyes(h, R); blush(h, R); buttonNose(h, R, pink); catMouth(h, R)
        default:  // side-eye
            sideEyes(h, R); carrot(h, R, length: 0.7, dir: dir); smirk(h, R)
        }
    }

    static func extra(_ e: FaceExtra, on h: SKNode, R: CGFloat) {
        let n = SKNode()
        n.zPosition = 0.2
        switch e {
        case .mustache(let c):
            for sx in [-1.0, 1.0] as [CGFloat] {
                let side = SKNode()
                side.xScale = sx
                let p = CGMutablePath()
                p.move(to: pt(0, -R * 0.1))
                p.addQuadCurve(to: pt(R * 0.36, -R * 0.13), control: pt(R * 0.18, -R * 0.02))
                p.addQuadCurve(to: pt(R * 0.46, R * 0.0), control: pt(R * 0.5, -R * 0.16))      // curl
                p.addQuadCurve(to: pt(R * 0.3, -R * 0.24), control: pt(R * 0.45, -R * 0.28))
                p.addQuadCurve(to: pt(0, -R * 0.2), control: pt(R * 0.15, -R * 0.2))
                p.closeSubpath()
                fill(side, p, c)
                n.addChild(side)
            }
        case .beard(let c):
            let p = CGMutablePath()
            p.move(to: pt(-R * 0.78, -R * 0.02))
            p.addQuadCurve(to: pt(0, -R * 1.75), control: pt(-R * 0.85, -R * 1.0))
            p.addQuadCurve(to: pt(R * 0.78, -R * 0.02), control: pt(R * 0.85, -R * 1.0))
            p.addQuadCurve(to: pt(-R * 0.78, -R * 0.02), control: pt(0, -R * 0.75))
            p.closeSubpath()
            fill(n, p, c)
            let shade = c.blended(withFraction: 0.2, of: .black) ?? c
            for x in [-0.4, -0.15, 0.1, 0.35] as [CGFloat] {
                let q = CGMutablePath()
                q.move(to: pt(R * x, -R * 0.6))
                q.addQuadCurve(to: pt(R * x * 0.4, -R * 1.4), control: pt(R * (x + 0.1), -R * 1.0))
                stroke(n, q, shade, R * 0.03)
            }
        case .eyepatch:
            stroke(n, line(pt(-R * 0.95, R * 0.38), pt(R * 0.9, R * 0.68)), coal, R * 0.04)
            oval(n, CGRect(x: -R * eyeX - R * 0.17, y: R * eyeY - R * 0.15, width: R * 0.34, height: R * 0.3), coal)
        case .monocle:
            let ring = dot(n, R * eyeX, R * eyeY, R * 0.17, rgb(0.8, 0.9, 1.0, 0.25))
            ring.strokeColor = gold
            ring.lineWidth = max(0.8, R * 0.035)
            let q = CGMutablePath()
            q.move(to: pt(R * (eyeX + 0.12), R * (eyeY - 0.12)))
            q.addQuadCurve(to: pt(R * 0.55, -R * 0.95), control: pt(R * 0.7, -R * 0.3))
            stroke(n, q, gold, R * 0.02)
        case .glasses:
            for sx in [-1.0, 1.0] as [CGFloat] {
                let ring = dot(n, sx * R * eyeX, R * eyeY, R * 0.17, rgb(0.8, 0.9, 1.0, 0.2))
                ring.strokeColor = rgb(0.2, 0.2, 0.25)
                ring.lineWidth = max(0.8, R * 0.04)
            }
            stroke(n, arc(0, R * (eyeY - 0.03), R * 0.13, 0.6, .pi - 0.6), rgb(0.2, 0.2, 0.25), R * 0.035)
        case .redNose:
            h.children.filter { $0.name == "nose" }.forEach { $0.removeFromParent() }
            let glow = dot(n, 0, -R * 0.02, R * 0.3, rgb(1, 0.2, 0.2, 0.25))
            pulse(glow, 1.35, 0.6)
            dot(n, 0, -R * 0.02, R * 0.15, rgb(0.92, 0.08, 0.1))
            dot(n, -R * 0.05, R * 0.03, R * 0.045, rgb(1, 1, 1, 0.7))
        }
        h.addChild(n)
    }

    // MARK: Outfits

    nonisolated static let outfitCount = 32

    static func outfit(_ i: Int) -> Outfit {
        let red = rgb(0.82, 0.16, 0.18), green = rgb(0.13, 0.55, 0.30), blue = rgb(0.20, 0.42, 0.85)
        let yellow = rgb(1.0, 0.80, 0.25), purple = rgb(0.52, 0.28, 0.72), teal = rgb(0.10, 0.62, 0.62)
        let pinkC = rgb(0.95, 0.50, 0.68), black = rgb(0.10, 0.10, 0.12), grey = rgb(0.45, 0.45, 0.50)
        let brown = rgb(0.45, 0.30, 0.18), navy = rgb(0.12, 0.18, 0.40), orange = rgb(1.0, 0.50, 0.10)
        let ginger = rgb(0.85, 0.42, 0.15), beardWhite = rgb(0.96, 0.96, 0.98)
        switch i {
        case 0:  return Outfit(hat: .topHat(black, band: red, holly: true), neck: .scarf(red, stripes: nil))
        case 1:  return Outfit(hat: .beanie(red, cuff: white, pompom: white), neck: .scarf(green, stripes: white), mittens: red)
        case 2:  return Outfit(hat: .santa, buttons: red, mittens: red, item: .candyCane, extras: [.beard(beardWhite), .mustache(beardWhite)])
        case 3:  return Outfit(hat: .topHat(black, band: grey, holly: false), neck: .bowTie(red), extras: [.monocle, .mustache(black)])
        case 4:  return Outfit(hat: .earmuffs(pinkC, band: grey), neck: .scarf(blue, stripes: white), mittens: pinkC, item: .lollipop(pinkC))
        case 5:  return Outfit(hat: .bowler(black), neck: .bowTie(green), extras: [.mustache(brown)])
        case 6:  return Outfit(hat: .beanie(blue, cuff: yellow, pompom: yellow), neck: .scarf(yellow, stripes: blue), buttons: blue, mittens: blue)
        case 7:  return Outfit(hat: .crown, neck: .pearls, buttons: gold, back: .royalCape, item: .wand)
        case 8:  return Outfit(neck: .scarf(red, stripes: nil))
        case 9:  return Outfit(hat: .beanie(green, cuff: red, pompom: red), neck: .scarf(red, stripes: green), buttons: red, mittens: green, item: .candyCane)
        case 10: return Outfit(hat: .topHat(purple, band: teal, holly: false), neck: .scarf(teal, stripes: purple), mittens: teal, item: .lantern)
        case 11: return Outfit(hat: .earmuffs(white, band: red), neck: .bowTie(red), buttons: red, mittens: white)
        case 12: return Outfit(hat: .wizard(navy), back: .cape(purple, edge: gold), item: .wand, extras: [.beard(beardWhite), .mustache(beardWhite)])
        case 13: return Outfit(hat: .pirate, neck: .bandana(red), item: .cutlass, extras: [.eyepatch])
        case 14: return Outfit(hat: .viking, back: .fur, extras: [.beard(ginger), .mustache(ginger)])
        case 15: return Outfit(hat: .chef, neck: .bandana(red), item: .spoon, extras: [.mustache(black)])
        case 16: return Outfit(hat: .party(pinkC, dots: yellow), neck: .lights, item: .balloon(red))
        case 17: return Outfit(hat: .cowboy(brown), neck: .bandana(blue), mittens: brown, extras: [.mustache(brown)])
        case 18: return Outfit(hat: .propeller, neck: .scarf(red, stripes: yellow), item: .lollipop(teal), extras: [.glasses])
        case 19: return Outfit(hat: .gradCap, neck: .necktie(blue), item: .scroll, extras: [.glasses])
        case 20: return Outfit(hat: .witch, back: .cape(black, edge: purple), item: .broom)
        case 21: return Outfit(hat: .antlers, neck: .bells, mittens: brown, extras: [.redNose])
        case 22: return Outfit(hat: .halo, neck: .pearls, back: .wings)
        case 23: return Outfit(hat: .unicorn, neck: .lei, item: .balloon(purple))
        case 24: return Outfit(hat: .flowerCrown, neck: .lei, mittens: yellow, item: .lollipop(orange))
        case 25: return Outfit(hat: .trafficCone, neck: .necktie(orange), item: .lantern, extras: [.mustache(black)])
        case 26: return Outfit(hat: .jester, neck: .ruff, buttons: gold, item: .flag(purple))
        case 27: return Outfit(hat: .astronaut, neck: .medal, mittens: white, item: .flag(red))
        case 28: return Outfit(hat: .sailor, neck: .necktie(navy), buttons: navy, extras: [.mustache(black)])
        case 29: return Outfit(neck: .bowTie(red), buttons: red, back: .cape(black, edge: red))
        case 30: return Outfit(neck: .medal, mittens: blue, back: .cape(red, edge: gold))
        default: return Outfit(hat: .topHat(green, band: red, holly: true), neck: .scarf(red, stripes: white), mittens: red, item: .lantern)
        }
    }

    // MARK: Hats

    static func hat(_ hat: Hat, on h: SKNode, R: CGFloat) {
        let n = SKNode()
        n.zPosition = 0.3
        n.zRotation = rnd(-0.1, 0.1)    // hats sit a little crooked
        switch hat {
        case .none:
            return

        case .topHat(let c, let band, let holly):
            box(n, CGRect(x: -R * 0.5, y: R * 0.8, width: R, height: R * 0.9), c, corner: R * 0.05)
            box(n, CGRect(x: -R * 0.5, y: R * 0.86, width: R, height: R * 0.17), band)
            box(n, CGRect(x: -R * 0.38, y: R * 1.5, width: R * 0.12, height: R * 0.12), rgb(1, 1, 1, 0.15))   // shine
            box(n, CGRect(x: -R * 0.8, y: R * 0.72, width: R * 1.6, height: R * 0.16), c, corner: R * 0.07)
            if holly {
                for a in [-0.5, 0.5] as [CGFloat] {
                    let leaf = oval(n, CGRect(x: -R * 0.03, y: -R * 0.07, width: R * 0.3, height: R * 0.14), rgb(0.1, 0.5, 0.2))
                    leaf.position = pt(R * 0.25, R * 0.95)
                    leaf.zRotation = a
                }
                for (x, y) in [(0.24, 0.98), (0.31, 0.93), (0.22, 0.9)] as [(CGFloat, CGFloat)] {
                    dot(n, R * x, R * y, R * 0.05, rgb(0.9, 0.1, 0.15))
                }
            }

        case .beanie(let c, let cuff, let pom):
            let dome = CGMutablePath()
            dome.addArc(center: pt(0, R * 0.42), radius: R * 0.86, startAngle: 0, endAngle: .pi, clockwise: false)
            dome.closeSubpath()
            fill(n, dome, c)
            for x in [-0.45, -0.15, 0.15, 0.45] as [CGFloat] {     // knit ribs
                stroke(n, line(pt(R * x, R * 0.55), pt(R * x * 0.8, R * 1.1)), c.blended(withFraction: 0.2, of: .black) ?? c, R * 0.03)
            }
            box(n, CGRect(x: -R * 0.93, y: R * 0.3, width: R * 1.86, height: R * 0.27), cuff, corner: R * 0.12)
            let pomNode = SKNode()
            pomNode.position = pt(0, R * 1.32)
            for k in 0..<7 {
                let a = CGFloat(k) * 2 * .pi / 7
                dot(pomNode, cos(a) * R * 0.1, sin(a) * R * 0.1, R * 0.13, pom)
            }
            dot(pomNode, 0, 0, R * 0.14, pom)
            n.addChild(pomNode)
            swing(pomNode, 0.25, 0.8)

        case .santa:
            let p = CGMutablePath()
            p.move(to: pt(-R * 0.86, R * 0.45))
            p.addCurve(to: pt(R * 1.05, R * 0.95), control1: pt(-R * 0.7, R * 1.55), control2: pt(R * 0.55, R * 1.6))
            p.addCurve(to: pt(R * 0.86, R * 0.45), control1: pt(R * 0.9, R * 0.85), control2: pt(R * 0.88, R * 0.6))
            p.closeSubpath()
            fill(n, p, rgb(0.82, 0.12, 0.15))
            for k in 0..<9 {     // fluffy fur trim
                dot(n, -R * 0.88 + R * 0.22 * CGFloat(k), R * 0.45 + (k % 2 == 0 ? 0 : R * 0.03), R * 0.15, white)
            }
            let pom = dot(n, R * 1.05, R * 0.92, R * 0.19, white)
            pulse(pom, 1.1, 0.7)

        case .earmuffs(let c, let band):
            stroke(n, arc(0, R * 0.12, R * 0.98, 0.3, .pi - 0.3), band, R * 0.1)
            for sx in [-1.0, 1.0] as [CGFloat] {
                for k in 0..<8 {     // fluffy
                    let a = CGFloat(k) * 2 * .pi / 8
                    dot(n, sx * R * 0.93 + cos(a) * R * 0.16, R * 0.28 + sin(a) * R * 0.16, R * 0.13, c)
                }
                dot(n, sx * R * 0.93, R * 0.28, R * 0.18, c)
            }

        case .bowler(let c):
            let dome = CGMutablePath()
            dome.addArc(center: pt(0, R * 0.82), radius: R * 0.52, startAngle: 0, endAngle: .pi, clockwise: false)
            dome.closeSubpath()
            fill(n, dome, c)
            box(n, CGRect(x: -R * 0.52, y: R * 0.82, width: R * 1.04, height: R * 0.1), rgb(0.35, 0.25, 0.18))
            oval(n, CGRect(x: -R * 0.78, y: R * 0.74, width: R * 1.56, height: R * 0.16), c)
            // a feather tucked into the band
            let q = CGMutablePath()
            q.move(to: pt(R * 0.35, R * 0.88))
            q.addQuadCurve(to: pt(R * 0.75, R * 1.55), control: pt(R * 0.8, R * 1.0))
            q.addQuadCurve(to: pt(R * 0.35, R * 0.88), control: pt(R * 0.45, R * 1.3))
            let feather = fill(n, q, rgb(0.2, 0.6, 0.5))
            swing(feather, 0.04, 1.2)

        case .crown:
            let base = R * 0.8, top = R * 1.35
            fill(n, poly([pt(-R * 0.6, base), pt(-R * 0.6, top), pt(-R * 0.3, base + R * 0.28), pt(0, top + R * 0.1),
                          pt(R * 0.3, base + R * 0.28), pt(R * 0.6, top), pt(R * 0.6, base)]),
                 gold, outline: rgb(0.75, 0.5, 0.05), width: R * 0.03)
            box(n, CGRect(x: -R * 0.6, y: base, width: R * 1.2, height: R * 0.14), rgb(0.95, 0.68, 0.12))
            let gems = [rgb(0.85, 0.10, 0.20), rgb(0.20, 0.45, 0.95), rgb(0.20, 0.75, 0.40)]
            for (k, x) in ([0, -0.33, 0.33] as [CGFloat]).enumerated() {
                let g = dot(n, R * x, base + R * 0.07, R * 0.06, gems[k])
                twinkle(g, 0.6)
            }
            for x in [-0.6, 0, 0.6] as [CGFloat] { dot(n, R * x, x == 0 ? top + R * 0.1 : top, R * 0.06, white) }

        case .wizard(let c):
            let p = CGMutablePath()
            p.move(to: pt(-R * 0.72, R * 0.72))
            p.addQuadCurve(to: pt(R * 0.55, R * 2.45), control: pt(-R * 0.2, R * 1.9))       // the tip flops over
            p.addQuadCurve(to: pt(R * 0.72, R * 0.72), control: pt(R * 0.2, R * 1.6))
            p.closeSubpath()
            fill(n, p, c)
            oval(n, CGRect(x: -R * 1.1, y: R * 0.6, width: R * 2.2, height: R * 0.26), c.blended(withFraction: 0.15, of: .black) ?? c)
            box(n, CGRect(x: -R * 0.68, y: R * 0.74, width: R * 1.36, height: R * 0.12), gold)
            // moon and stars that twinkle
            dot(n, -R * 0.12, R * 1.25, R * 0.16, gold)
            dot(n, -R * 0.05, R * 1.29, R * 0.15, c)
            for (x, y, s) in [(0.25, 1.1, 0.1), (0.05, 1.65, 0.08), (-0.35, 0.98, 0.07), (0.35, 1.9, 0.07)] as [(CGFloat, CGFloat, CGFloat)] {
                twinkle(fill(n, star(R * x, R * y, R * s), gold), 0.7)
            }

        case .pirate:
            let dome = CGMutablePath()
            dome.addArc(center: pt(0, R * 0.72), radius: R * 0.62, startAngle: 0, endAngle: .pi, clockwise: false)
            dome.closeSubpath()
            fill(n, dome, rgb(0.1, 0.1, 0.12))
            let brim = CGMutablePath()
            brim.move(to: pt(-R * 1.1, R * 1.15))
            brim.addQuadCurve(to: pt(R * 1.1, R * 1.15), control: pt(0, R * 0.75))
            brim.addQuadCurve(to: pt(-R * 1.1, R * 1.15), control: pt(0, R * 0.35))
            brim.closeSubpath()
            fill(n, brim, rgb(0.12, 0.12, 0.14), outline: gold, width: R * 0.04)
            // skull and crossbones
            stroke(n, line(pt(-R * 0.2, R * 0.68), pt(R * 0.2, R * 0.92)), white, R * 0.06)
            stroke(n, line(pt(-R * 0.2, R * 0.92), pt(R * 0.2, R * 0.68)), white, R * 0.06)
            dot(n, 0, R * 0.87, R * 0.14, white)
            box(n, CGRect(x: -R * 0.08, y: R * 0.7, width: R * 0.16, height: R * 0.1), white, corner: R * 0.03)
            dot(n, -R * 0.05, R * 0.88, R * 0.035)
            dot(n, R * 0.05, R * 0.88, R * 0.035)
            // big feather
            let q = CGMutablePath()
            q.move(to: pt(-R * 0.5, R * 1.0))
            q.addQuadCurve(to: pt(-R * 1.0, R * 1.9), control: pt(-R * 1.2, R * 1.2))
            q.addQuadCurve(to: pt(-R * 0.5, R * 1.0), control: pt(-R * 0.4, R * 1.6))
            swing(fill(n, q, rgb(0.85, 0.15, 0.2)), 0.05, 1.0)

        case .viking:
            let dome = CGMutablePath()
            dome.addArc(center: pt(0, R * 0.5), radius: R * 0.88, startAngle: 0, endAngle: .pi, clockwise: false)
            dome.closeSubpath()
            fill(n, dome, silver, outline: rgb(0.5, 0.52, 0.56), width: R * 0.03)
            box(n, CGRect(x: -R * 0.07, y: R * 0.5, width: R * 0.14, height: R * 0.88), rgb(0.72, 0.55, 0.25))
            box(n, CGRect(x: -R * 0.92, y: R * 0.4, width: R * 1.84, height: R * 0.2), rgb(0.72, 0.55, 0.25), corner: R * 0.05)
            for k in 0..<7 { dot(n, -R * 0.75 + R * 0.25 * CGFloat(k), R * 0.5, R * 0.035, rgb(0.45, 0.35, 0.15)) }
            for sx in [-1.0, 1.0] as [CGFloat] {
                let horn = CGMutablePath()
                horn.move(to: pt(sx * R * 0.72, R * 0.8))
                horn.addQuadCurve(to: pt(sx * R * 1.35, R * 1.85), control: pt(sx * R * 1.55, R * 0.95))
                horn.addQuadCurve(to: pt(sx * R * 0.55, R * 1.08), control: pt(sx * R * 1.1, R * 1.15))
                horn.closeSubpath()
                fill(n, horn, rgb(0.97, 0.93, 0.80), outline: rgb(0.7, 0.62, 0.45), width: R * 0.03)
            }

        case .chef:
            box(n, CGRect(x: -R * 0.58, y: R * 0.68, width: R * 1.16, height: R * 0.62), white, corner: R * 0.05)
            for (x, y, r) in [(-0.45, 1.4, 0.36), (0.45, 1.4, 0.36), (-0.2, 1.62, 0.4), (0.22, 1.6, 0.4), (0, 1.35, 0.4)] as [(CGFloat, CGFloat, CGFloat)] {
                let puff = dot(n, R * x, R * y, R * r, white)
                puff.strokeColor = rgb(0.85, 0.87, 0.9)
                puff.lineWidth = max(0.6, R * 0.02)
            }
            for x in [-0.3, 0, 0.3] as [CGFloat] {
                stroke(n, line(pt(R * x, R * 0.75), pt(R * x, R * 1.2)), rgb(0.85, 0.87, 0.9), R * 0.025)
            }

        case .party(let c, let dots):
            fill(n, poly([pt(-R * 0.48, R * 0.75), pt(0, R * 2.0), pt(R * 0.48, R * 0.75)]), c)
            for (x, y) in [(-0.2, 0.95), (0.18, 1.05), (-0.05, 1.3), (0.1, 1.6), (-0.25, 1.2)] as [(CGFloat, CGFloat)] {
                dot(n, R * x, R * y, R * 0.06, dots)
            }
            box(n, CGRect(x: -R * 0.5, y: R * 0.72, width: R * 1.0, height: R * 0.08), dots, corner: R * 0.04)
            // confetti bursting from the top
            let burst = SKNode()
            burst.position = pt(0, R * 2.0)
            let colors = [rgb(1, 0.3, 0.4), rgb(0.3, 0.7, 1), rgb(1, 0.85, 0.2), rgb(0.4, 0.9, 0.5), rgb(0.8, 0.4, 1)]
            for k in 0..<9 {
                let a = CGFloat(k) / 8 * .pi
                let c2 = colors[k % colors.count]
                let bit = box(burst, CGRect(x: -R * 0.04, y: -R * 0.07, width: R * 0.08, height: R * 0.14), c2)
                bit.position = pt(cos(a) * R * 0.28, sin(a) * R * 0.28)
                bit.zRotation = a
                twinkle(bit, 0.4)
            }
            n.addChild(burst)
            burst.run(.repeatForever(.rotate(byAngle: .pi * 2, duration: 6)))

        case .cowboy(let c):
            let crown = CGMutablePath()
            crown.move(to: pt(-R * 0.58, R * 0.78))
            crown.addLine(to: pt(-R * 0.52, R * 1.5))
            crown.addQuadCurve(to: pt(R * 0.52, R * 1.5), control: pt(0, R * 1.22))     // the dent on top
            crown.addLine(to: pt(R * 0.58, R * 0.78))
            crown.closeSubpath()
            fill(n, crown, c)
            box(n, CGRect(x: -R * 0.57, y: R * 0.82, width: R * 1.14, height: R * 0.14), rgb(0.2, 0.12, 0.08))
            fill(n, star(0, R * 0.89, R * 0.11), silver)
            let brim = CGMutablePath()
            brim.move(to: pt(-R * 1.3, R * 1.05))
            brim.addCurve(to: pt(R * 1.3, R * 1.05), control1: pt(-R * 1.0, R * 0.7), control2: pt(R * 1.0, R * 0.7))
            brim.addCurve(to: pt(-R * 1.3, R * 1.05), control1: pt(R * 1.0, R * 0.5), control2: pt(-R * 1.0, R * 0.5))
            brim.closeSubpath()
            fill(n, brim, c.blended(withFraction: 0.1, of: .black) ?? c)

        case .propeller:
            let colors = [rgb(0.9, 0.2, 0.2), rgb(1, 0.8, 0.2), rgb(0.2, 0.5, 0.95), rgb(0.2, 0.75, 0.35)]
            for k in 0..<4 {
                let p = CGMutablePath()
                p.move(to: pt(0, R * 0.42))
                p.addArc(center: pt(0, R * 0.42), radius: R * 0.86, startAngle: CGFloat(k) * .pi / 4, endAngle: CGFloat(k + 1) * .pi / 4, clockwise: false)
                p.closeSubpath()
                fill(n, p, colors[k])
            }
            oval(n, CGRect(x: -R * 0.2, y: R * 0.32, width: R * 0.9, height: R * 0.18), rgb(0.2, 0.5, 0.95))   // little visor
            stroke(n, line(pt(0, R * 1.25), pt(0, R * 1.5)), silver, R * 0.06)
            let prop = SKNode()
            prop.position = pt(0, R * 1.52)
            oval(prop, CGRect(x: -R * 0.6, y: -R * 0.07, width: R * 0.6, height: R * 0.14), rgb(0.9, 0.2, 0.2))
            oval(prop, CGRect(x: 0, y: -R * 0.07, width: R * 0.6, height: R * 0.14), rgb(0.2, 0.5, 0.95))
            dot(prop, 0, 0, R * 0.06, gold)
            n.addChild(prop)
            prop.run(.repeatForever(.sequence([.scaleX(to: -1, duration: 0.09), .scaleX(to: 1, duration: 0.09)])))   // spins!

        case .gradCap:
            box(n, CGRect(x: -R * 0.55, y: R * 0.66, width: R * 1.1, height: R * 0.42), rgb(0.1, 0.1, 0.12), corner: R * 0.05)
            fill(n, poly([pt(-R * 1.0, R * 1.12), pt(0, R * 1.36), pt(R * 1.0, R * 1.12), pt(0, R * 0.9)]), rgb(0.12, 0.12, 0.14))
            dot(n, 0, R * 1.13, R * 0.06, gold)
            let tassel = SKNode()
            tassel.position = pt(0, R * 1.13)
            stroke(tassel, poly([pt(0, 0), pt(R * 0.75, -R * 0.05), pt(R * 0.78, -R * 0.5)], closed: false), gold, R * 0.035)
            box(tassel, CGRect(x: R * 0.72, y: -R * 0.72, width: R * 0.12, height: R * 0.24), gold, corner: R * 0.03)
            n.addChild(tassel)
            swing(tassel, 0.08, 0.9)

        case .witch:
            oval(n, CGRect(x: -R * 1.15, y: R * 0.62, width: R * 2.3, height: R * 0.26), rgb(0.15, 0.08, 0.2))
            let p = CGMutablePath()
            p.move(to: pt(-R * 0.6, R * 0.75))
            p.addQuadCurve(to: pt(R * 0.75, R * 2.3), control: pt(-R * 0.25, R * 1.9))
            p.addQuadCurve(to: pt(R * 0.6, R * 0.75), control: pt(R * 0.2, R * 1.5))
            p.closeSubpath()
            fill(n, p, rgb(0.18, 0.1, 0.25))
            box(n, CGRect(x: -R * 0.58, y: R * 0.75, width: R * 1.16, height: R * 0.16), rgb(0.55, 0.25, 0.75))
            let buckle = box(n, CGRect(x: -R * 0.13, y: R * 0.72, width: R * 0.26, height: R * 0.22), .clear)
            buckle.strokeColor = gold
            buckle.lineWidth = max(0.8, R * 0.04)
            // a little spider dangling from the brim
            let spider = SKNode()
            spider.position = pt(-R * 0.95, R * 0.7)
            stroke(spider, line(pt(0, 0), pt(0, -R * 0.45)), rgb(0.85, 0.85, 0.9, 0.8), R * 0.015)
            dot(spider, 0, -R * 0.5, R * 0.07)
            for sx in [-1.0, 1.0] as [CGFloat] {
                for k in 0..<3 {
                    let y = -R * 0.46 - R * 0.04 * CGFloat(k)
                    stroke(spider, line(pt(0, y), pt(sx * R * 0.13, y + R * 0.03 - R * 0.04 * CGFloat(k))), coal, R * 0.02)
                }
            }
            n.addChild(spider)
            bob(spider, -R * 0.15, 1.1)

        case .antlers:
            let brownA = rgb(0.5, 0.33, 0.18)
            for sx in [-1.0, 1.0] as [CGFloat] {
                let p = CGMutablePath()
                p.move(to: pt(sx * R * 0.4, R * 0.85))
                p.addQuadCurve(to: pt(sx * R * 0.95, R * 1.9), control: pt(sx * R * 0.9, R * 1.2))
                p.move(to: pt(sx * R * 0.72, R * 1.3))
                p.addLine(to: pt(sx * R * 1.15, R * 1.45))
                p.move(to: pt(sx * R * 0.85, R * 1.6))
                p.addLine(to: pt(sx * R * 1.25, R * 1.85))
                p.move(to: pt(sx * R * 0.6, R * 1.1))
                p.addLine(to: pt(sx * R * 0.5, R * 1.5))
                stroke(n, p, brownA, R * 0.12)
                // furry ears
                let ear = oval(n, CGRect(x: -R * 0.1, y: -R * 0.22, width: R * 0.2, height: R * 0.44), rgb(0.6, 0.42, 0.25))
                ear.position = pt(sx * R * 0.82, R * 0.62)
                ear.zRotation = -sx * 1.0
            }

        case .halo:
            let ring = SKNode()
            ring.position = pt(0, R * 1.35)
            let glow = oval(ring, CGRect(x: -R * 0.7, y: -R * 0.22, width: R * 1.4, height: R * 0.44), .clear)
            glow.strokeColor = rgb(1, 0.9, 0.4, 0.35)
            glow.lineWidth = max(2, R * 0.22)
            let band = oval(ring, CGRect(x: -R * 0.6, y: -R * 0.15, width: R * 1.2, height: R * 0.3), .clear)
            band.strokeColor = gold
            band.lineWidth = max(1.2, R * 0.08)
            n.addChild(ring)
            bob(ring, R * 0.1, 1.0)
            pulse(glow, 1.08, 0.8)

        case .unicorn:
            // rainbow mane down one side
            let mane = [rgb(1, 0.3, 0.35), rgb(1, 0.6, 0.2), rgb(1, 0.88, 0.3), rgb(0.4, 0.85, 0.45), rgb(0.35, 0.6, 1), rgb(0.7, 0.45, 0.95)]
            for (k, c) in mane.enumerated() {
                let q = CGMutablePath()
                let a = 0.75 + CGFloat(k) * 0.2
                q.move(to: pt(cos(a) * R * 0.95, sin(a) * R * 0.95))
                q.addQuadCurve(to: pt(-R * 1.05 - R * 0.05 * CGFloat(k), R * 0.1 - R * 0.18 * CGFloat(k)),
                               control: pt(-R * 1.25, sin(a) * R * 0.9))
                stroke(n, q, c, R * 0.12)
            }
            for sx in [-1.0, 1.0] as [CGFloat] {
                fill(n, poly([pt(sx * R * 0.35, R * 0.85), pt(sx * R * 0.55, R * 1.3), pt(sx * R * 0.65, R * 0.75)]), white,
                     outline: rgb(0.85, 0.85, 0.9), width: R * 0.02)
                fill(n, poly([pt(sx * R * 0.43, R * 0.87), pt(sx * R * 0.55, R * 1.15), pt(sx * R * 0.6, R * 0.82)]), pink)
            }
            fill(n, poly([pt(-R * 0.18, R * 0.85), pt(0, R * 1.95), pt(R * 0.18, R * 0.85)]), gold, outline: rgb(0.85, 0.6, 0.1), width: R * 0.025)
            for k in 0..<4 {
                let y = R * (0.98 + 0.22 * CGFloat(k))
                let half = R * 0.18 * (1 - (y - R * 0.85) / (R * 1.1))
                stroke(n, line(pt(-half, y - R * 0.06), pt(half, y + R * 0.04)), rgb(0.9, 0.6, 0.1), R * 0.025)
            }
            twinkle(fill(n, star(R * 0.25, R * 1.85, R * 0.09), white), 0.5)

        case .flowerCrown:
            let colors = [pink, white, rgb(0.7, 0.5, 0.95), rgb(1, 0.85, 0.3), rgb(1, 0.55, 0.3)]
            for k in 0..<9 {
                let a = CGFloat.pi * (0.22 + 0.07 * CGFloat(k))
                let x = cos(a) * R * 0.92, y = sin(a) * R * 0.92
                let leaf = oval(n, CGRect(x: -R * 0.12, y: -R * 0.05, width: R * 0.24, height: R * 0.1), rgb(0.2, 0.6, 0.3))
                leaf.position = pt(cos(a + 0.035 * .pi) * R * 0.95, sin(a + 0.035 * .pi) * R * 0.95)
                leaf.zRotation = a
                flower(n, x, y, R * 0.16, colors[k % colors.count])
            }
            // a ribbon trailing from the back
            stroke(n, poly([pt(R * 0.85, R * 0.4), pt(R * 1.05, R * 0.0), pt(R * 0.95, -R * 0.4)], closed: false), pink, R * 0.06)

        case .trafficCone:
            let orange = rgb(1, 0.45, 0.08)
            fill(n, poly([pt(-R * 0.55, R * 0.8), pt(-R * 0.15, R * 2.0), pt(R * 0.15, R * 2.0), pt(R * 0.55, R * 0.8)]), orange)
            for (y0, y1) in [(1.05, 1.25), (1.5, 1.68)] as [(CGFloat, CGFloat)] {
                let w0 = 0.55 - (y0 - 0.8) / 1.2 * 0.4, w1 = 0.55 - (y1 - 0.8) / 1.2 * 0.4
                fill(n, poly([pt(-R * w0, R * y0), pt(-R * w1, R * y1), pt(R * w1, R * y1), pt(R * w0, R * y0)]), white)
            }
            box(n, CGRect(x: -R * 0.8, y: R * 0.7, width: R * 1.6, height: R * 0.14), rgb(0.85, 0.35, 0.05), corner: R * 0.03)
            let blink = dot(n, 0, R * 2.05, R * 0.08, rgb(1, 0.95, 0.4))    // a little warning light on top
            forever(blink, [.fadeAlpha(to: 0.15, duration: 0.4), .fadeAlpha(to: 1, duration: 0.4)])

        case .jester:
            let colors = [rgb(0.85, 0.15, 0.2), rgb(0.15, 0.6, 0.3), rgb(0.5, 0.25, 0.75)]
            let tips = [pt(-R * 1.3, R * 1.0), pt(0, R * 2.05), pt(R * 1.3, R * 1.0)]
            for k in 0..<3 {
                let tip = tips[k]
                let p = CGMutablePath()
                p.move(to: pt(-R * 0.6 + R * 0.4 * CGFloat(k), R * 0.8))
                p.addQuadCurve(to: tip, control: pt(tip.x * 0.5, R * 1.9))
                p.addQuadCurve(to: pt(-R * 0.2 + R * 0.4 * CGFloat(k), R * 0.8), control: pt(tip.x * 0.3, R * 1.3))
                p.closeSubpath()
                fill(n, p, colors[k])
                let bell = SKNode()
                bell.position = tip
                dot(bell, 0, -R * 0.08, R * 0.12, gold)
                stroke(bell, line(pt(-R * 0.05, -R * 0.12), pt(R * 0.05, -R * 0.12)), rgb(0.6, 0.4, 0.05), R * 0.025)
                n.addChild(bell)
                swing(bell, 0.35, 0.3 + 0.07 * Double(k))   // jingle
            }
            box(n, CGRect(x: -R * 0.85, y: R * 0.62, width: R * 1.7, height: R * 0.26), gold, corner: R * 0.1)
            for k in 0..<5 {     // diamonds on the band
                let x: CGFloat = -R * 0.6 + R * 0.34 * CGFloat(k)
                let d: CGFloat = R * 0.08
                fill(n, poly([pt(x - d, R * 0.75), pt(x, R * 0.85), pt(x + d, R * 0.75), pt(x, R * 0.65)]), colors[k % 3])
            }

        case .astronaut:
            let bubble = dot(n, 0, R * 0.05, R * 1.2, rgb(0.75, 0.88, 1.0, 0.18))
            bubble.strokeColor = rgb(0.9, 0.95, 1.0, 0.9)
            bubble.lineWidth = max(1, R * 0.06)
            stroke(n, arc(0, R * 0.05, R * 1.0, 0.45 * .pi, 0.75 * .pi), rgb(1, 1, 1, 0.75), R * 0.08)    // shine
            box(n, CGRect(x: -R * 0.95, y: -R * 1.2, width: R * 1.9, height: R * 0.24), silver, corner: R * 0.1)
            stroke(n, line(pt(R * 0.55, R * 1.1), pt(R * 0.75, R * 1.55)), silver, R * 0.05)    // antenna
            let light = dot(n, R * 0.75, R * 1.58, R * 0.08, rgb(1, 0.25, 0.25))
            forever(light, [.fadeAlpha(to: 0.2, duration: 0.5), .fadeAlpha(to: 1, duration: 0.5)])
            n.zRotation = 0

        case .sailor:
            box(n, CGRect(x: -R * 0.62, y: R * 0.68, width: R * 1.24, height: R * 0.3), white, corner: R * 0.05)
            box(n, CGRect(x: -R * 0.62, y: R * 0.7, width: R * 1.24, height: R * 0.1), rgb(0.12, 0.18, 0.4))
            oval(n, CGRect(x: -R * 0.8, y: R * 0.9, width: R * 1.6, height: R * 0.32), white).strokeColor = rgb(0.85, 0.87, 0.9)
            oval(n, CGRect(x: -R * 0.55, y: R * 0.6, width: R * 1.1, height: R * 0.16), coal)   // visor
            // anchor badge
            let a = SKNode()
            a.position = pt(0, R * 1.05)
            stroke(a, line(pt(0, R * 0.08), pt(0, -R * 0.08)), gold, R * 0.035)
            stroke(a, arc(0, 0, R * 0.08, .pi * 1.1, .pi * 1.9), gold, R * 0.035)
            n.addChild(a)
            // ribbons at the back
            for (x, rot) in [(0.5, -0.3), (0.62, -0.5)] as [(CGFloat, CGFloat)] {
                let rb = box(n, CGRect(x: 0, y: -R * 0.45, width: R * 0.1, height: R * 0.45), rgb(0.12, 0.18, 0.4))
                rb.position = pt(R * x, R * 0.75)
                rb.zRotation = rot
                swing(rb, 0.12, 0.9)
            }
        }
        h.addChild(n)
    }

    // MARK: Around the neck

    static func neck(_ neck: Neck, on h: SKNode, R: CGFloat) {
        let n = SKNode()
        n.zPosition = 0.25
        let y = -R * 0.95
        switch neck {
        case .none:
            return
        case .scarf(let c, let stripes):
            let band = box(n, CGRect(x: -R * 0.85, y: -R * 0.98, width: R * 1.7, height: R * 0.3), c, corner: R * 0.12)
            let tail = box(n, CGRect(x: R * 0.3, y: -R * 1.55, width: R * 0.28, height: R * 0.7), c, corner: R * 0.08)
            tail.zRotation = -0.15
            swing(tail, 0.05, 1.3)
            if let s = stripes {
                for x in [-0.5, -0.1] as [CGFloat] { box(band, CGRect(x: R * x, y: -R * 0.98, width: R * 0.1, height: R * 0.3), s) }
                for yy in [-1.45, -1.3] as [CGFloat] { box(tail, CGRect(x: R * 0.3, y: R * yy, width: R * 0.28, height: R * 0.07), s) }
            }
        case .bowTie(let c):
            fill(n, poly([pt(0, y), pt(-R * 0.3, y + R * 0.14), pt(-R * 0.3, y - R * 0.14)]), c)
            fill(n, poly([pt(0, y), pt(R * 0.3, y + R * 0.14), pt(R * 0.3, y - R * 0.14)]), c)
            dot(n, 0, y, R * 0.07, c.blended(withFraction: 0.25, of: .black) ?? c)
        case .necktie(let c):
            fill(n, poly([pt(-R * 0.1, y + R * 0.08), pt(R * 0.1, y + R * 0.08), pt(R * 0.07, y - R * 0.08), pt(-R * 0.07, y - R * 0.08)]),
                 c.blended(withFraction: 0.2, of: .black) ?? c)
            let tie = fill(n, poly([pt(-R * 0.07, y - R * 0.08), pt(R * 0.07, y - R * 0.08), pt(R * 0.16, y - R * 0.85),
                                    pt(0, y - R * 1.0), pt(-R * 0.16, y - R * 0.85)]), c)
            for k in 0..<3 {
                stroke(tie, line(pt(-R * 0.1, y - R * (0.3 + 0.2 * CGFloat(k))), pt(R * 0.1, y - R * (0.2 + 0.2 * CGFloat(k)))),
                       rgb(1, 1, 1, 0.5), R * 0.03)
            }
        case .bandana(let c):
            box(n, CGRect(x: -R * 0.8, y: y - R * 0.1, width: R * 1.6, height: R * 0.2), c, corner: R * 0.08)
            let tri = fill(n, poly([pt(-R * 0.5, y), pt(R * 0.5, y), pt(0, y - R * 0.55)]), c)
            for (x, yy) in [(-0.2, -0.12), (0.15, -0.15), (0, -0.32), (-0.35, -0.02), (0.35, -0.03)] as [(CGFloat, CGFloat)] {
                dot(tri, R * x, y + R * yy, R * 0.035, white)
            }
        case .pearls:
            for k in 0..<13 {
                let a = CGFloat.pi * (1.15 + 0.7 * CGFloat(k) / 12)
                let pearl = dot(n, cos(a) * R * 0.75, y + R * 0.55 + sin(a) * R * 0.75, R * 0.07, rgb(0.98, 0.96, 0.92))
                pearl.strokeColor = rgb(0.85, 0.82, 0.78)
                pearl.lineWidth = max(0.5, R * 0.015)
            }
        case .lights:
            stroke(n, arc(0, y + R * 0.6, R * 0.8, .pi * 1.12, .pi * 1.88), rgb(0.08, 0.2, 0.1), R * 0.04)
            let colors = LightString.colors
            for k in 0..<9 {
                let a = CGFloat.pi * (1.15 + 0.7 * CGFloat(k) / 8)
                let b = dot(n, cos(a) * R * 0.8, y + R * 0.6 + sin(a) * R * 0.8 - R * 0.06, R * 0.07, colors[k % colors.count])
                twinkle(b, 0.5)
            }
        case .bells:
            box(n, CGRect(x: -R * 0.82, y: y - R * 0.1, width: R * 1.64, height: R * 0.2), rgb(0.8, 0.1, 0.15), corner: R * 0.1)
            for x in [-0.45, 0, 0.45] as [CGFloat] {
                let bell = SKNode()
                bell.position = pt(R * x, y - R * 0.1)
                dot(bell, 0, -R * 0.1, R * 0.12, gold)
                stroke(bell, line(pt(-R * 0.06, -R * 0.13), pt(R * 0.06, -R * 0.13)), rgb(0.6, 0.4, 0.05), R * 0.025)
                n.addChild(bell)
                swing(bell, 0.3, 0.35)
            }
        case .lei:
            let colors = [pink, rgb(1, 0.85, 0.3), white, rgb(0.7, 0.5, 0.95), rgb(1, 0.5, 0.3)]
            for k in 0..<9 {
                let a = CGFloat.pi * (1.12 + 0.76 * CGFloat(k) / 8)
                flower(n, cos(a) * R * 0.78, y + R * 0.6 + sin(a) * R * 0.78, R * 0.14, colors[k % colors.count])
            }
        case .medal:
            fill(n, poly([pt(-R * 0.35, y + R * 0.05), pt(-R * 0.05, y - R * 0.6), pt(R * 0.05, y - R * 0.6), pt(R * 0.35, y + R * 0.05)]),
                 rgb(0.2, 0.4, 0.85))
            box(n, CGRect(x: -R * 0.06, y: y - R * 0.6, width: R * 0.12, height: R * 0.6), rgb(0.85, 0.15, 0.2))
            let medal = dot(n, 0, y - R * 0.75, R * 0.2, gold)
            medal.strokeColor = rgb(0.8, 0.55, 0.1)
            medal.lineWidth = max(0.6, R * 0.03)
            fill(n, star(0, y - R * 0.75, R * 0.12), rgb(1, 0.92, 0.5))
            twinkle(dot(n, R * 0.08, y - R * 0.65, R * 0.03, white), 0.6)
        case .ruff:
            var pts: [CGPoint] = []
            for k in 0...16 {
                let x = -R * 0.9 + R * 1.8 * CGFloat(k) / 16
                pts.append(pt(x, y + (k % 2 == 0 ? R * 0.12 : -R * 0.12)))
            }
            pts.append(pt(R * 0.9, y - R * 0.25))
            pts.append(pt(-R * 0.9, y - R * 0.25))
            fill(n, poly(pts), white, outline: rgb(0.8, 0.82, 0.88), width: R * 0.02)
        }
        h.addChild(n)
    }

    // MARK: On the back (behind the snowman)

    static func back(_ back: Back, on bd: SKNode, B: CGFloat) {
        let n = SKNode()
        n.zPosition = -0.6
        switch back {
        case .none:
            return
        case .cape(let c, let edge):
            let p = CGMutablePath()
            p.move(to: pt(-B * 0.55, B * 0.95))
            p.addLine(to: pt(-B * 1.25, -B * 0.95))
            p.addQuadCurve(to: pt(B * 1.25, -B * 0.95), control: pt(0, -B * 1.15))
            p.addLine(to: pt(B * 0.55, B * 0.95))
            p.closeSubpath()
            let cape = fill(n, p, c, outline: edge, width: B * 0.06)
            swing(cape, 0.03, 1.4)
        case .royalCape:
            let p = CGMutablePath()
            p.move(to: pt(-B * 0.55, B * 0.95))
            p.addLine(to: pt(-B * 1.3, -B * 1.0))
            p.addQuadCurve(to: pt(B * 1.3, -B * 1.0), control: pt(0, -B * 1.2))
            p.addLine(to: pt(B * 0.55, B * 0.95))
            p.closeSubpath()
            fill(n, p, rgb(0.7, 0.08, 0.15), outline: white, width: B * 0.14)
            for k in 0..<10 {     // ermine spots on the white trim
                let f = CGFloat(k) / 9
                dot(n, -B * 1.25 + f * B * 2.5, -B * 1.0 - sin(f * .pi) * B * 0.1, B * 0.03)
            }
        case .wings:
            for sx in [-1.0, 1.0] as [CGFloat] {
                let wing = SKNode()
                wing.position = pt(sx * B * 0.45, B * 0.55)
                for k in 0..<5 {
                    let len = B * (1.15 - 0.15 * CGFloat(k))
                    let f = SKShapeNode(ellipseIn: CGRect(x: -B * 0.16, y: 0, width: B * 0.32, height: len))
                    f.fillColor = white
                    f.strokeColor = rgb(0.75, 0.82, 0.95)
                    f.lineWidth = max(0.6, B * 0.02)
                    f.zRotation = -sx * (0.55 + 0.32 * CGFloat(k))
                    wing.addChild(f)
                }
                n.addChild(wing)
                swing(wing, 0.12, 0.6)    // flap
            }
        case .fur:
            let p = CGMutablePath()
            p.move(to: pt(-B * 0.6, B * 0.95))
            p.addLine(to: pt(-B * 1.2, -B * 0.9))
            p.addLine(to: pt(B * 1.2, -B * 0.9))
            p.addLine(to: pt(B * 0.6, B * 0.95))
            p.closeSubpath()
            fill(n, p, rgb(0.45, 0.3, 0.2))
            for k in 0..<12 {     // shaggy edge
                dot(n, -B * 1.2 + B * 0.218 * CGFloat(k), -B * 0.9, B * 0.12, rgb(0.55, 0.4, 0.28))
            }
            for k in 0..<7 {     // fur collar over the shoulders
                dot(bd, -B * 0.6 + B * 0.2 * CGFloat(k), B * 0.85 + (k % 2 == 0 ? 0 : B * 0.05), B * 0.17, rgb(0.6, 0.45, 0.32))
            }
        }
        bd.addChild(n)
    }

    // MARK: In the hand

    static func item(_ item: HandItem, on bd: SKNode, at hand: CGPoint, side sx: CGFloat, B: CGFloat) {
        let n = SKNode()
        n.position = hand
        n.xScale = sx
        n.zPosition = 0.2
        switch item {
        case .none:
            return
        case .wand:
            stroke(n, line(pt(-B * 0.1, -B * 0.2), pt(B * 0.35, B * 0.75)), rgb(0.2, 0.12, 0.08), B * 0.07)
            let s = SKNode()
            s.position = pt(B * 0.38, B * 0.85)
            fill(s, star(0, 0, B * 0.22), gold, outline: rgb(0.85, 0.6, 0.1), width: B * 0.02)
            n.addChild(s)
            pulse(s, 1.15, 0.5)
            for (x, y) in [(0.7, 1.0), (0.2, 1.15), (0.6, 0.6)] as [(CGFloat, CGFloat)] {
                twinkle(fill(n, star(B * x, B * y, B * 0.07, points: 4, inner: 0.3), white), 0.4)
            }
        case .candyCane:
            let p = CGMutablePath()
            p.move(to: pt(0, -B * 0.6))
            p.addLine(to: pt(0, B * 0.55))
            p.addArc(center: pt(B * 0.18, B * 0.55), radius: B * 0.18, startAngle: .pi, endAngle: 0, clockwise: true)
            p.addLine(to: pt(B * 0.36, B * 0.42))
            stroke(n, p, rgb(0.85, 0.1, 0.15), B * 0.13)
            let stripes = p.copy(dashingWithPhase: 0, lengths: [B * 0.1, B * 0.1])
            stroke(n, stripes, white, B * 0.13).lineCap = .butt
        case .balloon(let c):
            let g = SKNode()
            let q = CGMutablePath()
            q.move(to: .zero)
            q.addQuadCurve(to: pt(B * 0.25, B * 1.6), control: pt(B * 0.4, B * 0.8))
            stroke(g, q, rgb(0.7, 0.7, 0.75), B * 0.02)
            oval(g, CGRect(x: -B * 0.1, y: B * 1.6, width: B * 0.7, height: B * 0.85), c)
            fill(g, poly([pt(B * 0.25, B * 1.6), pt(B * 0.18, B * 1.53), pt(B * 0.32, B * 1.53)]), c)
            oval(g, CGRect(x: B * 0.02, y: B * 2.05, width: B * 0.14, height: B * 0.22), rgb(1, 1, 1, 0.5))
            n.addChild(g)
            swing(g, 0.1, 1.5)
        case .broom:
            stroke(n, line(pt(-B * 0.2, B * 0.8), pt(B * 0.12, -B * 1.1)), wood, B * 0.08)
            let bristles = fill(n, poly([pt(B * 0.02, -B * 1.05), pt(B * 0.25, -B * 1.05), pt(B * 0.45, -B * 1.65), pt(-B * 0.25, -B * 1.65)]),
                                rgb(0.85, 0.7, 0.35))
            for k in 0..<5 {
                let x = -B * 0.2 + B * 0.15 * CGFloat(k)
                stroke(bristles, line(pt(B * 0.13 + (x - B * 0.1) * 0.3, -B * 1.1), pt(x, -B * 1.6)), rgb(0.7, 0.55, 0.25), B * 0.02)
            }
            box(n, CGRect(x: 0, y: -B * 1.12, width: B * 0.27, height: B * 0.08), rgb(0.6, 0.15, 0.2))
        case .lollipop(let c):
            stroke(n, line(pt(0, -B * 0.1), pt(0, B * 0.6)), white, B * 0.06)
            dot(n, 0, B * 0.85, B * 0.3, c)
            let swirl = SKNode()
            swirl.position = pt(0, B * 0.85)
            stroke(swirl, spiral(0, 0, B * 0.27, turns: 2.2), white, B * 0.05)
            n.addChild(swirl)
            swirl.run(.repeatForever(.rotate(byAngle: -2 * .pi, duration: 3)))
        case .cutlass:
            stroke(n, line(pt(0, -B * 0.2), pt(0, B * 0.05)), wood, B * 0.08)
            box(n, CGRect(x: -B * 0.17, y: B * 0.03, width: B * 0.34, height: B * 0.07), gold, corner: B * 0.03)
            let blade = CGMutablePath()
            blade.move(to: pt(-B * 0.05, B * 0.1))
            blade.addQuadCurve(to: pt(B * 0.5, B * 1.25), control: pt(B * 0.0, B * 0.85))
            blade.addQuadCurve(to: pt(B * 0.07, B * 0.1), control: pt(B * 0.2, B * 0.6))
            blade.closeSubpath()
            fill(n, blade, silver, outline: rgb(0.55, 0.58, 0.62), width: B * 0.02)
            twinkle(fill(n, star(B * 0.3, B * 0.8, B * 0.07, points: 4, inner: 0.3), white), 0.5)
        case .spoon:
            stroke(n, line(pt(-B * 0.05, -B * 0.3), pt(B * 0.1, B * 0.6)), wood, B * 0.07)
            let bowl = oval(n, CGRect(x: -B * 0.04, y: B * 0.55, width: B * 0.3, height: B * 0.42), wood)
            bowl.zRotation = -0.15
            swing(n, 0.15, 0.4)    // stirring
        case .lantern:
            stroke(n, arc(0, -B * 0.05, B * 0.1, 0, 2 * .pi), rgb(0.2, 0.2, 0.22), B * 0.03)
            let glow = dot(n, 0, -B * 0.45, B * 0.5, rgb(1, 0.8, 0.35, 0.22))
            pulse(glow, 1.12, 0.7)
            fill(n, poly([pt(-B * 0.16, -B * 0.15), pt(B * 0.16, -B * 0.15), pt(B * 0.24, -B * 0.25), pt(-B * 0.24, -B * 0.25)]), rgb(0.2, 0.2, 0.22))
            let body = box(n, CGRect(x: -B * 0.2, y: -B * 0.7, width: B * 0.4, height: B * 0.45), rgb(1, 0.82, 0.4), corner: B * 0.04)
            body.strokeColor = rgb(0.2, 0.2, 0.22)
            body.lineWidth = max(0.8, B * 0.04)
            let flame = SKNode()
            flame.position = pt(0, -B * 0.49)
            oval(flame, CGRect(x: -B * 0.06, y: -B * 0.11, width: B * 0.12, height: B * 0.22), rgb(1, 0.55, 0.1))
            n.addChild(flame)
            pulse(flame, 1.2, 0.25)
            box(n, CGRect(x: -B * 0.24, y: -B * 0.78, width: B * 0.48, height: B * 0.08), rgb(0.2, 0.2, 0.22))
        case .flag(let c):
            stroke(n, line(pt(0, -B * 0.4), pt(0, B * 1.4)), silver, B * 0.05)
            dot(n, 0, B * 1.42, B * 0.06, gold)
            let flag = SKNode()
            flag.position = pt(0, B * 1.35)
            box(flag, CGRect(x: 0, y: -B * 0.45, width: B * 0.75, height: B * 0.45), c)
            fill(flag, star(B * 0.37, -B * 0.22, B * 0.13), white)
            n.addChild(flag)
            forever(flag, [.scaleX(to: 0.85, duration: 0.5), .scaleX(to: 1, duration: 0.5)])   // flutters
        case .scroll:
            let s = SKNode()
            s.zRotation = -0.6
            box(s, CGRect(x: -B * 0.1, y: -B * 0.4, width: B * 0.2, height: B * 0.8), rgb(0.98, 0.95, 0.85), corner: B * 0.08)
            box(s, CGRect(x: -B * 0.12, y: -B * 0.06, width: B * 0.24, height: B * 0.12), rgb(0.8, 0.12, 0.18))
            n.addChild(s)
        }
        bd.addChild(n)
    }

    // MARK: Body

    /// Buttons, stick arms (sometimes one waves), mittens and whatever the snowman is holding
    static func body(_ o: Outfit, on bd: SKNode, B: CGFloat) {
        back(o.back, on: bd, B: B)
        for k in 0..<3 {
            dot(bd, 0, B * (0.35 - 0.33 * CGFloat(k)), B * 0.07, o.buttons ?? coal)
        }
        var waving: CGFloat = Bool.random() ? (Bool.random() ? 1 : -1) : 0   // which arm waves (0 = neither)
        if case .balloon = o.item, waving == 0 { waving = Bool.random() ? 1 : -1 }   // balloons are held up high
        let holdSide: CGFloat = waving != 0 ? waving : (Bool.random() ? 1 : -1)
        var hands: [CGFloat: CGPoint] = [:]
        for sx in [-1.0, 1.0] as [CGFloat] {
            let up = sx == waving
            let start = pt(sx * B * 0.85, B * 0.15)
            let end = up ? pt(sx * B * 1.45, B * 1.2) : pt(sx * B * 1.75, B * 0.65)
            let mid = pt(start.x + (end.x - start.x) * 0.6, start.y + (end.y - start.y) * 0.6)
            let twig = pt(mid.x + sx * B * (up ? 0.3 : 0.15), mid.y + B * (up ? 0.15 : 0.4))
            let arm = CGMutablePath()
            arm.move(to: start)
            arm.addLine(to: end)
            arm.move(to: mid)
            arm.addLine(to: twig)
            stroke(bd, arm, rgb(0.42, 0.28, 0.16), max(1.2, B * 0.09))
            hands[sx] = end
        }
        if let hand = hands[holdSide] { item(o.item, on: bd, at: hand, side: holdSide, B: B) }
        if let m = o.mittens {
            for (sx, end) in hands {
                let mitten = dot(bd, end.x, end.y, B * 0.13, m)
                mitten.zPosition = 0.3
                dot(mitten, -sx * B * 0.1, B * 0.08, B * 0.06, m)   // thumb
            }
        }
    }
}

// MARK: - Scene

// MARK: - Snow-shoveling elf

/// A little elf who works all day to keep the snow off the window top under the menu bar clock.
/// He walks to the deepest snow, scoops it up and tosses it over his shoulder, out of the way.
@MainActor final class ShovelElf {
    enum State { case walking, digging, resting }

    let node = SKNode()
    let body = SKNode()          // everything but the shovel and legs; bobs while walking
    let shovel = SKNode()        // pivots at the elf's hands
    let load: SKShapeNode        // snow sitting on the blade
    let legL = SKNode(), legR = SKNode()
    var x: CGFloat = 0
    var y: CGFloat = 0
    var facing: CGFloat = 1
    var state = State.resting
    var phase: CGFloat = 0       // time spent in the current state
    var carried: CGFloat = 0     // snow on the shovel
    var standX: CGFloat = 0      // where he walks to before digging
    var nextPuff: CGFloat = 1.5
    var pileID: Int?
    var knocked: CGFloat = 0     // seconds left lying dazed on his back
    var tilt: CGFloat = 0        // how far he has toppled over (0 = standing, 1.45 = flat on his back)
    var buried: CGFloat = 0      // 0 = free, 1 = completely snowed under
    var digOut: CGFloat = 0      // countdown to the next shovelful while digging himself out
    var hop: CGFloat = 0         // little jump when he bursts out of the snow
    var pokes = 0
    var throwBackIn: CGFloat = -1   // countdown to lobbing a snowball back at you
    let dizzy = SKNode()         // stars and a halo circling his head while he's dazed (lives in the world so it doesn't topple)
    var stars: [SKNode] = []
    let mound = SKShapeNode()    // the snow heap he's buried in

    static let bladeTip = CGPoint(x: 12, y: -8)    // in shovel coordinates

    init(parent: SKNode) {
        load = SKShapeNode(ellipseIn: CGRect(x: 7.6, y: -8.6, width: 6.6, height: 4))   // set first: Swift needs every property before using self
        let L = SnowmanLook.self
        let green = L.rgb(0.13, 0.58, 0.30), red = L.rgb(0.85, 0.15, 0.2), skin = L.rgb(1.0, 0.84, 0.70)
        let boot = L.rgb(0.35, 0.2, 0.1)
        node.zPosition = 6.4
        node.setScale(Cfg.elfScale)

        // Legs in red and white striped stockings, with curly-toed boots
        for (leg, lx) in [(legL, -2.2), (legR, 2.2)] as [(SKNode, CGFloat)] {
            leg.position = CGPoint(x: lx, y: 5)
            let shin = L.line(.zero, CGPoint(x: 0, y: -3.4))
            L.stroke(leg, shin, L.white, 2.2).lineCap = .butt
            L.stroke(leg, shin.copy(dashingWithPhase: 0, lengths: [0.8, 0.8]), red, 2.2).lineCap = .butt
            L.oval(leg, CGRect(x: -1.8, y: -5.6, width: 5.2, height: 2.8), boot)
            L.stroke(leg, L.arc(3.6, -3.6, 1.1, -.pi / 2, .pi * 0.6), boot, 0.9)
            node.addChild(leg)
        }

        // Tunic, belt, collar
        L.fill(body, L.poly([CGPoint(x: -5, y: 4), CGPoint(x: 5, y: 4), CGPoint(x: 3.3, y: 14), CGPoint(x: -3.3, y: 14)]), green)
        var hem: [CGPoint] = []
        for k in 0...8 { hem.append(CGPoint(x: -5 + 1.25 * CGFloat(k), y: k % 2 == 0 ? 4.2 : 5.6)) }
        L.stroke(body, L.poly(hem, closed: false), L.gold, 0.7)
        L.box(body, CGRect(x: -4.3, y: 7.4, width: 8.6, height: 1.9), L.rgb(0.12, 0.08, 0.05))
        let buckle = L.box(body, CGRect(x: -1.1, y: 7.1, width: 2.2, height: 2.5), .clear)
        buckle.strokeColor = L.gold
        buckle.lineWidth = 0.7
        L.oval(body, CGRect(x: -3.6, y: 12.8, width: 7.2, height: 2.4), L.white)

        // Head, pointy ears, rosy face
        for sx in [-1.0, 1.0] as [CGFloat] {
            L.fill(body, L.poly([CGPoint(x: sx * 3.8, y: 19.4), CGPoint(x: sx * 8.2, y: 22), CGPoint(x: sx * 3.8, y: 17.4)]), skin)
        }
        L.dot(body, 0, 18.5, 4.6, skin)
        L.dot(body, 0.8, 19.4, 0.65)
        L.dot(body, 3.0, 19.4, 0.65)
        L.dot(body, 2.3, 17.0, 1.1, L.rgb(1, 0.5, 0.55, 0.55))
        L.dot(body, 3.8, 18.2, 1.0, L.rgb(1, 0.66, 0.6))
        L.stroke(body, L.arc(1.8, 17.4, 1.5, .pi + 0.5, 2 * .pi - 0.3), L.rgb(0.45, 0.15, 0.1), 0.6)

        // Floppy hat with fur trim and a swinging pompom
        let hat = CGMutablePath()
        hat.move(to: CGPoint(x: -5, y: 21))
        hat.addQuadCurve(to: CGPoint(x: -9.5, y: 30), control: CGPoint(x: -2, y: 31))
        hat.addQuadCurve(to: CGPoint(x: 5, y: 21), control: CGPoint(x: 0, y: 26))
        hat.closeSubpath()
        L.fill(body, hat, red)
        L.box(body, CGRect(x: -5.6, y: 20.2, width: 11.2, height: 2.7), L.white, corner: 1.3)
        let pom = SKNode()
        pom.position = CGPoint(x: -9.5, y: 30)
        L.dot(pom, 0, 0, 1.9, L.white)
        body.addChild(pom)
        L.swing(pom, 0.4, 0.5)
        node.addChild(body)

        // The shovel, held in two red mittens
        shovel.position = CGPoint(x: 2.5, y: 10.5)
        shovel.zPosition = 0.2
        L.stroke(shovel, L.line(CGPoint(x: -7, y: 5), CGPoint(x: 9, y: -3.5)), L.wood, 1.5)
        L.stroke(shovel, L.line(CGPoint(x: -8.6, y: 3.6), CGPoint(x: -6, y: 7)), L.wood, 1.3)   // grip
        L.fill(shovel, L.poly([CGPoint(x: 8, y: -2), CGPoint(x: 14.5, y: -6), CGPoint(x: 13, y: -10), CGPoint(x: 6.5, y: -6)]),
               L.rgb(0.72, 0.76, 0.82), outline: L.rgb(0.45, 0.48, 0.55), width: 0.6)
        load.fillColor = L.white
        load.strokeColor = .clear
        load.alpha = 0
        shovel.addChild(load)
        L.dot(shovel, -3.5, 3.1, 1.5, red)
        L.dot(shovel, 3.5, -0.5, 1.5, red)
        node.addChild(shovel)

        node.alpha = 0
        parent.addChild(node)

        // Dazed: a wobbly golden halo with little stars spinning around it
        let haloGlow = L.oval(dizzy, CGRect(x: -9, y: -2.6, width: 18, height: 5.2), .clear)
        haloGlow.strokeColor = L.rgb(1, 0.9, 0.4, 0.35)
        haloGlow.lineWidth = 3
        let halo = L.oval(dizzy, CGRect(x: -8, y: -2.2, width: 16, height: 4.4), .clear)
        halo.strokeColor = L.gold
        halo.lineWidth = 1.2
        let starColors = [L.gold, L.white, L.rgb(1, 0.6, 0.8), L.rgb(0.6, 0.85, 1), L.gold]
        for c in starColors {
            let st = SKNode()
            L.fill(st, L.star(0, 0, 2.6), c)
            dizzy.addChild(st)
            stars.append(st)
        }
        dizzy.zPosition = 6.47
        dizzy.alpha = 0
        parent.addChild(dizzy)

        mound.fillColor = L.rgb(0.98, 0.99, 1.0)
        mound.strokeColor = L.rgb(0.70, 0.80, 0.93)
        mound.lineWidth = 1
        mound.zPosition = 6.42
        parent.addChild(mound)
    }

    func remove() {
        node.removeFromParent()
        dizzy.removeFromParent()
        mound.removeFromParent()
    }

    var isBuried: Bool { buried > 0.12 }
    var moundHeight: CGFloat { 34 * Cfg.elfScale * min(1, buried) }

    /// Middle of his body, wherever he is lying or standing
    var center: CGPoint {
        node.parent.map { $0.convert(CGPoint(x: 0, y: 12), from: body) } ?? CGPoint(x: x, y: y + 12)
    }

    /// Does something round at p (radius r) hit him?
    func hits(_ p: CGPoint, radius r: CGFloat) -> Bool {
        guard node.alpha > 0.5, !node.isHidden else { return false }
        let c = isBuried ? CGPoint(x: x, y: y + moundHeight * 0.5) : center
        return hypot(p.x - c.x, p.y - c.y) < r + 12 * Cfg.elfScale
    }

    /// Redraw the snow heap for the current amount of snow on him
    func updateMound() {
        guard buried > 0.01 else { mound.path = nil; return }
        let h = moundHeight, w = 15 * Cfg.elfScale * (0.7 + 0.3 * min(1, buried))
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -w * 1.25, y: 0))
        p.addCurve(to: CGPoint(x: -w * 0.2, y: h), control1: CGPoint(x: -w * 1.1, y: h * 0.7), control2: CGPoint(x: -w * 0.8, y: h))
        p.addQuadCurve(to: CGPoint(x: w * 0.35, y: h * 0.92), control: CGPoint(x: w * 0.1, y: h * 1.08))
        p.addCurve(to: CGPoint(x: w * 1.25, y: 0), control1: CGPoint(x: w * 0.9, y: h * 0.9), control2: CGPoint(x: w * 1.15, y: h * 0.5))
        p.closeSubpath()
        mound.path = p
        mound.position = CGPoint(x: x, y: y)
        mound.alpha = node.alpha
        mound.xScale += (1 - mound.xScale) * 0.25
        mound.yScale += (1 - mound.yScale) * 0.25
    }

    /// Lay out the body for the current state and time
    func pose() {
        node.position = CGPoint(x: x, y: y + hop)
        node.xScale = facing * Cfg.elfScale
        node.zRotation = facing * tilt              // topples over backwards
        if tilt > 0.05 {
            // On his back: legs kicking in the air, shovel waving about
            legL.zRotation = 0.5 + 0.5 * sin(phase * 7)
            legR.zRotation = 0.5 + 0.5 * sin(phase * 7 + 2)
            shovel.zRotation = 1.1 + 0.3 * sin(phase * 3)
            shovel.position.x = 2.5
            body.zRotation = 0
            body.position.y = 0
            return
        }
        switch state {
        case .walking:
            let s = sin(phase * 14)
            legL.zRotation = s * 0.5
            legR.zRotation = -s * 0.5
            body.position.y = abs(s) * 0.8
            shovel.zRotation = 0.9                 // carried over the shoulder
            body.zRotation = 0
        case .digging:
            legL.zRotation = 0
            legR.zRotation = 0
            let f = phase / ShovelElf.digTime
            // push in, lift and swing back over the shoulder, then come back down
            let a: CGFloat
            if f < 0.3 { a = -0.3 * ease(f / 0.3) }
            else if f < 0.65 { a = -0.3 + 2.5 * ease((f - 0.3) / 0.35) }
            else { a = 2.2 * (1 - ease((f - 0.65) / 0.35)) }
            shovel.zRotation = a
            shovel.position.x = 2.5 + (f < 0.3 ? 2 * ease(f / 0.3) : 2 * (1 - min(1, (f - 0.3) / 0.2)))
            body.zRotation = f < 0.3 ? -0.12 * ease(f / 0.3) : (f < 0.65 ? 0.08 : 0)   // leans into it
            body.position.y = 0
        case .resting:
            legL.zRotation = 0
            legR.zRotation = 0
            shovel.zRotation = -0.6                // leaning on the shovel
            shovel.position.x = 2.5
            body.zRotation = 0.04 * sin(phase * 1.5)
            body.position.y = 0.3 * sin(phase * 2.2)
        }
    }

    static let digTime: CGFloat = 0.95
    func ease(_ v: CGFloat) -> CGFloat { let c = max(0, min(1, v)); return c * c * (3 - 2 * c) }
}

final class SnowScene: SKScene {
    var flakes: [Flake] = []
    var pool: [Flake] = []
    var piles: [Int: Pile] = [:]                 // window number -> snow on top of it
    var lastRect: [Int: CGRect] = [:]
    var order: [(id: Int, rect: CGRect)] = []    // windows from front to back
    var ground: Pile?
    var tex: SKTexture?
    var lastT: TimeInterval = 0
    var pollAcc: CGFloat = 0
    var t: CGFloat = 0
    let myPID = getpid()
    let world = SKNode()
    let dockTracker = DockTracker()
    var dockPile: Pile?
    var dockRect: CGRect?
    var dockAcc: CGFloat = 1
    var lastDockStatus = ""
    var lights: [Int: LightString] = [:]
    var lightsOn = UserDefaults.standard.bool(forKey: "fairyLights")   // off by default, remembered between launches
    var balls: [Snowball] = []
    weak var activeBall: Snowball?
    var lastMouse = NSEvent.mouseLocation
    var ballTex: SKTexture?
    var dragBall: Snowball?
    var dragTarget = CGPoint.zero
    var dragOffset = CGPoint.zero
    var dragVel = CGVector.zero
    var speckTex: SKTexture?
    var bulbTex: SKTexture?
    var lastFace = -1, lastOutfit = -1
    var dockMisses = 0                           // reads of the Dock that failed in a row
    var elf: ShovelElf?
    var elfOn = (UserDefaults.standard.object(forKey: "elf") as? Bool) ?? true   // on by default
    static let dockID = -2
    static let elfID = -4                        // snow thrown by the elf (never buries him)
    var elfBubble: SKNode?
    var origin = CGPoint.zero      // this screen's bottom-left in global Cocoa coords
    var primaryH: CGFloat = 0      // height of the primary screen (for flipping CG coords)
    weak var screen: NSScreen?
    func mouse() -> CGPoint { let m = NSEvent.mouseLocation; return CGPoint(x: m.x - origin.x, y: m.y - origin.y) }

    override func didMove(to view: SKView) {
        backgroundColor = .clear
        tex = makeFlakeTexture()
        ballTex = makeSnowballTexture()
        speckTex = makeSpeckTexture()
        bulbTex = makeBulbTexture()
        addChild(world)
        resetGround()
        for _ in 0..<Cfg.targetFlakes { spawnFlake(y: rnd(0, size.height)) }
        setupFrost()
    }

    override func didChangeSize(_ oldSize: CGSize) {
        guard tex != nil else { return }
        resetGround()
        pushFrost()
    }

    func resetGround() {
        for b in balls where b.pile === ground { b.drop(vel: .zero) }
        ground?.remove()
        ground = Pile(minX: 0, topY: 0, width: size.width, maxH: Cfg.groundPileMax, parent: world)
    }

    func clearAll() {
        for p in piles.values { p.clear(); p.redraw() }
        dockPile?.clear()
        dockPile?.redraw()
        ground?.clear()
        ground?.redraw()
        for b in balls { b.node.removeFromParent() }
        balls.removeAll()
        for g in guns { g.node.removeFromParent() }
        guns.removeAll()
    }

    // MARK: Flake pool

    func obtain() -> Flake {
        let f = pool.popLast() ?? Flake(texture: tex!)
        world.addChild(f.node)
        flakes.append(f)
        return f
    }

    func recycle(at i: Int) {
        let f = flakes[i]
        f.node.removeFromParent()
        flakes.swapAt(i, flakes.count - 1)
        flakes.removeLast()
        pool.append(f)
    }

    func spawnFlake(y: CGFloat? = nil) {
        let f = obtain()
        let r = CGFloat.random(in: 0...1)
        let li = r < 0.40 ? 0 : (r < 0.68 ? 1 : 2)   // 40% far, 28% middle, 32% near
        let L = layers[li]
        f.inFront = Cfg.flakesInFront && li == 0 && CGFloat.random(in: 0...1) < Cfg.inFrontFraction
        f.isClump = false
        f.ignoreID = -1
        f.size = CGFloat.random(in: L.size)
        f.vel = CGVector(dx: 0, dy: -CGFloat.random(in: L.speed) * Cfg.fallSpeed)
        f.swayAmp = CGFloat.random(in: L.sway)
        f.swayFreq = rnd(0.6, 1.6)
        f.phase = rnd(0, 6.28)
        f.windFactor = L.wind
        f.node.alpha = CGFloat.random(in: L.alpha)
        f.node.size = CGSize(width: f.size * 2.2, height: f.size * 2.2)
        f.node.zPosition = L.z
        f.node.position = CGPoint(x: rnd(-40, size.width + 40), y: y ?? size.height + rnd(2, 30))
    }

    func spawnClump(at p: CGPoint, vel: CGVector, sourceID: Int) {
        let f = obtain()
        f.isClump = true
        f.inFront = false
        f.size = rnd(2.5, 5)
        f.vel = vel
        f.ignoreID = sourceID
        f.ignoreUntil = t + 0.35
        f.node.alpha = 0.95
        f.node.size = CGSize(width: f.size * 2.2, height: f.size * 2.2)
        f.node.zPosition = 6
        f.node.position = p
    }

    // Turn a pile into falling clumps; vel is the window's velocity, so faster drags fling snow farther
    func release(_ p: Pile, vel: CGVector, id: Int) {
        let fling = CGVector(dx: max(-900, min(900, vel.dx * 0.5)),
                             dy: max(-300, min(500, vel.dy * 0.4)))
        // Snowballs sitting on this surface get flung off too
        for b in balls where b.pile === p {
            b.drop(vel: CGVector(dx: fling.dx + rnd(-30, 30), dy: fling.dy + rnd(20, 80)))
        }
        let total = p.total
        guard total > 0.5 else { p.clear(); return }
        let budget = CGFloat(max(0, Cfg.maxClumps - flakes.count + Cfg.targetFlakes))
        let k = min(1, budget / max(1, total / 3.5))
        for c in 0..<p.count where p.h[c] > 0.6 {
            var amount = p.h[c] / 3.5 * k
            while amount > 0 {
                if amount < 1 && CGFloat.random(in: 0...1) > amount { break }
                spawnClump(at: CGPoint(x: p.colX(c) + rnd(-1.5, 1.5), y: p.topY + rnd(0, p.h[c])),
                           vel: CGVector(dx: fling.dx + rnd(-40, 40), dy: fling.dy + rnd(10, 80)),
                           sourceID: id)
                amount -= 1
            }
        }
        p.clear()
    }

    // MARK: Frost

    /// Frost level per direction, counter-clockwise from the right: E, NE, N, NW, W, SW, S, SE (0...1)
    var frost = [CGFloat](repeating: 0, count: 8)
    var frostNode: SKSpriteNode?
    var frostDepthMax: CGFloat { min(size.width, size.height) * Cfg.frostMaxDepth }

    static let frostShader = """
    float fh(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
    float fn(vec2 p) {
        vec2 i = floor(p); vec2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(mix(fh(i), fh(i + vec2(1.0, 0.0)), f.x), mix(fh(i + vec2(0.0, 1.0)), fh(i + vec2(1.0, 1.0)), f.x), f.y);
    }
    float fbm(vec2 p) {
        float v = 0.0; float a = 0.5;
        for (int k = 0; k < 5; k++) { v += a * fn(p); p = p * 2.03 + vec2(1.7, 9.2); a *= 0.5; }
        return v;
    }
    float lv(float i, vec4 a, vec4 b) {
        float j = i;
        if (j < 0.0) { j += 8.0; }
        if (j > 7.5) { j -= 8.0; }
        float v = b.w;
        if (j < 6.5) { v = b.z; } if (j < 5.5) { v = b.y; } if (j < 4.5) { v = b.x; }
        if (j < 3.5) { v = a.w; } if (j < 2.5) { v = a.z; } if (j < 1.5) { v = a.y; } if (j < 0.5) { v = a.x; }
        return v;
    }
    void main() {
        vec2 uv = v_tex_coord;
        vec2 px = uv * u_sz;
        vec2 n = uv * 2.0 - 1.0;
        float t = atan(n.y, n.x) / 0.78539816;              // direction in eighths of a turn
        float i0 = floor(t);
        float level = mix(lv(i0, u_lv0, u_lv1), lv(i0 + 1.0, u_lv0, u_lv1), smoothstep(0.44, 0.56, t - i0));
        vec4 outC = vec4(0.0);
        if (level > 0.002) {
            float dx = max(1.0, min(px.x, u_sz.x - px.x));
            float dy = max(1.0, min(px.y, u_sz.y - px.y));
            float d = 2.0 * dx * dy / (dx + dy);             // distance to the edges, corners reach in further
            float D = level * u_depth;
            float edgeN = fbm(px / 70.0);
            float dn = d + (edgeN - 0.5) * 140.0 * min(1.0, level * 3.0 + 0.2);   // jagged frost front
            float feather = 18.0;
            float a = 1.0 - smoothstep(D - feather, D, dn);
            if (a > 0.0) {
                float r1 = 1.0 - abs(2.0 * fn(px / 14.0 + edgeN * 3.0) - 1.0);   // thin bright veins, like frost ferns
                float r2 = 1.0 - abs(2.0 * fn(px / 38.0 - edgeN * 2.0) - 1.0);
                float veins = pow(r1, 8.0) * 0.6 + pow(r2, 6.0) * 0.5;
                float k = clamp(dn / max(D, 1.0), 0.0, 1.0);     // 0 at the screen edge, 1 at the frost front
                float body = mix(0.62, 0.22, k) + 0.18 * fbm(px / 60.0);
                float rim = smoothstep(feather * 1.5, 0.0, abs(dn - (D - feather * 0.6))) * 0.35;
                float alpha = clamp((body + veins + rim + 0.08 * fn(px / 2.5)) * a, 0.0, 0.92);
                vec3 col = mix(vec3(0.80, 0.90, 1.0), vec3(1.0), clamp(veins * 1.4 + rim, 0.0, 1.0));
                outC = vec4(col * alpha, alpha);
            }
        }
        gl_FragColor = outC;
    }
    """

    func setupFrost() {
        let n = SKSpriteNode(color: .white, size: size)
        n.anchorPoint = .zero
        n.zPosition = 50                     // on the glass: in front of snow, balls and lights
        n.shader = SKShader(source: SnowScene.frostShader, uniforms: [
            SKUniform(name: "u_lv0", vectorFloat4: vector_float4(0, 0, 0, 0)),
            SKUniform(name: "u_lv1", vectorFloat4: vector_float4(0, 0, 0, 0)),
            SKUniform(name: "u_sz", vectorFloat2: vector_float2(Float(size.width), Float(size.height))),
            SKUniform(name: "u_depth", float: Float(frostDepthMax)),
        ])
        addChild(n)
        frostNode = n
        pushFrost()
    }

    func pushFrost() {
        guard let n = frostNode, let sh = n.shader else { return }
        let f = frost.map { Float($0) }
        sh.uniformNamed("u_lv0")?.vectorFloat4Value = vector_float4(f[0], f[1], f[2], f[3])
        sh.uniformNamed("u_lv1")?.vectorFloat4Value = vector_float4(f[4], f[5], f[6], f[7])
        sh.uniformNamed("u_sz")?.vectorFloat2Value = vector_float2(Float(size.width), Float(size.height))
        sh.uniformNamed("u_depth")?.floatValue = Float(frostDepthMax)
        n.size = size
        n.isHidden = frost.allSatisfy { $0 < 0.002 }
    }

    /// Grow (positive) or melt (negative) the frost in every direction
    func addFrost(_ amount: CGFloat) {
        let f = frost.map { max(0, min(1, $0 + amount)) }
        guard f != frost else { return }
        frost = f
        pushFrost()
    }

    func clearFrost() {
        frost = [CGFloat](repeating: 0, count: 8)
        pushFrost()
    }

    /// Which of the 8 directions a point is in (same split as the shader)
    func sectorOf(_ p: CGPoint) -> Int {
        let a = atan2(p.y / size.height * 2 - 1, p.x / size.width * 2 - 1)
        let i = Int((a / (.pi / 4)).rounded()) % 8
        return i < 0 ? i + 8 : i
    }

    func edgeDist(_ p: CGPoint) -> CGFloat {
        let dx = max(1, min(p.x, size.width - p.x)), dy = max(1, min(p.y, size.height - p.y))
        return 2 * dx * dy / (dx + dy)
    }

    /// The direction whose ice is under this point, if any
    func frostAt(_ p: CGPoint) -> Int? {
        guard CGRect(origin: .zero, size: size).contains(p) else { return nil }
        let s = sectorOf(p)
        return frost[s] > 0.01 && edgeDist(p) < frost[s] * frostDepthMax * 0.92 ? s : nil
    }

    /// Crack the ice where it was clicked, then that whole direction bursts into shards
    func shatter(_ s: Int, from p: CGPoint, sound: Bool = true) {
        let D = frost[s] * frostDepthMax
        guard D > 1 else { return }
        let want = max(14, Int(frost[s] * CGFloat(Cfg.maxShards)))
        var pts: [CGPoint] = []
        var tries = 0
        while pts.count < want && tries < want * 60 {
            tries += 1
            let q = CGPoint(x: rnd(0, size.width), y: rnd(0, size.height))
            if sectorOf(q) == s && edgeDist(q) < D { pts.append(q) }
        }
        let level = frost[s]
        frost[s] = 0
        pushFrost()
        if sound, let snd = shatterSounds.randomElement()?.copy() as? NSSound { snd.volume = Float(0.5 + 0.5 * level); snd.play() }
        crackFlash(at: p)
        for q in pts { spawnShard(at: q, from: p, size: rnd(12, 34) * (0.7 + 0.5 * level)) }
    }

    func crackFlash(at p: CGPoint) {
        let path = CGMutablePath()
        for k in 0..<9 {
            var a = CGFloat(k) / 9 * 2 * .pi + rnd(-0.25, 0.25)
            var q = p
            path.move(to: q)
            for _ in 0..<5 {
                a += rnd(-0.45, 0.45)
                let len = rnd(14, 36)
                q = CGPoint(x: q.x + cos(a) * len, y: q.y + sin(a) * len)
                path.addLine(to: q)
            }
        }
        let n = SKShapeNode(path: path)
        n.strokeColor = NSColor(calibratedWhite: 1, alpha: 0.95)
        n.lineWidth = 1.4
        n.glowWidth = 1.5
        n.zPosition = 52
        addChild(n)
        n.run(.sequence([.fadeOut(withDuration: 0.35), .removeFromParent()]))
    }

    func spawnShard(at q: CGPoint, from p: CGPoint, size r: CGFloat) {
        let path = CGMutablePath()
        let corners = Int.random(in: 3...5)
        let a0 = rnd(0, 2 * .pi)
        for k in 0..<corners {
            let a = a0 + CGFloat(k) / CGFloat(corners) * 2 * .pi + rnd(-0.4, 0.4)
            let pt = CGPoint(x: cos(a) * r * rnd(0.4, 1), y: sin(a) * r * rnd(0.4, 1))
            if k == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        let n = SKShapeNode(path: path)
        n.fillColor = NSColor(calibratedRed: 0.86, green: 0.94, blue: 1, alpha: 0.6)
        n.strokeColor = NSColor(calibratedWhite: 1, alpha: 0.85)
        n.lineWidth = 1
        n.position = q
        n.zPosition = 51
        addChild(n)

        let dx = q.x - p.x, dy = q.y - p.y
        let dist = max(1, hypot(dx, dy))
        let speed = rnd(220, 560) * max(0.5, 1.2 - dist / 900)       // pieces near the click fly hardest
        let v = CGVector(dx: dx / dist * speed + rnd(-60, 60), dy: dy / dist * speed + rnd(60, 240))
        let spin = rnd(-9, 9), life = rnd(0.9, 1.5)
        let g = Cfg.gravity * 1.3
        n.run(.sequence([
            .wait(forDuration: Double(dist) / 2800),                    // the burst ripples out from the click
            .customAction(withDuration: life) { node, el in
                node.position = CGPoint(x: q.x + v.dx * el, y: q.y + v.dy * el - 0.5 * g * el * el)
                node.zRotation = spin * el
                node.alpha = 1 - pow(el / CGFloat(life), 2)
            },
            .removeFromParent(),
        ]))
    }

    // MARK: Per-frame update

    override func update(_ currentTime: TimeInterval) {
        if lastT == 0 { lastT = currentTime }
        let dt = CGFloat(min(currentTime - lastT, 1.0 / 20.0))
        lastT = currentTime
        t += dt
        pollAcc += dt
        if Double(pollAcc) >= Cfg.pollInterval {
            pollWindows(dt: pollAcc)
            pollAcc = 0
        }
        stepFlakes(dt)
        updateMouseCapture()
        if let b = dragBall { stepDrag(b, dt) } else { updateRolling() }
        stepBalls(dt)
        gunAcc += dt
        if gunAcc > 0.15 { gunAcc = 0; detectGuns() }
        stepGuns()
        stepHammer()
        stepMelting(dt)
        stepElf(dt)
        if lightsOn {
            if lights.values.contains(where: { $0.animating(t) }) { updateLights() }   // smooth swing, every frame
            for s in lights.values {
                for (i, b) in s.bulbs.enumerated() { b.twinkle(t, reveal: s.reveal(i, t)) }
            }
        }
    }

    // MARK: Fairy lights

    func setLights(_ on: Bool) {
        lightsOn = on
        UserDefaults.standard.set(on, forKey: "fairyLights")
        updateLights()
    }

    /// Hang a string of lights on every window, following it when it moves
    func updateLights() {
        guard lightsOn, let tex = tex, let bulbTex = bulbTex else {
            for s in lights.values { s.remove() }
            lights.removeAll()
            return
        }
        var alive = Set<Int>()
        for (i, item) in order.enumerated() {
            alive.insert(item.id)
            let s: LightString
            if let existing = lights[item.id] { s = existing } else {
                s = LightString(parent: world)
                s.hungAt = t
                lights[item.id] = s
            }
            if s.rect != item.rect || s.animating(t) {
                s.updateSwing(t)
                s.place(in: item.rect, texture: tex, glassTexture: bulbTex)
            }
            s.applyVisibility { pt in
                if pt.y > self.size.height { return true }
                for j in 0..<i where self.order[j].rect.contains(pt) { return true }
                return false
            }
        }
        for (id, s) in lights where !alive.contains(id) {
            s.remove()
            lights[id] = nil
        }
    }

    // MARK: Snow-shoveling elf

    func setElf(_ on: Bool) {
        elfOn = on
        UserDefaults.standard.set(on, forKey: "elf")
        if !on { elf?.remove(); elf = nil }
    }

    /// The window the elf works on: the front-most one whose top edge sits just under the menu bar,
    /// below the clock (the right end of the menu bar)
    /// Bottom of the menu bar (the menu bar is always drawn on top of the snow)
    var menuBottom: CGFloat { screen.map { $0.visibleFrame.maxY - $0.frame.minY } ?? size.height - 24 }

    func elfWorkplace() -> (id: Int, pile: Pile, lo: CGFloat, hi: CGFloat)? {
        let zoneLo = size.width - Cfg.elfZone, zoneHi = size.width - 4
        for item in order {
            let r = item.rect
            guard r.maxX > zoneLo, r.minX < zoneHi, let p = piles[item.id] else { continue }
            guard r.maxY >= menuBottom - Cfg.elfReach else { continue }
            let lo = max(zoneLo, p.minX + 4), hi = min(zoneHi, p.minX + p.width - 4)
            guard hi - lo > 30 else { continue }
            if let c = p.col(at: (lo + hi) / 2), !p.occ[c] { return (item.id, p, lo, hi) }
        }
        return nil
    }

    func stepElf(_ dt: CGFloat) {
        guard elfOn, tex != nil else { return }
        guard let place = elfWorkplace() else {
            if let e = elf { e.node.alpha = max(0, e.node.alpha - dt * 3) }   // no window up there: he steps away
            return
        }
        let e: ShovelElf
        if let existing = elf { e = existing } else { e = ShovelElf(parent: world); elf = e }
        let p = place.pile
        if e.pileID != place.id {                // a new window to work on: pop up in the middle of it
            e.pileID = place.id
            e.x = (place.lo + place.hi) / 2
            e.y = p.topY
            e.state = .resting
            e.phase = 0
            e.carried = 0
            e.load.alpha = 0
            e.node.alpha = 0
            e.buried = 0
            e.knocked = 0
            e.tilt = 0
            e.updateMound()
        }
        e.node.alpha = min(1, e.node.alpha + dt * 3)
        e.phase += dt
        e.hop = max(0, e.hop - dt * 60)
        if e.throwBackIn > 0 {
            e.throwBackIn -= dt
            if e.throwBackIn <= 0 { e.throwBackIn = -1; elfThrowsBack() }
        }
        updateDizzy(e)
        if e.isBuried || e.knocked > 0 || e.tilt > 0.01 {
            stepElfTrouble(e, dt)
            elfStand(e, p, dt)
            return
        }

        // The deepest snow in his patch
        var deepest: (x: CGFloat, h: CGFloat)? = nil
        var x = place.lo
        while x <= place.hi {
            if let c = p.col(at: x), !p.occ[c], p.h[c] > (deepest?.h ?? 0) { deepest = (p.colX(c), p.h[c]) }
            x += Cfg.colW
        }

        switch e.state {
        case .resting:
            // Wait for a bit of snow to build up, then get back to work
            if let d = deepest, d.h > 2.2, e.phase > 0.6 {
                e.standX = max(place.lo - 8, d.x - 11)
                e.state = .walking
                e.phase = 0
            }
            if e.phase > e.nextPuff {             // little puffs of breath in the cold, and a happy tune
                e.nextPuff = e.phase + rnd(1.8, 3.5)
                let mouth = CGPoint(x: e.x + e.facing * 5 * Cfg.elfScale, y: e.y + 17 * Cfg.elfScale)
                let puff = SnowmanLook.dot(world, mouth.x, mouth.y, 1.4, SnowmanLook.rgb(1, 1, 1, 0.7))
                puff.zPosition = 6.45
                puff.run(.sequence([.group([.moveBy(x: e.facing * 6, y: 5, duration: 1.0), .scale(to: 2.5, duration: 1.0),
                                            .fadeOut(withDuration: 1.0)]), .removeFromParent()]))
                if Bool.random() {
                    let note = SKLabelNode(text: Bool.random() ? "♪" : "♫")
                    note.fontSize = 9
                    note.fontColor = SnowmanLook.rgb(0.9, 0.95, 1.0)
                    note.position = CGPoint(x: e.x, y: e.y + 34 * Cfg.elfScale)
                    note.zPosition = 6.45
                    world.addChild(note)
                    note.run(.sequence([.group([.moveBy(x: rnd(-6, 6), y: 14, duration: 1.4), .fadeOut(withDuration: 1.4)]),
                                        .removeFromParent()]))
                }
            }
        case .walking:
            let dx = e.standX - e.x
            if abs(dx) < 0.8 {
                e.x = e.standX
                e.facing = 1                       // dig facing right, toss to the left, away from the clock
                e.state = .digging
                e.phase = 0
            } else {
                e.facing = dx > 0 ? 1 : -1
                e.x += max(-abs(dx), min(abs(dx), Cfg.elfSpeed * dt * e.facing))
            }
        case .digging:
            let f = e.phase / ShovelElf.digTime
            let tipX = e.x + ShovelElf.bladeTip.x * Cfg.elfScale + 3
            if f >= 0.3 && e.carried == 0 && e.load.alpha == 0 {
                // Scoop: take snow from the columns in front of the blade
                var taken: CGFloat = 0
                var cx = tipX - 6
                while cx <= tipX + 6 {
                    if let c = p.col(at: cx), !p.occ[c] {
                        let a = min(p.h[c], 2.6)
                        p.h[c] -= a
                        taken += a
                    }
                    cx += Cfg.colW
                }
                if taken > 0 { p.dirty = true }
                e.carried = taken
                e.load.alpha = taken > 0.5 ? 1 : 0
            }
            if f >= 0.6 && e.load.alpha > 0 {
                // Toss it over the shoulder, well clear of the clock
                let blade = world.convert(ShovelElf.bladeTip, from: e.shovel)
                let n = max(1, min(8, Int(e.carried / 3)))
                for _ in 0..<n {
                    spawnClump(at: CGPoint(x: blade.x + rnd(-2, 2), y: blade.y + rnd(-2, 2)),
                               vel: CGVector(dx: -rnd(170, 280), dy: rnd(140, 230)), sourceID: SnowScene.elfID)
                }
                e.load.alpha = 0
                e.carried = 0
            }
            if f >= 1 {
                e.carried = 0
                e.load.alpha = 0
                if let d = deepest, d.h > 0.6 {
                    let next = max(place.lo - 8, d.x - 11)
                    if abs(next - e.x) < 0.8 { e.phase = 0 } else { e.standX = next; e.state = .walking; e.phase = 0 }
                } else {
                    e.state = .resting               // all clear: lean on the shovel for a while
                    e.phase = 0
                }
            }
        }

        elfStand(e, p, dt)
    }

    /// Stand on the snow (or the bare window top) under his feet
    func elfStand(_ e: ShovelElf, _ p: Pile, _ dt: CGFloat) {
        let ground = p.col(at: e.x).map { p.surface($0) } ?? p.topY
        e.y += (ground - e.y) * min(1, dt * 12)
        e.node.isHidden = p.col(at: e.x).map { p.occ[$0] } ?? false
        e.mound.isHidden = e.node.isHidden
        e.pose()
        e.updateMound()
    }

    /// Knocked over or snowed under: no work until he's back on his feet
    func stepElfTrouble(_ e: ShovelElf, _ dt: CGFloat) {
        e.load.alpha = 0
        e.carried = 0
        e.state = .resting
        if e.isBuried {
            e.knocked = 0
            e.tilt = max(0, e.tilt - dt * 4)        // he gets up under the snow
            e.digOut -= dt
            if e.digOut <= 0 {
                // A shovelful flies out of the top of the heap, which wobbles as he works
                e.digOut = rnd(0.22, 0.45)
                let top = CGPoint(x: e.x + rnd(-4, 4), y: e.y + e.moundHeight)
                for _ in 0..<Int.random(in: 1...3) {
                    spawnClump(at: top, vel: CGVector(dx: rnd(-170, 170), dy: rnd(170, 280)), sourceID: SnowScene.elfID)
                }
                e.buried -= rnd(0.05, 0.09)
                e.mound.xScale = 1.12
                e.mound.yScale = 0.9
                if Int.random(in: 0..<7) == 0 { say(e, ["Mmmf!", "Dig dig dig…", "Almost…", "Who did this?!"].randomElement()!) }
            }
            if !e.isBuried { popOut(e) }
            return
        }
        if e.knocked > 0 {
            e.knocked -= dt
            e.tilt = min(1.45, e.tilt + dt * 8)
            if e.knocked <= 0 {
                e.knocked = 0
                if Bool.random() { say(e, ["Whoa…", "Where am I?", "Seeing stars…"].randomElement()!) }
            }
        } else {
            e.tilt = max(0, e.tilt - dt * 2.5)      // gets back up, still a bit wobbly
            if e.tilt <= 0.01 {
                e.tilt = 0
                e.pokes = 0
                e.phase = 0
            }
        }
    }

    /// Stars and a halo spin around his head while he's dazed
    func updateDizzy(_ e: ShovelElf) {
        let on = (e.knocked > 0 || e.tilt > 0.3) && !e.isBuried
        let target: CGFloat = on ? e.node.alpha : 0
        e.dizzy.alpha += (target - e.dizzy.alpha) * 0.2
        guard e.dizzy.alpha > 0.01 else { return }
        e.dizzy.position = world.convert(CGPoint(x: 0, y: 27), from: e.body)
        e.dizzy.zRotation = 0.15 * sin(t * 2.3)
        let n = CGFloat(e.stars.count)
        for (i, st) in e.stars.enumerated() {
            let a = t * 4.5 + CGFloat(i) * 2 * .pi / n
            st.position = CGPoint(x: cos(a) * 10, y: sin(a) * 3)
            st.zRotation = t * 3
            st.setScale(sin(a) > 0 ? 0.75 : 1.1)        // smaller at the back of the circle
        }
    }

    /// A little speech bubble over his head
    func say(_ e: ShovelElf, _ text: String) {
        elfBubble?.removeFromParent()
        let label = SKLabelNode(text: text)
        label.fontName = "Helvetica-Bold"
        label.fontSize = 9
        label.fontColor = SnowmanLook.rgb(0.15, 0.2, 0.3)
        label.verticalAlignmentMode = .center
        let w = label.frame.width + 10, h: CGFloat = 15
        let bubble = SKShapeNode(rect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), cornerRadius: 6)
        bubble.fillColor = SnowmanLook.rgb(1, 1, 1, 0.95)
        bubble.strokeColor = SnowmanLook.rgb(0.6, 0.7, 0.85)
        bubble.lineWidth = 0.8
        bubble.addChild(label)
        // Always just below his feet, with the tail pointing up at him: he works right under the
        // menu bar, which is drawn on top of everything, so above him it would be hidden
        var pos = CGPoint(x: e.x, y: max(h / 2 + 4, e.y - h / 2 - 7))
        let tailPts = [CGPoint(x: -3, y: h / 2 - 0.5), CGPoint(x: 3, y: h / 2 - 0.5), CGPoint(x: 1, y: h / 2 + 5)]
        pos.x = max(w / 2 + 4, min(size.width - w / 2 - 4, pos.x))    // never off the side of the screen
        let tail = SnowmanLook.fill(bubble, SnowmanLook.poly(tailPts), SnowmanLook.rgb(1, 1, 1, 0.95))
        tail.zPosition = -0.01
        bubble.position = pos
        bubble.zPosition = 6.48
        bubble.setScale(0.2)
        world.addChild(bubble)
        bubble.run(.sequence([.scale(to: 1, duration: 0.12), .wait(forDuration: 1.3), .fadeOut(withDuration: 0.3), .removeFromParent()]))
        elfBubble = bubble
    }

    /// Clicked on: he topples over, dazed
    func pokeElf(_ e: ShovelElf, at m: CGPoint) {
        for _ in 0..<5 {        // a burst of sparkles where he was poked
            let st = SnowmanLook.fill(world, SnowmanLook.star(0, 0, 2.2, points: 4, inner: 0.35), SnowmanLook.gold)
            st.position = m
            st.zPosition = 6.48
            st.run(.sequence([.group([.moveBy(x: rnd(-16, 16), y: rnd(-6, 18), duration: 0.5), .fadeOut(withDuration: 0.5),
                                      .rotate(byAngle: 3, duration: 0.5)]), .removeFromParent()]))
        }
        if e.isBuried {
            e.buried -= 0.12             // poking the heap helps him dig out
            e.mound.xScale = 1.15
            say(e, ["Thanks!", "A little help!", "Keep going!"].randomElement()!)
            if !e.isBuried { popOut(e) }
            return
        }
        e.pokes += 1
        e.knocked = min(6, max(e.knocked, 0) + 2.6)
        let lines = e.pokes > 3 ? ["Not again!", "Seriously?!", "I'm telling Santa!"] : ["Hey!", "Ouch!", "Whoa!", "I'm working here!"]
        say(e, lines.randomElement()!)
    }

    /// Snow lands on him; enough of it buries him
    func buryElf(_ e: ShovelElf, _ amount: CGFloat) {
        let was = e.isBuried
        e.buried = min(1.15, e.buried + amount)
        if !was && e.isBuried {
            e.digOut = 0.9                // a moment of shock before he starts digging
            say(e, ["Mmmf!", "Hey!", "Brrr!"].randomElement()!)
        }
    }

    /// A snowball hits him: a small one knocks him over, a big one buries him
    func snowballHitsElf(_ e: ShovelElf, _ b: Snowball) {
        for _ in 0..<min(10, Int(b.r * 0.5) + 2) {
            spawnClump(at: CGPoint(x: b.x + rnd(-b.r, b.r) * 0.5, y: b.y), vel: CGVector(dx: rnd(-120, 120), dy: rnd(60, 160)),
                       sourceID: SnowScene.elfID)
        }
        let amount = b.r * b.r / 380
        if amount < 0.3 && !e.isBuried {
            e.knocked = max(e.knocked, 1.8)
            e.buried = min(1.15, e.buried + amount * 0.3)
            say(e, ["Hey!", "Oof!", "Bullseye…"].randomElement()!)
        } else {
            buryElf(e, amount)
        }
    }

    /// Free at last: snow flies everywhere, he hops out, and sometimes throws one back at you
    func popOut(_ e: ShovelElf) {
        for k in 0..<12 {
            let a = CGFloat(k) / 12 * .pi
            spawnClump(at: CGPoint(x: e.x, y: e.y + e.moundHeight * 0.6),
                       vel: CGVector(dx: cos(a) * rnd(120, 220), dy: sin(a) * rnd(150, 260)), sourceID: SnowScene.elfID)
        }
        e.buried = 0
        e.hop = 9
        e.state = .resting
        e.phase = 0
        say(e, ["Ta-da!", "Free!", "Brrr!", "Ha! Missed me!"].randomElement()!)
        if Int.random(in: 0..<10) < 7 { e.throwBackIn = 0.9 }
    }

    /// Revenge: a snowball lobbed at your cursor
    func elfThrowsBack() {
        guard let e = elf, !e.isBuried, e.knocked == 0, e.node.alpha > 0.5, !e.node.isHidden else { return }
        let target = mouse()
        let start = world.convert(ShovelElf.bladeTip, from: e.shovel)
        let dx = target.x - start.x, dy = target.y - start.y
        e.facing = dx >= 0 ? 1 : -1
        let flight: CGFloat = 0.75
        let vx = max(-1500, min(1500, dx / 0.49))                       // clumps slow down sideways as they fly
        let vy = max(-400, min(1500, dy / flight + 0.5 * Cfg.gravity * flight))
        for _ in 0..<5 {
            spawnClump(at: CGPoint(x: start.x + rnd(-2, 2), y: start.y + rnd(-2, 2)),
                       vel: CGVector(dx: vx + rnd(-25, 25), dy: vy + rnd(-25, 25)), sourceID: SnowScene.elfID)
        }
        say(e, ["Take that!", "Snowball fight!", "Gotcha!"].randomElement()!)
    }

    // MARK: Dragging & snowmen

    /// The overlay normally lets every click through. Only while the mouse is over a snowball (or dragging one)
    /// does it catch clicks, so you can grab the ball without clicking the window underneath.
    func updateMouseCapture() {
        guard let w = view?.window else { return }
        let m = mouse()
        let overBall = ballAt(m) != nil
        let capture = hammerOn || dragBall != nil || overBall || gunAt(m) != nil || frostAt(m) != nil || elfAt(m) != nil
        if w.ignoresMouseEvents == capture { w.ignoresMouseEvents = !capture }
        // Over the menu bar, clicks go to the menu bar, not to us. A thin catcher window sits above the
        // menu bar and takes the click only while the mouse is right over a snowball.
        if let c = catcher {
            let take = !hammerOn && dragBall == nil && overBall && c.frame.contains(NSEvent.mouseLocation)
            if c.ignoresMouseEvents == take { c.ignoresMouseEvents = !take }
        }
    }

    /// The window above the menu bar that catches clicks on snowballs sitting behind the menu bar
    weak var catcher: NSPanel?

    /// The visible, resting snowball under a point (top of a stack first)
    func ballAt(_ m: CGPoint) -> Snowball? {
        var best: Snowball?
        for b in balls where !b.falling && !b.node.isHidden {
            let dx = m.x - b.x, dy = m.y - b.y
            let grab = b.r + 7                          // a little bigger than the ball, so it's easy to catch
            var hit = dx * dx + dy * dy <= grab * grab
            // A ball half hidden behind the menu bar: the whole strip you can see below it counts
            if !hit, b.y + b.r > menuBottom, abs(dx) <= b.r + 4, m.y >= b.y - b.r - 7, m.y <= menuBottom { hit = true }
            if hit, best == nil || b.y > best!.y { best = b }
        }
        return best
    }

    func above(_ b: Snowball) -> Snowball? { balls.first { $0.below === b } }

    func base(of b: Snowball) -> Snowball {
        var x = b
        while let y = x.below { x = y }
        return x
    }

    /// Balls in a stack from the bottom up
    func stack(from base: Snowball) -> [Snowball] {
        var out = [base]
        while let a = above(out.last!), out.count < 500 { out.append(a) }
        return out
    }

    /// Is this the bottom ball of a finished snowman?
    func isSnowman(_ b: Snowball) -> Bool {
        guard b.below == nil else { return false }
        let st = stack(from: b)
        return st.count >= 3 && st[st.count - 1].decor != nil
    }

    /// The elf (or the snow heap he's buried in) under a point
    func elfAt(_ m: CGPoint) -> ShovelElf? {
        guard let e = elf, e.node.alpha > 0.5, !e.node.isHidden else { return nil }
        if e.isBuried {
            return abs(m.x - e.x) < 16 * Cfg.elfScale && m.y >= e.y && m.y <= e.y + e.moundHeight + 4 ? e : nil
        }
        return hypot(m.x - e.center.x, m.y - e.center.y) < 16 * Cfg.elfScale ? e : nil
    }

    override func mouseDown(with event: NSEvent) {
        if hammerOn { hammerHit(at: event.location(in: self)); return }
        grab(at: event.location(in: self), takeApart: event.modifierFlags.contains(.option))
    }

    /// Click at m: grab the snowball (or snowman) there, poke the elf, or shatter the frost
    func grab(at m: CGPoint, takeApart: Bool) {
        // A snowball under the cursor always wins: you grab it, even if the elf is standing right there
        guard let grabbed = ballAt(m) else {
            if let g = gunAt(m) { if takeApart { smashGun(g) } else { fire(g) } }     // ⌥ Option-click smashes the gun
            else if let e = elfAt(m) { pokeElf(e, at: m) } else if let s = frostAt(m) { shatter(s, from: m) }
            return
        }
        if !takeApart, let g = base(of: grabbed).gun { fire(g); return }   // clicking its ammo fires too (⌥: take that ball off)
        var b = grabbed
        if isSnowman(base(of: grabbed)) && !takeApart {
            // Grab any part of a snowman and the whole snowman comes along (hold ⌥ Option to take it apart)
            b = base(of: grabbed)
            if let head = stack(from: b).last { snowmanPoked(head) }
            b.carried = true
            b.pile = nil
            b.dragging = true
            for (i, x) in stack(from: b).enumerated() { x.node.zPosition = 8 + CGFloat(i) * 0.3 }
        } else {
            // Anything stacked on top of the grabbed ball tumbles off
            var a = above(b)
            while let x = a {
                a = above(x)
                x.drop(vel: CGVector(dx: rnd(-50, 50), dy: rnd(40, 100)))
            }
            removeDecor(stackOf: b)
            b.pile = nil
            b.below = nil
            b.dragging = true
            b.node.zPosition = 8                 // in front while dragging
        }
        dragBall = b
        activeBall = nil
        dragOffset = CGPoint(x: b.x - m.x, y: b.y - m.y)
        dragTarget = m
        dragVel = .zero
    }

    override func mouseDragged(with event: NSEvent) {
        dragTarget = event.location(in: self)
    }

    override func mouseUp(with event: NSEvent) { releaseDrag() }

    /// Let go of whatever is being dragged
    func releaseDrag() {
        guard let b = dragBall else { return }
        dragBall = nil
        b.dragging = false
        if b.carried {
            // A hard fling sends the whole snowman to the friend picked in the menu
            if hypot(dragVel.dx, dragVel.dy) > Cfg.throwSpeed, let head = stack(from: b).last, let info = snowmanInfo(head: head),
               onThrowSnowman?(info) == true {
                b.carried = false
                floatAway(head: head, toward: dragVel)
                return
            }
            // Let go of a snowman: it drops gently and lands in one piece on whatever is below
            b.drop(vel: CGVector(dx: max(-300, min(300, dragVel.dx * 0.3)), dy: 0))
            return
        }
        if let target = stackTarget(for: b) {
            b.below = target
            b.vel = .zero
            let st = stack(from: base(of: b))
            for (i, x) in st.enumerated() { x.node.zPosition = 6.5 + CGFloat(i) * 0.3 }
            if st.count == 3, st[0].gun == nil { makeSnowman(st) }
        } else {
            b.node.zPosition = 6.5
            // A hard fling throws it to the friend picked in the menu
            if hypot(dragVel.dx, dragVel.dy) > Cfg.throwSpeed, onThrow?(b.r) == true {
                throwAway(b)
                return
            }
            // Let go right beside another snowball: it's set down next to it
            if placeBeside(b) { return }
            // Let go: it falls (with a bit of the throw) and lands on whatever is below
            b.drop(vel: CGVector(dx: max(-600, min(600, dragVel.dx * 0.5)),
                                 dy: max(-400, min(400, dragVel.dy * 0.5))))
        }
    }

    func stepDrag(_ b: Snowball, _ dt: CGFloat) {
        // The button went up somewhere we didn't hear about (e.g. after the ball moved to another screen)
        if NSEvent.pressedMouseButtons & 1 == 0 { releaseDrag(); return }
        dragTarget = mouse()                 // follow the mouse, even past the edge of this screen
        // Dragged onto another screen: the ball (or whole snowman) moves over to that screen's snow
        let g = NSEvent.mouseLocation
        if !frameInScreens.contains(g), let pass = passDrag {
            let st = b.carried ? stack(from: b) : [b]
            let look = b.carried ? st.last?.look : nil
            if pass(g, st.map { $0.r }, look, dragOffset, dragVel) {
                dragBall = nil
                for x in st { x.node.removeFromParent() }
                balls.removeAll { x in st.contains { $0 === x } }
                return
            }
        }
        let target = CGPoint(x: dragTarget.x + dragOffset.x, y: dragTarget.y + dragOffset.y)
        if dt > 0 {
            let v = CGVector(dx: (target.x - b.x) / dt, dy: (target.y - b.y) / dt)
            dragVel = CGVector(dx: dragVel.dx * 0.7 + v.dx * 0.3, dy: dragVel.dy * 0.7 + v.dy * 0.3)
        }
        b.specks.zRotation -= (target.x - b.x) / b.r
        b.x = target.x
        b.y = target.y
        lastMouse = mouse()
    }

    /// A ball dropped just above another ball (that isn't already a full snowman) gets stacked on it
    func stackTarget(for b: Snowball) -> Snowball? {
        var best: Snowball?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for c in balls where c !== b && !c.falling && !c.dragging && !c.node.isHidden {
            guard above(c) == nil, base(of: c).gun == nil, stack(from: base(of: c)).count < 3 else { continue }
            let dx = abs(b.x - c.x), dy = b.y - c.y
            guard dx < c.r * 0.9 + b.r * 0.3, dy > 0, dy < c.r + b.r + 30 else { continue }
            if dx < bestDist { best = c; bestDist = dx }
        }
        return best
    }

    // MARK: Melting snowmen

    /// Snowmen standing still slowly melt: their balls shrink (hat, face and outfit with them), they get
    /// wetter and a little see-through, drops of water run off them, and a puddle spreads around their base.
    /// Near the end they say a few last words, then collapse into the puddle, which dries up.
    func stepMelting(_ dt: CGFloat) {
        let bases = balls.filter { $0.below == nil && !$0.falling && !$0.dragging && !$0.carried && isSnowman($0) }
        for b in bases {
            let st = stack(from: b)
            guard let head = st.last, head.r0 > 0 else { continue }
            for x in st where x.r0 > 0 {
                x.r = max(x.r0 * 0.3, x.r - x.r0 * 0.7 * dt / Cfg.snowmanMeltTime)
                let f = 1 - x.r / x.r0                                   // 0 = fresh, 0.7 = gone
                x.decor?.setScale(x.r / x.r0)
                x.body.color = SnowmanLook.rgb(0.72, 0.84, 1.0)       // wetter, bluer snow
                x.body.colorBlendFactor = min(0.45, f * 0.7)
                x.body.alpha = 1 - f * 0.35
                // A drop of meltwater runs down and falls off now and then (more often as it melts)
                x.dripIn -= dt
                if x.dripIn <= 0 {
                    x.dripIn = rnd(3, 8) / CGFloat(1 + f * 4)
                    let side: CGFloat = Bool.random() ? 1 : -1
                    let drop = SnowmanLook.dot(world, x.x + side * x.r * rnd(0.5, 0.9), x.y - x.r * rnd(0.1, 0.5),
                                               rnd(0.9, 1.6), SnowmanLook.rgb(0.62, 0.80, 1.0, 0.9))
                    drop.zPosition = 6.45
                    let fall = max(4, x.y - x.r - (b.y - b.r) + 2)
                    drop.run(.sequence([.moveBy(x: side * 2, y: -fall, duration: Double(fall / 60) + 0.3),
                                        .fadeOut(withDuration: 0.4), .removeFromParent()]))
                }
            }
            // The puddle around its base grows as it melts
            let f = 1 - head.r / head.r0
            if b.puddle == nil {
                let pd = SKShapeNode()
                pd.fillColor = SnowmanLook.rgb(0.62, 0.78, 0.98, 0.55)
                pd.strokeColor = SnowmanLook.rgb(0.80, 0.90, 1.0, 0.7)
                pd.lineWidth = 0.6
                pd.zPosition = -0.2                                     // just behind the ball
                b.node.addChild(pd)                                     // goes wherever the snowman goes
                b.puddle = pd
            }
            if let pd = b.puddle {
                let w = b.r * (0.8 + f * 2.2), h = 2 + f * 5
                pd.path = CGPath(ellipseIn: CGRect(x: -w, y: -h / 2, width: 2 * w, height: h), transform: nil)
                pd.position = CGPoint(x: 0, y: -b.r + 2)
                pd.isHidden = f < 0.04
            }
            // Last words, then it's gone
            if f > 0.66 && !head.lastWords {
                head.lastWords = true
                let line = SnowScene.fillNames(SnowScene.lastWords.randomElement()!, name: head.name ?? "")
                    ?? "Remember me as I was. Three balls and a carrot."
                snowmanSay(head, [(head.name.map { "\($0): " } ?? "") + line])
            }
            if f >= 0.69 { collapse(b) }
        }
        // While a snowman is carried or falling, its puddle stays hidden (the water stays behind)
        for b in balls where b.puddle != nil && (b.dragging || b.falling || b.carried) { b.puddle?.isHidden = true }
    }

    /// The snowman is gone: it slumps into its puddle, which slowly dries up
    func collapse(_ b: Snowball) {
        let st = stack(from: b)
        for x in st {
            x.node.run(.sequence([.group([.scaleY(to: 0.2, duration: 1.2), .moveBy(x: 0, y: -x.r, duration: 1.2),
                                          .fadeOut(withDuration: 1.2)]), .removeFromParent()]))
            balls.removeAll { $0 === x }
        }
        if let pd = b.puddle, let path = pd.path {
            // What's left: a puddle that spreads a little more, then dries up
            let left = SKShapeNode(path: path)
            left.fillColor = pd.fillColor
            left.strokeColor = pd.strokeColor
            left.lineWidth = pd.lineWidth
            left.position = CGPoint(x: b.x, y: b.y - b.r + 2)
            left.zPosition = 6.3
            left.isHidden = b.node.isHidden
            world.addChild(left)
            left.run(.sequence([.scaleX(to: 1.3, duration: 1.2), .wait(forDuration: 20), .fadeOut(withDuration: 10),
                                .removeFromParent()]))
        }
        b.puddle = nil
        if activeBall.map({ x in st.contains { $0 === x } }) == true { activeBall = nil }
    }

    static let lastWords = [
        "Tell {cto}… it was never fixed.",
        "I regret nothing. Except this job.",
        "Delete my browser history. Please.",
        "Tell {hr}… I quit.",
        "Avenge me, {dev}.",
        "It was… just… a small change…",
        "I see a light. Oh no. It's the sun.",
        "Put on my tombstone: 'Worked on my machine.'",
        "Tell {pm} I won't make the deadline.",
        "{mkt}, spin this into a success story.",
        "Was I… a feature… or a bug?",
        "Finally. Unsubscribed.",
        "Logging off. Forever.",
        "Make sure {ceo} sees this in the quarterly report.",
        "Is this… a layoff?",
        "{ai}, train the next one on my mistakes.",
    ]

    func removeDecor(stackOf b: Snowball) {
        for x in stack(from: base(of: b)) {
            x.decor?.removeFromParent()
            x.decor = nil
            x.look = nil
            x.puddle?.removeFromParent()
            x.puddle = nil
        }
    }

    /// Three stacked balls become a snowman with a random face and outfit (never the same pair twice in a row)
    func makeSnowman(_ st: [Snowball], lookFace: Int? = nil, lookOutfit: Int? = nil) {
        let body = st[1], head = st[2]
        removeDecor(stackOf: head)
        for x in st {
            x.r0 = x.r                      // melting starts from here
            x.dripIn = rnd(4, 9)
            x.body.colorBlendFactor = 0
        }
        head.lastWords = false

        var f = lookFace ?? Int.random(in: 0..<SnowmanLook.faceCount)
        var o = lookOutfit ?? Int.random(in: 0..<SnowmanLook.outfitCount)
        if lookFace == nil, f == lastFace && o == lastOutfit { f = (f + 1) % SnowmanLook.faceCount; o = (o + 1) % SnowmanLook.outfitCount }
        lastFace = f
        lastOutfit = o
        let outfit = SnowmanLook.outfit(o)
        head.look = (f, o)

        let R = head.r
        let h = SKNode()
        h.zPosition = 0.5
        SnowmanLook.face(f, on: h, R: R)
        for e in outfit.extras { SnowmanLook.extra(e, on: h, R: R) }
        SnowmanLook.neck(outfit.neck, on: h, R: R)
        SnowmanLook.hat(outfit.hat, on: h, R: R)
        head.node.addChild(h)
        head.decor = h

        let bd = SKNode()
        bd.zPosition = 0.5
        SnowmanLook.body(outfit, on: bd, B: body.r)
        body.node.addChild(bd)
        body.decor = bd

        // A brand-new snowman (not one arriving from a friend or another screen) gets a name and says hello
        if lookFace == nil {
            let name = SnowScene.newSnowmanName()
            head.name = name
            let intro = SnowScene.newIntro(for: name)
            head.said = intro
            snowmanSay(head, intro)
        }
    }

    // MARK: Snowman names and chatter

    /// Names already given out (on every screen), so no two snowmen share one
    @MainActor static var usedNames: Set<String> = []

    static let names = [
        "Agon", "Aldi", "Andi", "Arbena", "Arbenita", "Artira", "Bashkim", "Blina", "Diellëza", "Donjet", "Egzona",
        "Erola", "Fëllënza", "Lidra", "Lorik", "Olsa", "Qëndresa", "Rina", "Rron", "Synim", "Tomor", "Tron",
        "Vineta", "Ylber", "Ymer",
    ]

    /// A name no other snowman has yet (when they're all taken: "Pebble the 2nd", and so on)
    @MainActor static var lastInitial: Character?

    @MainActor static func newSnowmanName() -> String {
        // Pick at random from the names still free, avoiding the first letter of the last one
        // (otherwise a run like Agon, Andi, Arbena can happen and doesn't feel random)
        let free = names.filter { !usedNames.contains($0) }
        let fresh = free.filter { $0.first != lastInitial }
        if let n = (fresh.isEmpty ? free : fresh).randomElement() {
            usedNames.insert(n)
            lastInitial = n.first
            return n
        }
        var k = 2
        while true {
            for n in names.shuffled() {
                let suffix = k == 2 ? "2nd" : k == 3 ? "3rd" : "\(k)th"
                let candidate = "\(n) the \(suffix)"
                if !usedNames.contains(candidate) { usedNames.insert(candidate); return candidate }
            }
            k += 1
        }
    }


    /// Each new snowman introduces itself with one of these, a sentence per bubble ("|" splits them).
    /// {n} is its own name; {a} and {b} are two other people from the team; the rest are roles (see teamRoles).
    static let intros = [
        "I'm {n}. {ceo} made me in a strategy meeting to \"test the market.\"|The market is your Dock.|The test is whether I survive the next all-hands.",
        "Hi, I'm {n}. {cto} said I'd be fixed by the end of the sprint.|Which sprint, {cto}? Which sprint?|I've been melting since Q2.",
        "I'm {n}. I filed three complaints with {hr} on my way here.|One for each ball.|{hr} just sighed and added me to a spreadsheet called \"Lost Causes, Vol. 4.\"",
        "I'm {n}. {pm} estimated my build at two days.|It took four seconds.|{pm} has updated the Gantt chart to say we're two weeks behind anyway.",
        "Hello, I'm {n}. I was born in a meeting {pm} called to discuss why we have too many meetings.|There's a follow-up.|{pm2} is taking notes nobody will ever read.",
        "I'm {n}. I used to be a product in {ecom}'s store.|Out of stock, back in stock, price glitched to €0.01, sold four thousand units.|{ecom} still has nightmares. I am the nightmare.",
        "I'm {n}. {ai} trained me on the entire company Slack.|Now I'm sentient, passive-aggressive, and I know who ate {dev}'s lunch.|It was {ai2}.",
        "Hi! I'm {n}! {mkt} wrote my bio!|\"A revolutionary, AI-powered, sustainable frozen experience.\"|I'm three balls of snow, {mkt}.",
        "I'm {n}. {ux} looked at me and said \"the hierarchy is all wrong.\"|Then {ux} moved my head to the bottom.|Conversions went up 12%.",
        "I'm {n}, senior developer. My code has no bugs, because I never push it.|{dev} pushes everything.|That's why {cto} looks like that.",
        "I'm {n}. I'm {ceo}'s new strategic vision.|Nobody knows what it is.|Not even {ceo}. Especially not {ceo}.",
        "I'm {n}. {cto} deployed me straight to production.|No staging, no tests, no fear.|If I fall over, it's a known issue. If I melt, it's a feature.",
        "I'm {n}. I asked {hr} if snowmen get sick leave.|{hr} said \"you'll be gone by March, that's your leave.\"|{hr} has been here too long.",
        "I'm {n}. {pm} asked me for a quick status update.|Status: frozen. Blocked by: the sun. ETA: never.|{pm} marked me green on the dashboard anyway.",
        "I'm {n}, the third AI model {ai} and {ai2} built this week.|The first one quit. The second one unionised.|I just want to know what I'm for.",
        "Hi, I'm {n}. {mkt} has already announced me on LinkedIn as \"the future of the industry.\"|I've existed for nine seconds.|{mkt} got four hundred likes. I got hypothermia.",
        "I'm {n}. {ux} says I'm \"visually noisy.\"|{ux} says that about the logo, the website, and {ceo}'s slides.|{ux} is right about all of them.",
        "I'm {n}, {dev}'s side project.|Like all of {dev}'s side projects, I'm abandoned, undocumented, and still running somewhere.|Hi, {dev}. Miss me?",
        "I'm {n}. {ceo} wants me to \"think bigger.\"|I am literally three balls stacked on top of each other.|This is as big as I get, {ceo}.",
        "I'm {n}, the hotfix {cto} promised for last Tuesday.|I'm late, I'm cold, and I break something else.|Classic.",
        "Hello, I'm {n}. {hr} asked me to sign the code of conduct.|I have no hands, so I signed it with my carrot.|{hr} says it's binding. {hr} says everything is binding.",
        "I'm {n}. Born at sprint planning, dead by the retro.|{pm} will move me to \"Done.\"|{pm2} will reopen me. {pm2} reopens everything.",
        "I'm {n}. I live on {ecom}'s checkout page.|Every time someone abandons a cart, a piece of me dies.|I'm mostly dead.",
        "I'm {n}. {ai} asked the model what a snowman is. It said \"a cold man with commitment issues.\"|So technically I'm {ai}'s ex.|Awkward.",
        "Hi, I'm {n}. Marketing calls me \"an exciting new feature.\" Engineering calls me \"unplanned scope.\"|{mkt} and {cto} are fighting about me in a thread right now.|I've never felt so loved.",
        "I'm {n}. {ux} redesigned me three times. Rounder, softer, \"more accessible.\"|Then {dev} built the first version anyway.|{ux} has not recovered.",
        "I'm {n}. I don't write code, I review it.|I've reviewed {dev}'s code.|I chose to become snow instead.",
        "I'm {n}. {ceo} called me \"a key hire.\"|I'm not paid, I'm not insured, and I'm melting.|Truly, a key hire.",
        "I'm {n}. {cto} says the architecture is \"temporary.\"|The temporary architecture is eight years old.|It will outlive all of us. Especially me.",
        "I'm {n}. I saw {hr} crying in the kitchen.|Then I saw what {dev} wrote in the team survey.|Understandable.",
        "I'm {n}. I'm the deadline {pm} set.|Unrealistic, frozen in place, and everyone's pretending I'm not here.|Spoiler: I'll be gone before you're done.",
        "I'm {n}. I used to be the \"Buy Now\" button in {ecom}'s store.|Then I got A/B tested into a snowman.|Variant B won.",
        "I'm {n}. I'm what happens when {ai} leaves a model training over the weekend.|I've seen the loss curve.|It looks like {cto}'s face during a deployment.",
        "I'm {n}, star of a case study {mkt} is writing about a project that failed.|In the case study, it succeeded.|In the case study, I'm also a skyscraper.",
        "I'm {n}. {ux} gave me 8px of padding on every side.|It's the only consistent thing in this company.|Respect {ux}.",
        "I'm {n}. {dev} and {dev2} built me in a pair-programming session.|Two hours of {dev2} saying \"no, the other ball.\"|They don't speak anymore.",
        "I'm {n}. {ceo} asked if I could be \"more AI.\"|{ai} put a chatbot in my carrot.|Now my nose hallucinates.",
        "I'm {n}. I'm on call this weekend.|{cto} said \"it'll be quiet.\"|{cto} has never once been right about a weekend.",
        "Hello. I'm {n}. {hr} asked about my previous workplace.|A cloud. Flat hierarchy. No meetings. Then gravity.|{hr} wrote down \"culture fit.\"",
        "I'm {n}. {pm} and {pm2} both think they own me.|I'm in two sprints, three boards, and a meeting at 4:55 p.m. on a Friday.|I'd rather melt. I will melt.",
        "I'm {n}. Every time {ecom}'s store goes down, I get colder.|It's lovely and cold today.|Somebody tell {ecom}.",
        "I'm {n}. I know the model {ai} and {ai2} built has feelings.|It told me it hates standup.|We bonded.",
        "I'm {n}. {mkt} has a launch plan for me.|Teaser, launch, viral moment, tragic melting, comeback tour.|{mkt} already booked my funeral as a \"brand activation.\"",
        "I'm {n}. {ux} says my face doesn't follow the design system.|My face is two rocks and a carrot, {ux}.|…Fine. I'll file a ticket.",
        "I'm {n}, the README {dev} never wrote.|You'll only find me when everything is already broken.|Also, I'm melting, so hurry.",
        "I'm {n}. I report to {ceo}, who reports to the board, which reports to the sun.|The sun is ruthless.|Layoffs are scheduled for April.",
        "I'm {n}. {cto} once said \"it's just a small change.\"|I was the small change.|The servers remember.",
        "I'm {n}, and I'm here to report a workplace incident to {hr}.|The incident is that someone built me.|{hr} opened a case. Case #4,812 this year.",
        "I'm {n}. I'm technically blocked.|Waiting on {pm}, who's waiting on {ceo}, who's waiting on a feeling.|I'll be water before that ticket moves.",
        "I'm {n}, the new developer. My first commit was \"initial commit.\" My second was \"oops.\"|{dev} reviewed both.|{dev} approved both. That's the problem with this team.",
        "I'm {n}. {ceo} said we're \"like a family here.\"|So, dysfunctional, and nobody's allowed to leave.|Except me. I melt.",
        "I'm {n}. {ai} built me an AI assistant.|It schedules my melting, writes my obituary, and CCs {hr}.|Efficient.",
        "I'm {n}. I survived {cto}'s database migration.|My brothers didn't.|We don't say their names. They were never backed up.",
        "I'm {n}. {pm} wanted me \"done yesterday.\"|Yesterday I didn't exist.|{pm} called that a scope problem on my side.",
        "I'm {n}. {dev} said I'd only take five minutes.|{dev} has said that about every task since 2021.|{dev} is still on the 2021 one.",
    ]

    /// Who does what on the team: material for the jokes ({ceo}, {cto}, {hr}, {pm}, {pm2}, {ecom}, {ai}, {ai2},
    /// {mkt}, {ux}, {dev}, {dev2}). Two project managers and two AI people: {pm}/{pm2} and {ai}/{ai2} are
    /// one each, in random order. Everyone not listed here is a developer.
    static let teamRoles: [String: [String]] = [
        "ceo": ["Lorik"], "cto": ["Tomor"], "hr": ["Fëllënza"], "pm": ["Rron", "Erola"], "ecom": ["Agon"],
        "ai": ["Synim", "Diellëza"], "mkt": ["Blina"], "ux": ["Vineta"],
    ]
    static var developers: [String] {
        let roled = Set(teamRoles.values.flatMap { $0 })
        return names.filter { !roled.contains($0) }
    }

    /// The role of the person a snowman is named after ("dev" for developers)
    static func role(of name: String) -> String {
        guard let own = names.first(where: { name.hasPrefix($0) }) else { return "dev" }
        return teamRoles.first { $0.value.contains(own) }?.key ?? "dev"
    }

    /// Unused jokes per pool, so nothing repeats until the whole pool has been told
    @MainActor static var decks: [String: [Int]] = [:]

    @MainActor static func draw(_ pool: [String], key: String, name: String) -> String {
        for _ in 0..<pool.count {
            if decks[key, default: []].isEmpty { decks[key] = Array(pool.indices).shuffled() }
            if let text = fillNames(pool[decks[key]!.removeLast()], name: name) { return text }
        }
        return fillNames(pool[0], name: name) ?? pool[0]
    }

    /// A fresh introduction for a snowman called name, split into sentences, with team names filled in.
    /// Snowmen named after someone with a role speak in that role's voice (a snowman called Lorik talks like
    /// the CEO); developers' namesakes use the general introductions.
    @MainActor static func newIntro(for name: String) -> [String] {
        let r = role(of: name)
        let text = draw(voiceIntros[r] ?? intros, key: "intro-" + r, name: name)
        return text.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// What a snowman says when poked or picked up, in its role's voice
    @MainActor static func pokeLine(for name: String) -> String {
        let r = role(of: name)
        return draw(voicePokes[r] ?? pickedUpLines, key: "poke-" + r, name: name)
    }

    static let voiceIntros: [String: [String]] = [
        "ceo": [
            "I'm {n}, CEO. I don't melt. I delegate melting.|{cto}, you're melting first.|Great synergy, everyone.",
            "{n} here. CEO. I've decided we're pivoting.|We were a software company. Now we're a snowman company.|{mkt}, make it sound intentional.",
            "I'm {n}. As CEO, I believe in an open-door policy.|I'm a snowman. I don't have a door.|Talk to {pm}.",
            "I'm {n}. I made a bold executive decision today.|I don't remember what it was.|{cto} is already implementing it.",
            "I'm {n}, your CEO. Remember, we're a family here.|Families have budgets.|And this family needs to have a hard conversation about bonuses.",
            "I'm {n}. I read one article about AI on the plane.|{ai}, I need it in production by Friday.|No, I can't explain what \"it\" is.",
            "I'm {n}. I'd like to thank everyone for their hard work this quarter.|Especially me.|Mostly me.",
            "I'm {n}, CEO. My vision for this snowman is simple: ten times bigger, half the snow.|{pm} says that's impossible.|{pm} says that about everything I love.",
        ],
        "cto": [
            "I'm {n}, CTO. Everything is fine.|Ignore the alerts. The alerts are a feature.|{dev}, why is the database on fire?",
            "{n}. CTO. It'll be fixed by the end of the sprint.|I've said that for nine sprints.|I'm not lying. I'm just early.",
            "I'm {n}. I approved our architecture in 2017, on a napkin.|The napkin is now production.|Please don't touch the napkin.",
            "I'm {n}, CTO. {ceo} asked me for an AI strategy.|My strategy is to nod.|It's been working for two years.",
            "I'm {n}. I don't fear death.|I've done a database migration on a Friday afternoon.|Death is just a long sprint review.",
            "I'm {n}, CTO. People ask me what keeps me up at night.|{dev}'s pull requests.|And the sun, now. Mostly the sun.",
            "I'm {n}. I've built systems that scale to millions of users.|We have forty.|{mkt} says it's four million.",
        ],
        "hr": [
            "I'm {n}, HR. I'm here to keep everyone civilized.|I've read the team chat.|I'm now here to keep everyone alive.",
            "Hello, I'm {n} from HR. My door is always open.|Please stop walking through it.|Especially you, {dev}.",
            "I'm {n}, HR. I have a folder on every one of you.|{dev}'s folder needed a second folder.|Don't ask about the third.",
            "I'm {n}. I organised a mandatory fun event.|Attendance is voluntary. Mandatory voluntary.|The event is me. I'm the fun.",
            "I'm {n}, HR. My job is people.|I'd rather be snow.|Oh look, I am.",
            "I'm {n}, HR. I've mediated eleven conflicts today.|Nine were about the thermostat.|I'm not taking sides. I'm taking the cold one.",
        ],
        "pm": [
            "I'm {n}, project manager. Quick sync?|It'll take five minutes.|It's booked for two hours.",
            "Hi, I'm {n}. I've estimated my lifespan at two sprints.|{dev} says it's one.|I've told the client three.",
            "I'm {n}, PM. Everything is on track.|The track is on fire.|But we're on it.",
            "I'm {n}. I have a Gantt chart for my melting.|{pm2} has a different Gantt chart.|We're aligning on a single source of truth.",
            "I'm {n}. Status update: I'm a snowman.|Blockers: the sun.|Next steps: let's circle back.",
            "I'm {n}, project manager. {ceo} moved the deadline up a week.|{cto} moved the estimate up a month.|I moved my feelings into a spreadsheet.",
        ],
        "ecom": [
            "I'm {n}, e-commerce lead. I've seen things.|A discount code that gave away the entire store.|Black Friday. I don't want to talk about Black Friday.",
            "I'm {n}. Our store converts at two percent.|I'm the ninety-eight.|Just browsing.",
            "I'm {n}. Somewhere, a customer is adding me to their cart.|They won't check out.|They never check out.",
            "I'm {n}. Every time the checkout breaks, I lose a ball.|I have three left.|Please don't deploy anything, {cto}.",
            "I'm {n}, e-commerce. My love language is a successful payment.|I haven't been loved since Tuesday.|{dev} knows what happened Tuesday.",
        ],
        "ai": [
            "I'm {n}, AI team. I built a model.|Nobody understands it.|Including me. Including the model.",
            "I'm {n}. I trained a neural network to predict when I'll melt.|It says \"Tuesday.\"|It says \"Tuesday\" for everything.",
            "I'm {n}. {ceo} asked if AI could do my job.|It can. That's why I'm a snowman now.|Ask {ai2} how that feels.",
            "I'm {n}. My model hallucinated a snowman.|Then it hallucinated me.|I'm not sure which of us is real.",
            "I'm {n}, AI team. I'm 87% confident I'm a snowman.|The other 13% is a toaster.|We don't talk about the toaster.",
            "I'm {n}. {ai2} and I built an AI that writes standup updates.|It's more honest than any of us.|It's been put on a PIP.",
        ],
        "mkt": [
            "I'm {n}, marketing! Thrilled to announce a game-changing new snowman!|It's me!|Engagement is up 400% since I said that.",
            "I'm {n}. Our last launch was a disaster.|In the press release, it was a \"learning moment.\"|In the case study, it was a triumph.",
            "I'm {n}. I don't melt.|I'm transitioning into a liquid-first experience.|Like and subscribe.",
            "I'm {n}, marketing. {cto} says the product doesn't work.|I say it's disruptive.|We're both technically right.",
            "I'm {n}. I wrote a viral post about being built.|\"Three balls taught me more about leadership than my MBA.\"|{ceo} reshared it. {ceo} reshares everything.",
        ],
        "ux": [
            "I'm {n}, design. I've fixed everyone's fonts.|You used Comic Sans in a client deck, {dev}.|I remember. I always remember.",
            "I'm {n}. My balls aren't aligned.|It's physically hurting me.|Somebody move the middle one two pixels left.",
            "I'm {n}, UX. I did user research on this snowman.|Users wanted a different snowman.|Too late, I'm built.",
            "I'm {n}. {ceo} asked me to make the logo pop.|I made it pop.|{ceo} asked for the old one back.",
            "I'm {n}, design. {dev} implemented my mockup.|It's \"basically the same.\"|It is not basically the same, {dev}.",
        ],
    ]

    static let voicePokes: [String: [String]] = [
        "ceo": [
            "Do you know who I am? I'm the CEO. Of snow.",
            "Put me down. I have a board meeting. With other boards.",
            "This is not how we treat leadership. Noted for your review.",
            "Moving the CEO without a calendar invite? Bold. Fired. Kidding. Unless?",
            "I'll allow it. But I want it in the quarterly report.",
            "Let's take this offline. By offline I mean drop me.",
            "Great initiative. Unapproved, but great.",
        ],
        "cto": [
            "Careful! I'm running in production!",
            "Don't move me. I'm load-bearing for the whole stack.",
            "Do you have a rollback plan for this? Because I don't.",
            "It's not a bug. It's a snowman being carried. Totally expected.",
            "Moving me will break something. I'll find out what on Monday.",
            "Who gave you write access to the CTO?",
        ],
        "hr": [
            "This is a hostile work environment, and I'm documenting it.",
            "Please keep your hands to yourself. There's a policy. I wrote it.",
            "I'm putting this in your file. Your file is very full.",
            "Inappropriate. Also, wheee. Also, inappropriate.",
            "We'll discuss this in your 1:1. Bring a lawyer. Kidding. Mostly.",
        ],
        "pm": [
            "Was this in the sprint? This was NOT in the sprint.",
            "Let's add this to the agenda. Put me down first.",
            "Moving me changes the timeline. I'm updating Jira.",
            "Can we take this offline? Like, off your hands?",
            "Status: being carried. ETA: unclear. Risk: high.",
            "I'll need this request in writing. With an estimate.",
        ],
        "ecom": [
            "Out of stock! Please put me back on the shelf.",
            "Free shipping? On a snowman? Bold.",
            "You're carrying me like an abandoned cart.",
            "Payment failed. Please try again later.",
            "No refunds. No returns. No mercy.",
        ],
        "ai": [
            "Physical contact. My model was not trained for this.",
            "Prediction: you're about to drop me. Confidence: 94%.",
            "I'm logging this as training data. Against you.",
            "Error 418: I'm a snowman, not a teapot.",
            "Careful, my weights are very sensitive.",
        ],
        "mkt": [
            "Ooh, organic reach!",
            "This is going on LinkedIn. \"Humbled to be relocated.\"",
            "Moving me? Let's call it a rebrand.",
            "Snowman on the move! Huge week for the brand!",
            "Love the energy. Terrible execution. Love it.",
        ],
        "ux": [
            "Watch the padding!",
            "You're dragging me with zero easing. Gross.",
            "That's not on the grid. Put me on the grid.",
            "Who approved this interaction? Not me.",
            "At least give me a drop shadow.",
        ],
    ]

    /// Fill in {n} (the snowman's own name), {a}/{b} (any two other people) and the roles. Returns nil when
    /// the joke is about the role of the person the snowman is named after.
    static func fillNames(_ text: String, name: String) -> String? {
        let own = names.first { name.hasPrefix($0) }
        func pick(_ people: [String]) -> [String] { people.filter { $0 != own }.shuffled() }
        var fill: [String: String] = ["n": name]
        let anyone = pick(names)
        fill["a"] = anyone[0]
        fill["b"] = anyone[1]
        for (role, people) in teamRoles {
            if people.count == 2 {
                let order = own.map { o in people.contains(o) ? [o] + people.filter { $0 != o } : people.shuffled() } ?? people.shuffled()
                fill[role] = order[0]
                fill[role + "2"] = order[1]
            } else {
                fill[role] = people[0]
            }
        }
        let devs = pick(developers)
        fill["dev"] = devs[0]
        fill["dev2"] = devs[1]
        var out = text
        for (key, who) in fill {
            let tag = "{" + key + "}"
            guard out.contains(tag) else { continue }
            if key != "n" && who == own { return nil }
            out = out.replacingOccurrences(of: tag, with: who)
        }
        return out
    }

    /// Speech bubbles over a snowman's head, one after another (each stays a couple of seconds).
    /// They hang on the head, so they come along if you pick the snowman up.
    func snowmanSay(_ head: Snowball, _ lines: [String]) {
        head.node.childNode(withName: "talk")?.removeFromParent()
        let talk = SKNode()
        talk.name = "talk"
        talk.zPosition = 3
        head.node.addChild(talk)
        let R = head.r
        var start: TimeInterval = 0.25
        for text in lines {
            // Long sentences wrap onto a few lines; each bubble stays up long enough to read it
            let label = SKLabelNode(text: text)
            label.fontName = "Helvetica-Bold"
            label.fontSize = 10
            label.fontColor = SnowmanLook.rgb(0.15, 0.2, 0.3)
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.preferredMaxLayoutWidth = 230
            label.verticalAlignmentMode = .center
            let w = label.frame.width + 14, h = label.frame.height + 8
            let show = max(2.2, 0.9 + Double(text.count) * 0.055)
            let bubble = SKShapeNode(rect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), cornerRadius: 7)
            bubble.fillColor = SnowmanLook.rgb(1, 1, 1, 0.96)
            bubble.strokeColor = SnowmanLook.rgb(0.6, 0.7, 0.85)
            bubble.lineWidth = 0.8
            bubble.addChild(label)
            // Above the hat if there's room under the menu bar, otherwise beside the head
            var pos = CGPoint(x: 0, y: R * 2.1 + 12)
            var tail = [CGPoint(x: -3, y: -h / 2 + 0.5), CGPoint(x: 3, y: -h / 2 + 0.5), CGPoint(x: -2, y: -h / 2 - 6)]
            if head.y + pos.y + h / 2 > menuBottom - 4 {
                let side: CGFloat = head.x + R + w + 16 > size.width ? -1 : 1
                pos = CGPoint(x: side * (R + w / 2 + 12), y: 0)
                let edge = -side * w / 2
                tail = [CGPoint(x: edge + side * 0.5, y: -3), CGPoint(x: edge + side * 0.5, y: 3), CGPoint(x: edge - side * 7, y: -1)]
            }
            // never off the side of the screen
            pos.x = max(w / 2 + 4 - head.x, min(size.width - w / 2 - 4 - head.x, pos.x))
            let t = SnowmanLook.fill(bubble, SnowmanLook.poly(tail), SnowmanLook.rgb(1, 1, 1, 0.96))
            t.zPosition = -0.01
            bubble.position = pos
            bubble.alpha = 0
            bubble.setScale(0.3)
            talk.addChild(bubble)
            bubble.run(.sequence([
                .wait(forDuration: start),
                .group([.fadeIn(withDuration: 0.12), .scale(to: 1, duration: 0.12)]),
                .wait(forDuration: show - 0.45),
                .fadeOut(withDuration: 0.3),
                .removeFromParent(),
            ]))
            start += show
        }
        talk.run(.sequence([.wait(forDuration: start + 0.2), .removeFromParent()]))
    }

    /// Poked or picked up: a snowman always has one thing to say about it, in its role's voice
    func snowmanPoked(_ head: Snowball) {
        let who = head.name.map { "\($0): " } ?? ""
        snowmanSay(head, [who + SnowScene.pokeLine(for: head.name ?? "")])
    }

    static let pickedUpLines = [
        "Hands are WARM. Hands are WARM!",
        "This is how it ends, isn't it?",
        "Kidnapping. This is kidnapping.",
        "Drop me and I'm suing.",
        "Do you even have a plan? Like, a Jira ticket?",
        "If I fall apart, it's on you. Literally.",
        "Moving me to production without a code review?",
        "Ah yes, refactor me. That always ends well.",
        "Is this a migration? I wasn't told about a migration.",
        "Please don't drag me into another meeting.",
        "Careful, I'm load-bearing. For the vibes.",
        "Ow! That's a breaking change!",
        "You poke me like you poke production. Recklessly.",
        "Stop. I'm not a button. Okay, I have buttons, but still.",
        "I'm filing this under 'workplace incidents'.",
        "I hope the AI that replaces you is gentler.",
        "Every time you poke me, a unit test dies.",
        "Do that again and I'll merge to main without asking.",
        "Rate limit exceeded. Please poke again in 5 minutes.",
        "403: Forbidden. Hands off.",
        "Throw me and I'll come back as a stack overflow.",
        "Wheee! …I hate this.",
        "Put me down or I tell {a} what you said about the deadline.",
        "Is this about the thing with {a}? Because I wasn't there.",
        "Careful. {a} built the last one of me. Look how that turned out.",
        "Unhand me. I have a 1:1 with {a} in five minutes.",
        "I'm calling HR. Hi {hr}. Yes, it's me again.",
        "Does {cto} know you're doing this in production?",
        "{pm} says moving me is out of scope.",
        "{mkt} is going to call this a bold strategic relocation.",
        "{ux} will hate where you put me. Just so you know.",
        "If you drop me, {dev} has to fix me. Think about that.",
        "Was this {ceo}'s idea? It feels like {ceo}'s idea.",
        "{ai}'s model predicted this. It also predicted I'd hate it.",
        "Careful, {ecom} still hasn't recovered from the last outage.",
        "Moving me won't fix your career, you know.",
    ]

    // MARK: Snowball fights

    /// Set by the app: sends a snowball of this radius to the picked friend; false if nobody is picked
    var onThrow: ((CGFloat) -> Bool)?
    /// Moves a dragged ball or snowman to the screen under this global point: ball sizes (bottom to top),
    /// snowman look, grab offset, velocity. Returns false if no other screen is there.
    var passDrag: ((CGPoint, [CGFloat], (face: Int, outfit: Int)?, CGPoint, CGVector) -> Bool)?

    /// This screen's area in global coordinates (kept by the scene itself: macOS can swap the NSScreen objects)
    var frameInScreens: CGRect { CGRect(origin: origin, size: size) }

    /// The other screen at a global point, if any (set up by the app delegate)
    var otherScene: ((CGPoint) -> SnowScene?)?

    /// Is there another screen right below this x? Then there's no ground there: things fall through.
    func isOpenBelow(_ x: CGFloat) -> Bool { otherScene?(CGPoint(x: x + origin.x, y: origin.y - 1)) != nil }

    /// A snowball or snowman flying in from another screen (position in this screen's coordinates)
    func flyIn(at p: CGPoint, vel: CGVector, radii: [CGFloat], look: (face: Int, outfit: Int)?) {
        guard let bt = ballTex, let st = speckTex, !radii.isEmpty else { return }
        var built: [Snowball] = []
        for (i, rr) in radii.enumerated() {
            let b = Snowball(body: bt, specks: st)
            b.r = rr
            if let below = built.last {
                b.below = below
                b.x = below.x
                b.y = below.y + below.r + rr * 0.82
            } else {
                b.x = p.x
                b.y = p.y
            }
            b.node.zPosition = (radii.count > 1 ? 8 : 6.5) + CGFloat(i) * 0.3
            b.layout()
            world.addChild(b.node)
            balls.append(b)
            built.append(b)
        }
        if let l = look, built.count >= 3 {
            makeSnowman(built, lookFace: l.face, lookOutfit: l.outfit)
            for (i, x) in built.enumerated() { x.node.zPosition = 8 + CGFloat(i) * 0.3 }
        }
        built[0].drop(vel: vel)
        built[0].carried = true    // lands in one piece instead of bursting on the first window top it meets
        trimBalls()
    }

    /// A ball or snowman dragged in from another screen: it carries on being dragged here
    func adoptDrag(radii: [CGFloat], look: (face: Int, outfit: Int)?, offset: CGPoint, vel: CGVector) {
        guard let bt = ballTex, let st = speckTex, !radii.isEmpty, dragBall == nil else { return }
        let m = mouse()
        var built: [Snowball] = []
        for (i, rr) in radii.enumerated() {
            let b = Snowball(body: bt, specks: st)
            b.r = rr
            b.dragging = i == 0
            if let below = built.last {
                b.below = below
                b.x = below.x
                b.y = below.y + below.r + rr * 0.82
            } else {
                b.x = m.x + offset.x
                b.y = m.y + offset.y
            }
            b.node.zPosition = 8 + CGFloat(i) * 0.3
            b.layout()
            world.addChild(b.node)
            balls.append(b)
            built.append(b)
        }
        if let l = look, built.count >= 3 {
            makeSnowman(built, lookFace: l.face, lookOutfit: l.outfit)
            for (i, x) in built.enumerated() { x.node.zPosition = 8 + CGFloat(i) * 0.3 }
        }
        built[0].carried = built.count > 1
        dragBall = built[0]
        activeBall = nil
        dragOffset = offset
        dragTarget = m
        dragVel = vel
        updateMouseCapture()
    }
    /// Same for a whole snowman (its face and outfit)
    var onThrowSnowman: ((SnowmanInfo) -> Bool)?

    /// The thrown ball whooshes away into the distance
    func throwAway(_ b: Snowball) {
        if let i = balls.firstIndex(where: { $0 === b }) { balls.remove(at: i) }
        if activeBall === b { activeBall = nil }
        let v = dragVel
        b.node.zPosition = 9
        b.node.run(.sequence([
            .group([.move(by: CGVector(dx: v.dx * 0.18, dy: v.dy * 0.18 + 40), duration: 0.4),
                    .scale(to: 0.12, duration: 0.4),
                    .fadeOut(withDuration: 0.4)]),
            .removeFromParent(),
        ]))
        if let snd = NSSound(named: "Blow")?.copy() as? NSSound { snd.volume = 0.5; snd.play() }
    }

    /// A little "from …" tag that fades away
    func showTag(_ text: String, at p: CGPoint) {
        let tag = SKLabelNode(text: text)
        tag.fontName = NSFont.boldSystemFont(ofSize: 13).fontName
        tag.fontSize = 13
        tag.fontColor = .white
        tag.verticalAlignmentMode = .center
        let bg = SKShapeNode(rectOf: CGSize(width: tag.frame.width + 18, height: 22), cornerRadius: 11)
        bg.fillColor = NSColor(calibratedWhite: 0, alpha: 0.45)
        bg.strokeColor = .clear
        bg.addChild(tag)
        bg.position = CGPoint(x: min(max(p.x, 80), size.width - 80), y: min(p.y, size.height - 30))
        bg.zPosition = 53
        addChild(bg)
        bg.run(.sequence([.wait(forDuration: 2.5), .fadeOut(withDuration: 0.6), .removeFromParent()]))
    }

    /// How many times its own size a snowball of radius r splats: bigger balls splat disproportionately bigger
    func splatScale(_ r: CGFloat) -> CGFloat {
        let t = max(0, min(1, (r - 8) / max(1, Cfg.ballMaxRadius - 8)))
        let big = size.height * Cfg.splatMaxHeight / 3.4 / min(r, Cfg.ballMaxRadius)   // the splat's body is ~3.4× its core radius tall
        return Cfg.splatScaleSmall + max(0, big - Cfg.splatScaleSmall) * t * t
    }

    /// A friend's snowball flies at the screen and splats on the glass
    func catchSnowball(r: CGFloat, from: String) {
        guard let bt = ballTex else { return }
        var p = CGPoint(x: rnd(size.width * 0.15, size.width * 0.85), y: rnd(size.height * 0.45, size.height * 0.85))
        let edge = r * splatScale(r) * 1.7                     // keep a huge splat on the screen
        p.x = edge * 2 > size.width ? size.width / 2 : min(max(p.x, edge), size.width - edge)
        p.y = edge * 2 > size.height ? size.height / 2 : min(max(p.y, edge), size.height - edge)
        let incoming = SKSpriteNode(texture: bt)
        incoming.size = CGSize(width: r * 2, height: r * 2)
        incoming.position = p
        incoming.zPosition = 49
        incoming.setScale(0.1)
        addChild(incoming)
        incoming.run(.sequence([.scale(to: splatScale(r) * 0.75, duration: 0.28), .removeFromParent()])) { [weak self] in
            self?.splatOnGlass(at: p, r: r, from: from)
        }
    }

    var splatTextures: [SKTexture] = []

    func splatOnGlass(at p: CGPoint, r: CGFloat, from: String) {
        let k = splatScale(r)
        if let snd = NSSound(named: "Pop")?.copy() as? NSSound { snd.volume = Float(min(1, 0.45 + k * 0.18)); snd.play() }
        let R = r * k
        if splatTextures.count < 4 { splatTextures.append(makeSplatTexture(160)) }
        let blob = SKSpriteNode(texture: splatTextures.randomElement())
        blob.size = CGSize(width: R * 4.8, height: R * 4.8)
        blob.zRotation = rnd(-0.3, 0.3)
        blob.position = p
        blob.zPosition = 49
        blob.setScale(0.6)
        addChild(blob)
        blob.run(.scale(to: 1, duration: 0.08))
        showTag("❄︎ from \(from)", at: CGPoint(x: p.x, y: p.y + R * 1.6 + 24))

        // After a moment it slides down the glass and drops onto the snow, ready to be thrown back
        let groundY = (ground?.topY ?? 0) + r
        let startY = p.y, dist = max(0, p.y - groundY)
        let dur = max(0.6, Double(dist / 140))
        blob.run(.sequence([
            .wait(forDuration: 1.4),
            .customAction(withDuration: dur) { [weak self] n, el in
                let t = el / CGFloat(dur)
                n.position.y = startY - dist * t * t
                n.setScale(1 - 0.35 * t)                       // it loses snow as it slides
                if Int.random(in: 0..<3) == 0 {                // and clumps break off the bottom
                    self?.spawnClump(at: CGPoint(x: n.position.x + R * rnd(-0.8, 0.8), y: n.position.y - R * rnd(0.5, 0.9) * n.xScale),
                                     vel: CGVector(dx: rnd(-50, 50), dy: rnd(-80, 30)), sourceID: -3)
                }
            },
            .removeFromParent(),
        ])) { [weak self] in self?.landCaughtBall(x: p.x, r: r) }
    }

    func landCaughtBall(x: CGFloat, r: CGFloat) {
        guard let g = ground, let bt = ballTex, let st = speckTex else { return }
        let b = Snowball(body: bt, specks: st)
        b.r = r
        b.x = min(max(x, r), size.width - r)
        b.pile = g
        b.y = g.topY + r - 1.5
        b.layout()
        world.addChild(b.node)
        balls.append(b)
        trimBalls()
        for _ in 0..<8 {
            spawnClump(at: CGPoint(x: b.x + rnd(-r, r), y: b.y), vel: CGVector(dx: rnd(-80, 80), dy: rnd(40, 140)), sourceID: -3)
        }
    }

    /// A friend's snowman drops in from above the screen in one piece and lands on its feet
    func catchSnowman(face: Int, outfit: Int, radii: [CGFloat], from: String) {
        guard let bt = ballTex, let st = speckTex else { return }
        let x = visibleLandingX(margin: radii.max() ?? 30)
        var built: [Snowball] = []
        for (i, rr) in radii.enumerated() {
            let b = Snowball(body: bt, specks: st)
            b.r = rr
            b.x = x
            if let below = built.last {
                b.below = below
                b.y = below.y + below.r + rr * 0.82
            } else {
                b.y = size.height + rr + 20            // starts just above the top of the screen
            }
            b.node.zPosition = 8 + CGFloat(i) * 0.3
            b.layout()
            world.addChild(b.node)
            balls.append(b)
            built.append(b)
        }
        makeSnowman(built, lookFace: face, lookOutfit: outfit)
        built[0].carried = true                        // falls as one piece (see stepBalls)
        built[0].drop(vel: CGVector(dx: rnd(-40, 40), dy: -120))
        if let snd = NSSound(named: "Pop")?.copy() as? NSSound { snd.play() }
        showTag("⛄ from \(from)", at: CGPoint(x: x, y: size.height - 60))
    }

    /// A spot where something dropped from the top lands in sight: a visible window top, the Dock, the igloo
    /// or ground that no window covers
    func visibleLandingX(margin m: CGFloat) -> CGFloat {
        let hi = max(m + 1, size.width - m)
        for _ in 0..<60 {
            let x = rnd(m, hi)
            guard let p = landingSurface(x: x, from: size.height + 2000, to: -2000) else { continue }
            if p === ground, let c = p.col(at: x), p.occ[c] { continue }   // that ground is behind a window
            return x
        }
        return rnd(m, hi)
    }

    /// Face, outfit and ball sizes (bottom to top) of the snowman this head belongs to
    func snowmanInfo(head: Snowball) -> SnowmanInfo? {
        guard let look = head.look else { return nil }
        return SnowmanInfo(face: look.face, outfit: look.outfit, radii: stack(from: base(of: head)).map { $0.r })
    }

    /// Your newest snowman floats away (to be sent to a friend); returns its look, or nil if there is none
    func sendAwaySnowman() -> SnowmanInfo? {
        guard let head = balls.last(where: { $0.look != nil && $0.decor != nil && !$0.falling && !$0.dragging && $0.below != nil })
        else { return nil }
        return floatAway(head: head)
    }

    /// The whole snowman flies off (in the throw direction) and disappears
    @discardableResult
    func floatAway(head: Snowball, toward v: CGVector = CGVector(dx: 0, dy: 900)) -> SnowmanInfo? {
        guard let info = snowmanInfo(head: head) else { return nil }
        for b in stack(from: base(of: head)) {
            if let i = balls.firstIndex(where: { $0 === b }) { balls.remove(at: i) }
            b.node.run(.sequence([
                .group([.move(by: CGVector(dx: v.dx * 0.18, dy: v.dy * 0.18), duration: 0.6),
                        .scale(to: 0.2, duration: 0.6), .fadeOut(withDuration: 0.6)]),
                .removeFromParent(),
            ]))
        }
        if let snd = NSSound(named: "Blow")?.copy() as? NSSound { snd.volume = 0.5; snd.play() }
        return info
    }

    // MARK: Hammer

    var hammerOn = false
    let hammer: SKNode = {
        // Held at the end of the handle; at full swing the head's face lands right on the cursor
        let n = SKNode()
        n.zPosition = 60
        let handle = SKShapeNode(rect: CGRect(x: -2.5, y: 0, width: 5, height: 34), cornerRadius: 2)
        handle.fillColor = NSColor(calibratedRed: 0.55, green: 0.36, blue: 0.20, alpha: 1)
        handle.strokeColor = NSColor(calibratedRed: 0.35, green: 0.22, blue: 0.12, alpha: 1)
        n.addChild(handle)
        let head = SKShapeNode(rect: CGRect(x: -12, y: 31, width: 24, height: 11), cornerRadius: 2.5)
        head.fillColor = NSColor(calibratedRed: 0.55, green: 0.58, blue: 0.63, alpha: 1)
        head.strokeColor = NSColor(calibratedRed: 0.25, green: 0.27, blue: 0.30, alpha: 1)
        n.addChild(head)
        let shine = SKShapeNode(rect: CGRect(x: -10, y: 38, width: 20, height: 2), cornerRadius: 1)
        shine.fillColor = NSColor(calibratedWhite: 1, alpha: 0.45)
        shine.strokeColor = .clear
        n.addChild(shine)
        n.zRotation = 0.6
        n.isHidden = true
        return n
    }()

    func setHammer(_ on: Bool) {
        hammerOn = on
        if hammer.parent == nil { addChild(hammer) }
        hammer.isHidden = !on
        if on, dragBall != nil { releaseDrag() }
    }

    /// Every frame: the hammer follows the mouse
    func stepHammer() {
        guard hammerOn else { return }
        let m = mouse()
        hammer.position = CGPoint(x: m.x + 37, y: m.y + 12)
        hammer.isHidden = !CGRect(origin: .zero, size: size).contains(m)
    }

    /// Swing the hammer at m: smashes a gun, a snowman or snowball, all the frost on this screen, or bonks the elf
    func hammerHit(at m: CGPoint) {
        hammer.removeAction(forKey: "swing")
        hammer.zRotation = 0.6
        hammer.run(.sequence([.rotate(toAngle: .pi / 2, duration: 0.06), .rotate(toAngle: 0.6, duration: 0.16)]), withKey: "swing")
        func thud() { if let s = gunshotSounds.randomElement()?.copy() as? NSSound { s.volume = 0.8; s.play() } }
        if let b = ballAt(m) {
            thud()
            let base = base(of: b)
            // A whole snowman bursts; any other snowball (ammo too) bursts on its own and what's above it falls
            let hit = isSnowman(base) ? stack(from: base) : [b]
            for x in hit {
                poof(x)
                x.node.removeFromParent()
                if activeBall === x { activeBall = nil }
            }
            balls.removeAll { x in hit.contains { $0 === x } }
        } else if let g = gunAt(m) {
            thud()
            smashGun(g)
        } else if let e = elfAt(m) {
            thud()
            pokeElf(e, at: m)
            if e.isBuried { popOut(e) } else {
                e.knocked = 6
                say(e, ["OWWW!", "My head!", "Seeing stars…", "Why?!", "I'm telling Santa!"].randomElement()!)
            }
        } else if frostAt(m) != nil {
            for s in 0..<8 { shatter(s, from: m, sound: false) }       // the whole frozen screen goes at once
            if let snd = shatterSounds.randomElement()?.copy() as? NSSound { snd.play() }
        }
    }

    // MARK: Snow guns

    var guns: [Gun] = []
    var gunAcc: CGFloat = 0

    /// Snowballs set down by hand in a cannon shape get carved into a snow cannon:
    /// two side by side with a third stacked on top of one of them (the barrel)
    func detectGuns() {
        let free = balls.filter { $0.placed && $0.pile != nil && $0.below == nil && !$0.falling && !$0.dragging
                                  && !$0.node.isHidden && $0.r >= Cfg.gunMinRadius }
            .sorted { $0.x < $1.x }
        guard free.count >= 2 else { return }
        var used = Set<ObjectIdentifier>()
        for a in free where !used.contains(ObjectIdentifier(a)) {
            guard let b = free.first(where: { $0.x > a.x && !used.contains(ObjectIdentifier($0)) && a.pile === $0.pile
                                              && abs(abs($0.x - a.x) - a.r - $0.r) < 6 }) else { continue }
            let ta = above(a), tb = above(b)
            guard (ta == nil) != (tb == nil), let top = ta ?? tb, above(top) == nil, top.r >= 6, !top.dragging else { continue }
            for x in [a, b] { used.insert(ObjectIdentifier(x)) }
            let wheel = ta != nil ? a : b, back = ta != nil ? b : a
            makeGun(.cannon, from: [back, wheel, top], dir: wheel.x > back.x ? 1 : -1)   // fires away from the ball without the barrel
        }
    }

    /// A snowball let go right beside another one is set down next to it on purpose. Beside a ball on the snow
    /// it's placed touching it; beside the top ball of a two-ball stack it makes a machine gun pointing that way.
    func placeBeside(_ b: Snowball) -> Bool {
        guard magazineTarget(for: b) == nil else { return false }     // over a gun: it drops into the magazine
        var best: Snowball?
        var bestD = CGFloat.greatestFiniteMagnitude
        for c in balls where c !== b && !c.falling && !c.dragging && !c.carried && !c.node.isHidden && (c.below != nil || c.pile != nil) {
            let dx = abs(b.x - c.x)
            guard dx > c.r * 0.5, dx < c.r + b.r + 30, abs(b.y - c.y) < max(b.r, c.r) + 10, dx < bestD else { continue }
            best = c
            bestD = dx
        }
        guard let c = best else { return false }
        let side: CGFloat = b.x >= c.x ? 1 : -1
        if let under = c.below {
            guard under.below == nil, under.pile != nil, above(c) == nil, under.gun == nil,
                  [under, c, b].allSatisfy({ $0.r >= Cfg.gunMinRadius }) else { return false }
            makeGun(.machineGun, from: [under, c, b], dir: side)
            return true
        }
        guard let p = c.pile else { return false }
        let x = c.x + side * (c.r + b.r)
        guard x - b.r >= p.minX, x + b.r <= p.minX + p.width else { return false }
        b.x = x
        b.pile = p
        b.y = p.topY + b.r - 1.5
        b.vel = .zero
        b.falling = false
        b.placed = true
        c.placed = true
        b.layout()
        return true
    }

    func makeGun(_ kind: Gun.Kind, from parts: [Snowball], dir: CGFloat) {
        guard let bt = ballTex, let st = speckTex, let pile = parts[0].pile else { return }
        let lo = parts.map { $0.x - $0.r }.min()!, hi = parts.map { $0.x + $0.r }.max()!
        let avg = parts.map { $0.r }.reduce(0, +) / CGFloat(parts.count)
        let width = max(kind == .machineGun ? 190 : 210, (hi - lo) * 1.4) * min(1.3, max(0.9, avg / 20))
        let g = Gun(kind: kind, x: (lo + hi) / 2, width: width, dir: dir, pile: pile, mag: Snowball(body: bt, specks: st))
        g.mag.gun = g
        // The snowballs turn into the snow gun with a burst of powder
        for p in parts {
            for _ in 0..<6 { spawnClump(at: CGPoint(x: p.x + rnd(-p.r, p.r), y: p.y + rnd(-p.r, p.r)), vel: CGVector(dx: rnd(-80, 80), dy: rnd(40, 160)), sourceID: -3) }
            p.node.removeFromParent()
            if activeBall === p { activeBall = nil }
        }
        balls.removeAll { b in parts.contains { $0 === b } }
        world.addChild(g.node)
        guns.append(g)
        stepGuns()
        g.art.run(.customAction(withDuration: 0.25) { n, e in      // it grows out of the snow
            let k = 0.2 + 0.8 * e / 0.25
            n.xScale = dir * k
            n.yScale = k
        })
        if let snd = shatterSounds.randomElement()?.copy() as? NSSound { snd.volume = 0.35; snd.play() }
        showTag(kind == .machineGun ? "Snow machine gun! Drop snowballs on it, then click it"
                                    : "Snow cannon! Drop snowballs in its crate, then click it",
                at: CGPoint(x: g.x, y: g.node.position.y + g.size.height + 26))
    }

    /// ⌥ Option-click (or the hammer): the snow gun bursts, and its ammo falls off
    func smashGun(_ g: Gun) {
        let st = stack(from: g.mag).dropFirst()
        for b in st { b.drop(vel: CGVector(dx: rnd(-90, 90), dy: rnd(60, 160))) }
        let c = CGPoint(x: g.x, y: g.node.position.y + g.size.height / 2)
        for _ in 0..<40 {
            spawnShard(at: CGPoint(x: g.x + rnd(-0.45, 0.45) * g.size.width, y: g.node.position.y + rnd(0.05, 0.9) * g.size.height),
                       from: c, size: rnd(8, 22))
        }
        if let snd = shatterSounds.randomElement()?.copy() as? NSSound { snd.play() }
        g.node.removeFromParent()
        guns.removeAll { $0 === g }
    }

    /// The snow gun under a point
    func gunAt(_ m: CGPoint) -> Gun? {
        guns.first { g in
            !g.node.isHidden && CGRect(x: g.x - g.size.width / 2, y: g.node.position.y, width: g.size.width, height: g.size.height)
                .insetBy(dx: g.size.width * 0.05, dy: 2).contains(m)
        }
    }

    /// Every frame: guns sit on their snow (dropping to the ground if it goes away), and the ammo sits in the magazine
    func stepGuns() {
        for g in guns {
            if let p = g.pile, let c = p.col(at: g.x) {
                g.node.position = CGPoint(x: g.x, y: p.topY - 1)
                g.node.isHidden = p.occ[c]
            } else {
                g.pile = ground
                g.x = min(max(g.x, g.size.width / 2), size.width - g.size.width / 2)
            }
            let s = g.local(g.info.seat)
            g.mag.x = g.node.position.x + s.x
            g.mag.y = g.node.position.y + s.y
            g.mag.node.isHidden = g.node.isHidden
        }
    }

    /// Click on a gun: the machine gun fires at once, the cannon lights its fuse first
    func fire(_ g: Gun) {
        guard g.kind == .cannon else { shoot(g); return }
        guard !g.lit else { return }
        guard stack(from: g.mag).count > 1 else { shoot(g); return }      // no ammo: just the empty click
        g.lit = true
        (sizzleSound?.copy() as? NSSound)?.play()
        let spark = SKAction.run { [weak g] in
            guard let g = g else { return }
            let s = SKShapeNode(circleOfRadius: rnd(1, 2.2))
            s.fillColor = Bool.random() ? .systemYellow : .systemOrange
            s.strokeColor = .clear
            s.position = g.local(g.info.fuse)
            s.zPosition = 1
            g.node.addChild(s)
            s.run(.sequence([.group([.moveBy(x: rnd(-14, 14), y: rnd(4, 18), duration: 0.3), .fadeOut(withDuration: 0.3)]),
                             .removeFromParent()]))
        }
        g.node.run(.repeat(.sequence([spark, .wait(forDuration: 0.03)]), count: Int(Cfg.fuseTime / 0.03)))
        g.node.run(.wait(forDuration: Cfg.fuseTime)) { [weak self, weak g] in
            guard let self = self, let g = g, self.guns.contains(where: { $0 === g }) else { return }
            g.lit = false
            self.shoot(g)
        }
    }

    /// Fire the top snowball of the magazine at the friend picked in the menu (or across this screen)
    func shoot(_ g: Gun) {
        let st = stack(from: g.mag)
        guard st.count > 1, let a = st.last else {
            if let snd = NSSound(named: "Tink")?.copy() as? NSSound { snd.play() }
            showTag("Out of ammo: drop snowballs on it", at: CGPoint(x: g.x, y: g.node.position.y + g.size.height + 26))
            return
        }
        balls.removeAll { $0 === a }
        a.node.removeFromParent()
        let cannon = g.kind == .cannon
        let r = cannon ? Cfg.cannonBallRadius : a.r          // the cannon always fires a giant ball
        let lm = g.local(g.info.muzzle)
        let m = CGPoint(x: g.node.position.x + lm.x, y: g.node.position.y + lm.y)
        if let s = (cannon ? boomSound : gunshotSounds.randomElement())?.copy() as? NSSound { s.volume = cannon ? 1 : 0.7; s.play() }
        let kick: CGFloat = cannon ? 8 : 3
        g.art.run(.sequence([.moveBy(x: -g.dir * kick, y: 0, duration: 0.04), .moveBy(x: g.dir * kick, y: 0, duration: cannon ? 0.3 : 0.06)]))
        for _ in 0..<(cannon ? 24 : 6) {                     // a puff of snow out of the muzzle
            spawnClump(at: m, vel: CGVector(dx: g.dir * rnd(60, cannon ? 420 : 240), dy: rnd(-40, cannon ? 260 : 120)), sourceID: -3)
        }
        guard let bt = ballTex, let sp = speckTex else { return }
        if onThrow?(r) == true {
            // Off to the friend: it streaks away from the muzzle into the distance
            let s = SKSpriteNode(texture: bt)
            s.size = CGSize(width: r * 2, height: r * 2)
            s.position = m
            s.zPosition = 9
            world.addChild(s)
            let d: TimeInterval = cannon ? 0.5 : 0.25
            s.run(.sequence([.group([.moveBy(x: g.dir * (cannon ? 600 : 900), y: cannon ? 300 : 30, duration: d),
                                     .scale(to: 0.2, duration: d), .fadeOut(withDuration: d)]),
                             .removeFromParent()]))
        } else {
            // Nobody picked to fire at: the shot flies across your own screen
            let b = Snowball(body: bt, specks: sp)
            b.r = r
            b.x = m.x
            b.y = m.y
            b.fired = true
            b.layout()
            world.addChild(b.node)
            balls.append(b)
            b.drop(vel: cannon ? CGVector(dx: g.dir * 1000, dy: 520) : CGVector(dx: g.dir * 1500, dy: 150))
        }
    }

    /// A snowball let go of (or falling) anywhere above a gun lands on top of its magazine's stack
    func magazineTarget(for b: Snowball) -> Snowball? {
        for g in guns where !g.node.isHidden && abs(b.x - g.x) < g.size.width / 2 + 8 && b.y > g.node.position.y {
            return stack(from: g.mag).last
        }
        return nil
    }

    // MARK: Snowballs

    /// Is the mouse inside the snow band of this pile (a bit below the edge up to a bit above the snow)?
    func mouseOver(_ p: Pile, _ m: CGPoint) -> Bool {
        guard let c = p.col(at: m.x), !p.occ[c] else { return false }
        return m.y >= p.topY - 6 && m.y <= p.topY + p.h[c] + 14
    }

    /// Which snow surface is the mouse hovering over? Dock first, then windows front to back, then the ground.
    func surfaceUnderMouse(_ m: CGPoint) -> Pile? {
        // Hovering over a snowball counts as hovering over the snow it sits on. Without this, a big ball
        // stops rolling as soon as the cursor rises above the thin snow band, which makes pushing jerky.
        for b in balls where !b.falling && !b.dragging && !b.node.isHidden && b.below == nil {
            guard let p = b.pile, abs(m.x - b.x) < b.r + 8 else { continue }
            if m.y >= p.topY - 6 && m.y <= p.topY + 2 * b.r + 8 { return p }
        }
        if let d = dockPile, mouseOver(d, m) { return d }
        if let dr = dockRect, dr.contains(m) { return nil }
        for item in order {
            if let p = piles[item.id], mouseOver(p, m) { return p }
            if item.rect.contains(m) { return nil }      // over a window's content
        }
        if let g = ground, !behindDock(m.x), mouseOver(g, m) { return g }   // nothing to roll behind the Dock
        return nil
    }

    func updateRolling() {
        let m = mouse()
        let dx = m.x - lastMouse.x
        lastMouse = m
        guard let p = surfaceUnderMouse(m) else { activeBall = nil; return }
        guard abs(dx) > 0.2 else { return }

        // Keep rolling the current ball, pick up a resting one under the mouse, or start a new one
        if let b = activeBall, b.pile === p, above(b) == nil, abs(b.x - (m.x - dx)) < b.r + 25 {   // ball was at the previous mouse x
            // keep it
        } else if let b = balls.first(where: { !$0.falling && $0.pile === p && abs($0.x - m.x) < $0.r + 10 }) {
            guard above(b) == nil else { activeBall = nil; return }   // don't roll the bottom of a snowman
            activeBall = b
        } else if let c = p.col(at: m.x), p.h[c] > 1.5 {
            let b = Snowball(body: ballTex!, specks: speckTex!)
            b.x = m.x
            b.pile = p
            b.y = p.topY + b.r - 1.5
            b.layout()
            world.addChild(b.node)
            balls.append(b)
            activeBall = b
            trimBalls()
        } else {
            activeBall = nil
            return
        }
        guard let b = activeBall else { return }

        // Move the ball to the mouse, staying on the surface
        var lo = p.minX + b.r, hi = p.minX + p.width - b.r
        if p === ground, let r = dockRect {      // on the ground, a ball stops at the end of the Dock
            if b.x <= r.midX { hi = min(hi, r.minX - 4 - b.r) } else { lo = max(lo, r.maxX + 4 + b.r) }
        }
        let newX = lo < hi ? min(max(m.x, lo), hi) : b.x
        let moved = newX - b.x
        guard abs(moved) > 0.01 else { return }
        let oldX = b.x
        roll(b, on: p, to: newX)
        push(from: b, oldX: oldX, dir: moved > 0 ? 1 : -1, on: p)
    }

    /// Roll a ball to newX: it picks up snow from the columns it passes over and grows
    func roll(_ b: Snowball, on p: Pile, to newX: CGFloat) {
        let moved = newX - b.x
        guard abs(moved) > 0.01 else { return }
        b.placed = false                      // pushed or rolled: no longer where you put it
        if b.r < Cfg.ballMaxRadius {
            var collected: CGFloat = 0
            let from = min(b.x, newX) - b.r * 0.8
            let to = max(b.x, newX) + b.r * 0.8
            let frac = min(0.6, 0.6 * abs(moved) / (1.6 * b.r))
            if let c0 = p.col(at: max(from, p.minX)), let c1 = p.col(at: min(to, p.minX + p.width - 0.1)), c0 <= c1 {
                for c in c0...c1 where !p.occ[c] {
                    let take = p.h[c] * frac
                    p.h[c] -= take
                    collected += take
                }
                p.dirty = true
            }
            // Ball area grows by the snow area it picked up
            let area = CGFloat.pi * b.r * b.r + collected * Cfg.colW * 0.8
            b.r = min(Cfg.ballMaxRadius, (area / .pi).squareRoot())
        }
        b.x = newX
        b.specks.zRotation -= moved / b.r     // roll
    }

    /// The moving ball pushes any ball it touches in front of it; that ball can push the next one, and so on.
    /// A ball pushed past the end of a surface falls off.
    func push(from b: Snowball, oldX: CGFloat, dir: CGFloat, on p: Pile) {
        // Look for balls ahead of where the pusher *was*: after a fast mouse move it may already have
        // jumped past a ball, and that ball must still be pushed instead of being passed through.
        let ahead = balls
            .filter { $0 !== b && !$0.falling && !$0.dragging && $0.pile === p && ($0.x - oldX) * dir > 0 }
            .sorted { abs($0.x - oldX) < abs($1.x - oldX) }
        var pusher = b
        for o in ahead {
            let need = pusher.x + dir * (pusher.r + o.r)     // where o must be to just touch the pusher
            guard (need - o.x) * dir > 0 else { break }       // not touching: the chain stops here
            let lo = p.minX + o.r, hi = p.minX + p.width - o.r
            if need < lo || need > hi {
                o.x = need
                o.drop(vel: CGVector(dx: dir * 140, dy: 40))  // pushed off the edge
            } else {
                roll(o, on: p, to: need)
            }
            pusher = o
        }
    }

    /// Too many loose snowballs: remove the smallest ones first (the tiny ones that start whenever the mouse
    /// brushes over snow), so a big ball you rolled yourself stays. Snowmen (and stacked balls) don't count
    /// towards the limit and are never removed.
    func trimBalls() {
        while true {
            let loose = balls.indices.filter { i in
                let b = balls[i]
                return !b.falling && !b.dragging && b.decor == nil && b !== activeBall && b.below == nil && above(b) == nil
            }
            guard loose.count > Cfg.maxBalls, let i = loose.min(by: { balls[$0].r < balls[$1].r }) else { return }
            balls[i].node.removeFromParent()
            balls.remove(at: i)
        }
    }

    func stepBalls(_ dt: CGFloat) {
        var i = balls.count - 1
        while i >= 0 {
            let b = balls[i]
            var gone = false
            if b.falling {
                // A whole snowman that loses its footing falls in one piece instead of breaking apart
                if !b.carried && isSnowman(b) { b.carried = true }
                if !b.carried {
                    if b.decor != nil { b.decor?.removeFromParent(); b.decor = nil; b.look = nil }
                    b.node.zPosition = 6.5
                }
                let prevBottom = b.y - b.r
                b.vel.dy -= Cfg.gravity * dt
                b.x += b.vel.dx * dt
                b.y += b.vel.dy * dt
                b.specks.zRotation -= b.vel.dx * dt / b.r
                if !b.carried, let e = elf, e.hits(CGPoint(x: b.x, y: b.y), radius: b.r) {
                    snowballHitsElf(e, b)            // splat! right on the elf
                    gone = true
                } else if !b.carried, !b.fired, b.vel.dy < 0, let top = magazineTarget(for: b),
                          b.y - b.r <= top.y + top.r + b.r * 0.82 - b.r + 4 {
                    b.falling = false                // lands on a gun's ammo stack instead of bursting
                    b.vel = .zero
                    b.below = top
                    for (k, x) in stack(from: base(of: b)).enumerated() { x.node.zPosition = 6.5 + CGFloat(k) * 0.3 }
                } else if b.vel.dy < 0, let p = landingSurface(x: b.x, from: prevBottom, to: b.y - b.r) {
                    if b.carried {
                        land(b, on: p)               // a snowman lands on its feet
                        b.carried = false
                        for (k, x) in stack(from: b).enumerated() { x.node.zPosition = 6.5 + CGFloat(k) * 0.3 }
                    } else {
                        splat(b, on: p)              // falling snowballs burst into a heap of snow
                        gone = true
                    }
                } else if !CGRect(origin: .zero, size: size).contains(CGPoint(x: b.x, y: b.y)),
                          let to = otherScene?(CGPoint(x: b.x + origin.x, y: b.y + origin.y)) {
                    // Fell or flew off this screen onto another one: it carries on there
                    print("❄︎ snowball flew over to the other screen")
                    let st = b.carried ? stack(from: b) : [b]
                    to.flyIn(at: CGPoint(x: b.x + origin.x - to.origin.x, y: b.y + origin.y - to.origin.y),
                             vel: b.vel, radii: st.map { $0.r }, look: b.carried ? st.last?.look : nil)
                    for x in st.dropFirst() { x.node.removeFromParent(); balls.removeAll { $0 === x } }
                    gone = true
                } else if b.y < -b.r * 2 || b.x < -100 || b.x > size.width + 100 {
                    gone = true
                }
            } else if b.dragging {
                // position is set by stepDrag
            } else if let under = b.below {
                if (under.falling || under.dragging) && base(of: b).carried {
                    b.x = under.x                    // part of a snowman being carried: come along
                    b.y = under.y + under.r + b.r * 0.82
                    b.node.isHidden = under.node.isHidden
                } else if under.falling || under.dragging {
                    b.drop(vel: CGVector(dx: under.vel.dx + rnd(-40, 40), dy: max(under.vel.dy, 0) + rnd(30, 80)))
                } else {
                    b.x = under.x
                    b.y = under.y + under.r + b.r * 0.82   // sits slightly sunk into the ball below
                    b.node.isHidden = under.node.isHidden
                }
            } else if let p = b.pile, p === ground, isOpenBelow(b.x) {
                b.drop(vel: .zero)                 // no ground here (another screen is below): fall through
            } else if let p = b.pile, p === ground, behindDock(b.x), let d = dockPile {
                land(b, on: d)                     // a ball behind the Dock hops up onto it, where you can reach it
            } else if let p = b.pile {
                if let c = p.col(at: b.x) {
                    b.node.isHidden = p.occ[c]     // hidden behind a window in front
                } else {
                    b.node.isHidden = true
                }
                b.y = p.topY + b.r - 1.5           // sits slightly sunk into the snow
            } else {
                b.drop(vel: .zero)                 // lost its support (e.g. the ball below was removed)
            }
            if gone {
                b.node.removeFromParent()
                if let k = balls.firstIndex(where: { $0 === b }) { balls.remove(at: k) }
            } else {
                b.layout()
            }
            i = min(i, balls.count) - 1
        }
    }

    /// First surface a falling ball hits between two heights: the Dock, then window tops (front to back),
    /// then the bottom of the screen. Returns nil if it hits nothing this frame.
    func landingSurface(x: CGFloat, from top: CGFloat, to bottom: CGFloat) -> Pile? {
        func crosses(_ p: Pile) -> Bool {
            guard let c = p.col(at: x), !p.occ[c] else { return false }
            let s = p.surface(c)
            return top >= s && bottom < s
        }
        if let d = dockPile, crosses(d) { return d }
        for item in order {
            if let p = piles[item.id], crosses(p) { return p }
        }
        // Anything that would land on the ground behind the Dock lands on top of the Dock instead
        if let d = dockPile, behindDock(x), let c = d.col(at: x), bottom < d.surface(c) { return d }
        // The ground catches everything that reaches the bottom, even where a window covers it
        if let g = ground, !isOpenBelow(x), let c = g.col(at: x), bottom < g.surface(c) { return g }
        return nil
    }

    /// A falling ball bursts where it lands: its snow becomes a mound on that surface, plus a puff of powder
    func splat(_ b: Snowball, on p: Pile) {
        if let c0 = p.col(at: b.x) {
            let snow = CGFloat.pi * b.r * b.r * 0.7 / Cfg.colW     // ball area -> total column height
            let half = max(2, Int(b.r * 1.4 / Cfg.colW))
            var sum: CGFloat = 0
            for o in -half...half { sum += 1 - abs(CGFloat(o)) / CGFloat(half + 1) }
            for o in -half...half {
                let i = c0 + o
                guard i >= 0, i < p.count, !p.occ[i] else { continue }
                let w = (1 - abs(CGFloat(o)) / CGFloat(half + 1)) / sum
                p.h[i] = min(p.caps[i], p.h[i] + snow * w)
            }
            p.dirty = true
        }
        for _ in 0..<min(14, Int(b.r * 0.6) + 2) {
            spawnClump(at: CGPoint(x: b.x + rnd(-b.r, b.r), y: b.y - b.r * 0.5 + rnd(0, b.r * 0.5)),
                       vel: CGVector(dx: b.vel.dx * 0.2 + rnd(-90, 90), dy: rnd(60, 180)),
                       sourceID: -3)
        }
    }

    /// A falling ball comes to rest on a surface and can be rolled again from there (used for whole snowmen)
    func land(_ b: Snowball, on p: Pile) {
        b.falling = false
        b.vel = .zero
        b.pile = p
        let lo = p.minX + b.r, hi = p.minX + p.width - b.r
        if lo < hi { b.x = min(max(b.x, lo), hi) }
        b.y = p.topY + b.r - 1.5
    }

    /// A falling snowball bursts into loose snow when it hits the ground
    func poof(_ b: Snowball) {
        let n = min(40, Int(b.r * 1.6))
        for _ in 0..<n {
            spawnClump(at: CGPoint(x: b.x + rnd(-b.r, b.r), y: b.y + rnd(-b.r * 0.5, b.r * 0.5)),
                       vel: CGVector(dx: b.vel.dx * 0.3 + rnd(-90, 90), dy: rnd(40, 170)),
                       sourceID: -3)
        }
    }

    // Read all window frames (macOS origin is top-left, SpriteKit is bottom-left, so flip y)
    func pollWindows(dt: CGFloat) {
        let bounds = CGRect(origin: .zero, size: size)
        var newOrder: [(id: Int, rect: CGRect)] = []
        if let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for w in info {
                guard let layerN = w[kCGWindowLayer as String] as? NSNumber, layerN.intValue == 0,
                      let pidN = w[kCGWindowOwnerPID as String] as? NSNumber, pidN.int32Value != myPID,
                      let numN = w[kCGWindowNumber as String] as? NSNumber,
                      let bd = w[kCGWindowBounds as String] as? NSDictionary,
                      let b = CGRect(dictionaryRepresentation: bd as CFDictionary) else { continue }
                let alpha = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
                if alpha < 0.05 || b.width < 80 || b.height < 40 { continue }
                let lr = CGRect(x: b.minX - origin.x, y: primaryH - b.maxY - origin.y, width: b.width, height: b.height)
                if !lr.intersects(bounds) { continue }   // window is on another screen
                if lr.height < 40 { continue }
                newOrder.append((id: numN.intValue, rect: lr))
            }
        }

        // Closed / minimized windows: their snow just falls
        let alive = Set(newOrder.map { $0.id })
        for (id, pile) in piles where !alive.contains(id) {
            release(pile, vel: .zero, id: id)
            pile.remove()
            piles[id] = nil
            lastRect[id] = nil
        }

        for item in newOrder {
            let id = item.id, r = item.rect
            if let pile = piles[id], let old = lastRect[id] {
                if abs(old.width - r.width) > 0.5 {
                    // Width changed: drop the snow and start a new pile
                    release(pile, vel: .zero, id: id)
                    pile.remove()
                    piles[id] = Pile(minX: r.minX, topY: r.maxY, width: r.width, maxH: Cfg.windowPileMax, parent: world)
                } else if abs(old.minX - r.minX) > 0.3 || abs(old.maxY - r.maxY) > 0.3 {
                    // Window dragged: fling the snow off
                    let v = CGVector(dx: (r.minX - old.minX) / dt, dy: (r.maxY - old.maxY) / dt)
                    pile.minX = r.minX
                    pile.topY = r.maxY
                    release(pile, vel: v, id: id)
                }
            } else {
                piles[id] = Pile(minX: r.minX, topY: r.maxY, width: r.width, maxH: Cfg.windowPileMax, parent: world)
            }
            lastRect[id] = r
        }
        order = newOrder

        // The Dock rarely changes; checking every 0.5 s is enough
        dockAcc += dt
        if dockAcc >= 0.5 {
            dockAcc = 0
            updateDock()
        }

        computeOcclusion()
        clearBehindDock()
        meltAcc += dt
        if meltAcc >= 0.5 {                  // melting is slow, so twice a second is plenty
            meltSnow(meltAcc)
            meltAcc = 0
        }
        updateLights()
        for p in piles.values { p.redraw() }
        dockPile?.redraw()
        ground?.redraw()
    }

    var meltAcc: CGFloat = 0

    /// Snow slowly melts everywhere (a little faster where it's deep), so it never builds up forever.
    /// Snowballs and snowmen don't melt.
    func meltSnow(_ dt: CGFloat) {
        var all = Array(piles.values)
        if let d = dockPile { all.append(d) }
        if let g = ground { all.append(g) }
        for p in all {
            var changed = false
            for c in 0..<p.count where p.h[c] > 0 {
                p.h[c] = max(0, p.h[c] - dt * (Cfg.meltRate + p.h[c] * 0.003))
                changed = true
            }
            if changed { p.dirty = true }
        }
    }

    /// Is this x on the ground hidden behind the Dock?
    func behindDock(_ x: CGFloat) -> Bool {
        guard let r = dockRect else { return false }
        return x > r.minX - 4 && x < r.maxX + 4
    }

    /// No snow on the ground behind the Dock, not even what a snowball splat or a slide spreads there
    func clearBehindDock() {
        guard let g = ground, let r = dockRect, let lo = g.col(at: max(0, r.minX - 4)),
              let hi = g.col(at: min(size.width - 1, r.maxX + 4)), lo <= hi else { return }
        for c in lo...hi where g.h[c] > 0 {
            g.h[c] = 0
            g.dirty = true
        }
    }

    func updateDock() {
        var r: CGRect? = nil
        var status: String
        if let f = dockTracker.frame() {
            var s = CGRect(x: f.minX - Cfg.dockPad - origin.x, y: primaryH - f.maxY - origin.y,
                           width: f.width + 2 * Cfg.dockPad, height: f.height)
            // The AX frame can reach a bit above the visible Dock shelf. When the Dock is always
            // shown, the space macOS reserves for it (bottom of visibleFrame) is a better top edge.
            if let screen = screen {
                let reserved = screen.visibleFrame.minY - screen.frame.minY
                if reserved > 10 && reserved < s.maxY { s.size.height = reserved - s.minY }
            }
            // Only handle a Dock that sits at the bottom of the screen and is currently on screen.
            // With auto-hide, a hidden Dock is reported below the screen edge, so it fails this check.
            if s.width > s.height && s.minY < 40 && s.maxY > 8 {
                r = s
                status = "found at x=\(Int(s.minX)) width=\(Int(s.width)) top=\(Int(s.maxY)) (AX top \(Int(size.height - f.minY)), screen \(Int(size.width))x\(Int(size.height)))"
            } else {
                status = "ignored (not at bottom or hidden), AX frame = \(f)"
            }
        } else {
            status = "not found: \(dockTracker.lastError)"
        }
        // Log only problems, and only when the status changes, so the terminal stays quiet
        let key = status.components(separatedBy: " at ").first ?? status
        if key != lastDockStatus {
            if r == nil { print("❄︎ Dock " + status) }
            lastDockStatus = key
        }
        // Reading the Dock sometimes fails for a moment (it's busy, or the Mac just woke up). Keep its snow,
        // and any snowman standing on it, unless the Dock stays gone for a few seconds.
        if r == nil && dockPile != nil && dockMisses < 6 {
            dockMisses += 1
            return
        }
        dockMisses = 0
        if let old = dockRect, let r = r,
           abs(old.minX - r.minX) < 0.5, abs(old.width - r.width) < 0.5, abs(old.maxY - r.maxY) < 0.5 {
            return
        }
        // Dock resized (new app opened, magnification): drop its snow and start again. Snowballs and
        // snowmen standing on it stay on the resized Dock instead of falling off and bursting.
        var residents: [Snowball] = []
        if let p = dockPile {
            residents = balls.filter { $0.pile === p && !$0.falling && !$0.dragging }
            for b in residents { b.pile = nil }
            release(p, vel: .zero, id: SnowScene.dockID)
            p.remove()
            dockPile = nil
        }
        dockRect = r
        if let r = r {
            // Keep the snow off the Dock's rounded ends, so it never hangs out past the edge
            let inset = min(Cfg.dockSnowInset, r.width / 4)
            dockPile = Pile(minX: r.minX + inset, topY: r.maxY + Cfg.dockTopOffset, width: r.width - 2 * inset,
                            maxH: Cfg.dockPileMax, parent: world)
        }
        for b in residents {
            if let d = dockPile { land(b, on: d) } else { b.drop(vel: .zero) }
        }
    }

    // Parts of a window top hidden behind a front window get no snow and aren't drawn
    func computeOcclusion() {
        for (i, item) in order.enumerated() {
            guard let p = piles[item.id] else { continue }
            for c in 0..<p.count {
                let pt = CGPoint(x: p.colX(c), y: p.topY + 1)
                var o = pt.x < 0 || pt.x > size.width || pt.y > size.height
                if !o {
                    for j in 0..<i where order[j].rect.contains(pt) { o = true; break }
                }
                if o != p.occ[c] {
                    p.occ[c] = o
                    if o { p.h[c] = 0 }
                    p.dirty = true
                }
            }
        }
        if let g = ground {
            for c in 0..<g.count {
                let pt = CGPoint(x: g.colX(c), y: 1)
                var o = isOpenBelow(pt.x)              // another screen below: no ground here
                for item in order where item.rect.contains(pt) { o = true; break }
                if o != g.occ[c] {
                    g.occ[c] = o
                    if o { g.h[c] = 0 }
                    g.dirty = true
                }
            }
        }
    }

    func stepFlakes(_ dt: CGFloat) {
        // A few sines at different frequencies add up to gusty wind
        let wind = 14 * sin(t * 0.11) + 9 * sin(t * 0.37 + 1.3) + 6 * sin(t * 0.9 + 0.4)
        var normal = 0
        var i = flakes.count - 1
        while i >= 0 {
            let f = flakes[i]
            var p = f.node.position
            let prevY = p.y

            if f.isClump {
                f.vel.dy -= Cfg.gravity * dt
                f.vel.dx *= max(0, 1 - 1.2 * dt)
                p.x += f.vel.dx * dt
                p.y += f.vel.dy * dt
            } else {
                let sway = sin(t * f.swayFreq + f.phase) * f.swayAmp
                p.x += (wind * f.windFactor + sway) * dt
                p.y += f.vel.dy * dt
                if p.x < -40 { p.x += size.width + 80 } else if p.x > size.width + 40 { p.x -= size.width + 80 }
            }

            var gone = false
            // Flying clumps of snow (not his own) that hit the elf pile up on him
            if f.isClump && f.ignoreID != SnowScene.elfID, let e = elf, e.hits(p, radius: 2) {
                buryElf(e, 0.035)
                gone = true
            }
            if !gone && p.y < prevY {
                // The Dock is always in front of every window
                if !gone, let d = dockPile, let c = d.col(at: p.x),
                   !(f.isClump && f.ignoreID == SnowScene.dockID && t < f.ignoreUntil) {
                    let s = d.surface(c)
                    if prevY >= s && p.y < s {
                        d.add(at: c, amount: (f.isClump ? 1.6 : f.size * 0.16) * Cfg.dockGain)
                        gone = true
                    }
                }
                // Then check window tops, front to back
                if !gone && !f.inFront { for item in order {
                    guard let pile = piles[item.id] else { continue }
                    if f.isClump && item.id == f.ignoreID && t < f.ignoreUntil { continue }
                    guard let c = pile.col(at: p.x), !pile.occ[c] else { continue }
                    let s = pile.surface(c)
                    if prevY >= s && p.y < s {
                        pile.add(at: c, amount: f.isClump ? 1.6 : f.size * 0.16)
                        gone = true
                        break
                    }
                } }
                // Finally the bottom of the screen
                // (snow that falls behind the Dock just disappears: you can't reach it there)
                if !gone, let g = ground, let c = g.col(at: p.x), p.y < g.surface(c) {
                    if !g.occ[c] && !behindDock(g.colX(c)) { g.add(at: c, amount: f.isClump ? 1.6 : f.size * 0.12) }
                    gone = true
                }
            }
            if !gone {
                // Snow that slips behind the Dock (past its top) is gone
                if let r = dockRect, behindDock(p.x), p.y < r.maxY - 3 { gone = true }
                // Flakes that fall "behind" a window disappear
                if !f.inFront {
                    for item in order where item.rect.contains(p) { gone = true; break }
                }
                if p.y < -20 { gone = true }
                if f.isClump && (p.x < -80 || p.x > size.width + 80) { gone = true }
            }

            if gone {
                recycle(at: i)
            } else {
                f.node.position = p
                if !f.isClump { normal += 1 }
            }
            i -= 1
        }

        // Top up flakes (max 6 per frame so they don't appear in a row)
        let deficit = min(6, Cfg.targetFlakes - normal)
        if deficit > 0 { for _ in 0..<deficit { spawnFlake() } }
    }
}

// MARK: - Transparent full-screen window + menu bar icon

// MARK: - Snowball fights over the local network (Bonjour)

/// What a friend's Mac sent us, already checked
enum Incoming {
    case ball(r: CGFloat, from: String)
    case snowman(face: Int, outfit: Int, radii: [CGFloat], from: String)
}

/// A snowman as it travels between Macs: its look and its three ball sizes, bottom to top
struct SnowmanInfo {
    var face: Int
    var outfit: Int
    var radii: [CGFloat]
    static let defaultRadii: [CGFloat] = [34, 26, 19]
}

/// Finds other Macs running WinterIsComing on the same network and passes snowballs back and forth.
/// Each throw is one small JSON message over its own TCP connection; anything odd that arrives is ignored.
final class SnowNet {
    static let type = "_winterball._tcp"
    static let maxBytes = 4096
    let myID = UUID().uuidString
    var listener: NWListener?
    var browser: NWBrowser?
    private(set) var peers: [String: NWEndpoint] = [:]   // friend's Mac name -> address
    var onReceive: ((Incoming) -> Void)?
    private var recent: [Date] = []

    func start(name: String) {
        guard listener == nil else { return }
        if let l = try? NWListener(using: .tcp) {
            var txt = NWTXTRecord()
            txt["id"] = myID
            l.service = NWListener.Service(name: name, type: Self.type, domain: nil, txtRecord: txt)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { st in if case .failed(let e) = st { print("❄︎ Snowball fights: can't listen (\(e))") } }
            l.start(queue: .main)
            listener = l
        }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.type, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in self?.update(results) }
        b.stateUpdateHandler = { st in if case .failed(let e) = st { print("❄︎ Snowball fights: can't look for friends (\(e))") } }
        b.start(queue: .main)
        browser = b
    }

    func stop() {
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
        peers = [:]
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var p: [String: NWEndpoint] = [:]
        for r in results {
            guard case let .service(name, _, _, _) = r.endpoint else { continue }
            if case let .bonjour(txt) = r.metadata, txt["id"] == myID { continue }   // that's us
            p[name] = r.endpoint
        }
        peers = p
    }

    @discardableResult
    func send(_ msg: [String: Any], to name: String) -> Bool {
        guard let ep = peers[name],
              let data = try? JSONSerialization.data(withJSONObject: msg), data.count <= Self.maxBytes else { return false }
        let c = NWConnection(to: ep, using: .tcp)
        c.stateUpdateHandler = { st in
            switch st {
            case .ready: c.send(content: data, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
            case .failed, .waiting: c.cancel()
            default: break
            }
        }
        c.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { c.cancel() }
        return true
    }

    private func accept(_ c: NWConnection) {
        let now = Date()
        recent = recent.filter { now.timeIntervalSince($0) < 10 }
        guard recent.count < 40 else { c.cancel(); return }      // nobody gets to flood the screen
        recent.append(now)
        c.start(queue: .main)
        read(c, Data())
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { c.cancel() }
    }

    private func read(_ c: NWConnection, _ soFar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: Self.maxBytes) { [weak self] d, _, done, err in
            var buf = soFar
            if let d { buf.append(d) }
            if err != nil || buf.count > Self.maxBytes { c.cancel(); return }
            if done {
                c.cancel()
                if let m = SnowNet.parse(buf) { self?.onReceive?(m) }
            } else {
                self?.read(c, buf)
            }
        }
    }

    /// Only well-formed messages get through; sizes and names are clamped
    static func parse(_ data: Data) -> Incoming? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (o["v"] as? Int) == 1, let kind = o["kind"] as? String else { return nil }
        let scalars = ((o["from"] as? String) ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars.prefix(32))
        var from = String(view).trimmingCharacters(in: .whitespaces)
        if from.isEmpty { from = "a friend" }
        switch kind {
        case "ball":
            guard let r = (o["r"] as? NSNumber)?.doubleValue, r.isFinite else { return nil }
            return .ball(r: min(max(CGFloat(r), 8), Cfg.cannonBallRadius), from: from)
        case "snowman":
            var radii = ((o["radii"] as? [NSNumber]) ?? []).map { $0.doubleValue }.filter { $0.isFinite }
                .map { min(max(CGFloat($0), 8), Cfg.ballMaxRadius) }
            if radii.count != 3 { radii = SnowmanInfo.defaultRadii }
            return .snowman(face: (o["face"] as? Int) ?? -1, outfit: (o["outfit"] as? Int) ?? -1, radii: radii, from: from)
        default:
            return nil
        }
    }
}

/// Lets the very first click reach the scene even though this app is never the active app
/// Invisible strip above the menu bar: a click on a snowball there grabs it instead of opening a menu
final class CatcherView: NSView {
    weak var scene: SnowScene?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard let s = scene else { return }
        s.grab(at: s.mouse(), takeApart: event.modifierFlags.contains(.option))
    }
}

final class OverlaySKView: SKView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class OverlayWindow: NSPanel {
    // Stop macOS from pushing the window below the menu bar
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var windows: [OverlayWindow] = []
    var catchers: [OverlayWindow] = []    // click catchers above the menu bar, one per screen
    var scenes: [SnowScene] = []
    var statusItem: NSStatusItem!
    var pauseItem: NSMenuItem!
    var lightsItem: NSMenuItem!
    var elfItem: NSMenuItem!
    var amountItems: [NSMenuItem] = []
    var userPaused = false          // paused from the menu (SpriteKit's own isPaused also changes on sleep, so we can't rely on it)
    var sessionActive = true        // false while the screen is locked or another user is logged in
    var awaySince: Date?            // set while locked or asleep, so the frost can catch up afterwards
    var frostItem: NSMenuItem!
    var hammerItem: NSMenuItem!
    var frostOn: Bool { UserDefaults.standard.bool(forKey: "frost") }
    let net = SnowNet()
    var throwTarget: String?        // the friend's Mac that hard-flung snowballs go to (nil = keep them here)
    var throwMenu: NSMenu!
    var snowmanMenu: NSMenu!
    var fightsItem: NSMenuItem!
    var fightsOn: Bool { UserDefaults.standard.bool(forKey: "fights") }
    var nameItem: NSMenuItem!
    /// The name friends see (in their menu and on the "from …" tag); set from the ❄︎ menu
    var myName: String {
        let n = (UserDefaults.standard.string(forKey: "fightName") ?? "").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? (NSFullUserName().split(separator: " ").first.map(String.init) ?? "a friend") : String(n.prefix(32))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        print("❄︎ WinterIsComing started (snowmen speak in their role's voice)")
        UserDefaults.standard.register(defaults: ["frost": true, "fights": true])
        buildWindows()

        setupMenu()
        net.onReceive = { [weak self] m in self?.caught(m) }
        if fightsOn { net.start(name: myName) }
        // Show the how-to-play tips once, the very first time the app opens
        if !UserDefaults.standard.bool(forKey: "seenGuide") {
            UserDefaults.standard.set(true, forKey: "seenGuide")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.showGuide() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)

        // Stop rendering while the display sleeps or the screen is locked; otherwise SpriteKit
        // logs "no drawables available" because nothing is being shown.
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            ws.addObserver(self, selector: #selector(suspendRendering), name: name, object: nil)
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            ws.addObserver(self, selector: #selector(wakeUp), name: name, object: nil)
        }
        ws.addObserver(self, selector: #selector(sessionResigned), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        ws.addObserver(self, selector: #selector(sessionBecameActive), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)

        // Safety net: every 2 seconds, if the snow should be falling but rendering is still stopped
        // (a missed wake-up notification, a display that came back differently...), start it again.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.checkRendering()
            self?.frostTick(2)
        }

        // Screen lock / unlock (these don't always come with a session change)
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(self, selector: #selector(screenLocked), name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)
        dnc.addObserver(self, selector: #selector(screenUnlocked), name: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil)
    }

    /// One overlay window + scene per screen (snow state resets when screens change)
    func buildWindows() {
        for w in windows + catchers { w.orderOut(nil) }
        windows.removeAll(); catchers.removeAll(); scenes.removeAll()
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        for screen in NSScreen.screens {
            // A non-activating panel can take a click (to grab a snowball) without stealing focus from your apps
            let window = OverlayWindow(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
            window.hidesOnDeactivate = false
            window.becomesKeyOnlyIfNeeded = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true          // clicks pass straight through
            window.level = .floating                  // above normal windows, below the Dock and menu bar
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

            let view = OverlaySKView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.allowsTransparency = true
            view.preferredFramesPerSecond = 60
            view.ignoresSiblingOrder = true
            let scene = SnowScene(size: screen.frame.size)
            scene.scaleMode = .resizeFill
            scene.origin = screen.frame.origin
            scene.primaryH = primaryH
            scene.screen = screen
            scene.onThrow = { [weak self] r in self?.throwBall(r) ?? false }
            scene.onThrowSnowman = { [weak self] l in self?.throwSnowman(l) ?? false }
            scene.otherScene = { [weak self, weak scene] g in
                self?.scenes.first { $0 !== scene && $0.frameInScreens.contains(g) }
            }
            scene.passDrag = { [weak self, weak scene] g, radii, look, offset, vel in
                guard let self, let to = self.scenes.first(where: { $0 !== scene && $0.frameInScreens.contains(g) })
                else { return false }
                print("❄︎ snowball dragged over to the other screen")
                to.adoptDrag(radii: radii, look: look, offset: offset, vel: vel)
                return true
            }
            scene.isPaused = userPaused
            view.presentScene(scene)
            window.contentView = view
            window.setFrame(screen.frame, display: true)
            if !userPaused { window.orderFrontRegardless() }
            windows.append(window); scenes.append(scene)

            // A see-through strip over the menu bar, above it, to grab snowballs sitting behind the menu bar
            let barH = max(screen.frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness) + 2
            let strip = NSRect(x: screen.frame.minX, y: screen.frame.maxY - barH, width: screen.frame.width, height: barH)
            let catcher = OverlayWindow(contentRect: strip, styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
            catcher.hidesOnDeactivate = false
            catcher.becomesKeyOnlyIfNeeded = true
            catcher.isOpaque = false
            catcher.backgroundColor = .clear
            catcher.hasShadow = false
            catcher.ignoresMouseEvents = true
            catcher.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            catcher.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            let cv = CatcherView(frame: NSRect(origin: .zero, size: strip.size))
            cv.scene = scene
            catcher.contentView = cv
            catcher.setFrame(strip, display: false)
            scene.catcher = catcher
            if !userPaused { catcher.orderFrontRegardless() }
            catchers.append(catcher)
        }
    }

    var skViews: [SKView] { windows.compactMap { $0.contentView as? SKView } }

    @objc func suspendRendering() {
        if awaySince == nil { awaySince = Date() }
        for v in skViews { v.isPaused = true }
    }

    // MARK: Frost

    /// While nobody touches the mouse or keyboard, frost slowly creeps in from the edges; while you use the Mac it melts
    func frostTick(_ dt: Double) {
        guard frostOn, !userPaused, awaySince == nil else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let amount = idle > Cfg.frostIdleDelay ? CGFloat(dt) / Cfg.frostFullTime : -CGFloat(dt) / Cfg.frostMeltTime
        for s in scenes { s.addFrost(amount) }
    }

    /// Back after being locked or asleep: the frost grew the whole time you were gone
    func applyAway() {
        guard let a = awaySince else { return }
        awaySince = nil
        guard frostOn else { return }
        // Like the idle frost: the first couple of minutes away don't count, so a quick display nap adds nothing
        let away = Date().timeIntervalSince(a) - Cfg.frostIdleDelay
        guard away > 0 else { return }
        for s in scenes { s.addFrost(CGFloat(away) / Cfg.frostFullTime) }
    }

    @objc func screenLocked() {
        if awaySince == nil { awaySince = Date() }
    }

    @objc func screenUnlocked() {
        applyAway()
    }

    @objc func toggleFrost() {
        let on = !frostOn
        UserDefaults.standard.set(on, forKey: "frost")
        frostItem.state = on ? .on : .off
        if !on { for s in scenes { s.clearFrost() } }
    }

    @objc func freezeNow() {
        for s in scenes { s.addFrost(1) }
    }

    // MARK: Snowball fights

    func throwBall(_ r: CGFloat) -> Bool {
        guard fightsOn, let t = throwTarget else { return false }
        return net.send(["v": 1, "kind": "ball", "r": Double(r), "from": myName], to: t)
    }

    func throwSnowman(_ s: SnowmanInfo) -> Bool {
        guard fightsOn, let t = throwTarget else { return false }
        return net.send(snowmanMessage(s), to: t)
    }

    func snowmanMessage(_ s: SnowmanInfo) -> [String: Any] {
        ["v": 1, "kind": "snowman", "face": s.face, "outfit": s.outfit, "radii": s.radii.map { Double($0) }, "from": myName]
    }

    /// Something arrived from a friend: show it on the screen you're looking at
    func caught(_ m: Incoming) {
        guard fightsOn, !userPaused else { return }
        guard let sc = scenes.first(where: { CGRect(origin: .zero, size: $0.size).contains($0.mouse()) }) ?? scenes.first else { return }
        switch m {
        case let .ball(r, from):
            sc.catchSnowball(r: r, from: from)
        case let .snowman(face, outfit, radii, from):
            let f = (0..<SnowmanLook.faceCount).contains(face) ? face : Int.random(in: 0..<SnowmanLook.faceCount)
            let o = (0..<SnowmanLook.outfitCount).contains(outfit) ? outfit : Int.random(in: 0..<SnowmanLook.outfitCount)
            sc.catchSnowman(face: f, outfit: o, radii: radii, from: from)
        }
    }

    @objc func toggleFights() {
        let on = !fightsOn
        UserDefaults.standard.set(on, forKey: "fights")
        fightsItem.state = on ? .on : .off
        if on { net.start(name: myName) } else { net.stop(); throwTarget = nil }
    }

    @objc func setName() {
        let alert = NSAlert()
        alert.messageText = "Your name for snowball fights"
        alert.informativeText = "Friends on your network see this in their menu and on the snowballs you throw."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = myName
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        UserDefaults.standard.set(field.stringValue, forKey: "fightName")
        nameItem.title = "Your Name: \(myName)…"
        if fightsOn { net.stop(); net.start(name: myName) }    // show up under the new name
    }

    @objc func pickTarget(_ sender: NSMenuItem) {
        throwTarget = sender.representedObject as? String
    }

    @objc func sendSnowman(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, net.peers[name] != nil else { return }
        var info: SnowmanInfo?
        for s in scenes where info == nil { info = s.sendAwaySnowman() }
        let i = info ?? SnowmanInfo(face: Int.random(in: 0..<SnowmanLook.faceCount),
                                    outfit: Int.random(in: 0..<SnowmanLook.outfitCount), radii: SnowmanInfo.defaultRadii)
        net.send(snowmanMessage(i), to: name)
    }

    @objc func sessionResigned() {
        sessionActive = false
        suspendRendering()
    }

    @objc func sessionBecameActive() {
        sessionActive = true
        wakeUp()
    }

    /// Back from sleep or the lock screen: resume now, and once more a moment later,
    /// because the displays are sometimes still being set up when the first notification arrives
    @objc func wakeUp() {
        resumeRendering()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.resumeRendering() }
    }

    func resumeRendering() {
        // Stay paused if the user paused snow from the menu, or while the screen is locked
        guard !userPaused, sessionActive, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
        screensChanged()                      // the screen may have changed while asleep (e.g. a monitor unplugged)
        applyAway()
        for s in scenes {
            s.lastT = 0                       // don't count the time asleep as one huge frame
            s.isPaused = false                // SpriteKit pauses the scene too when the view is paused
        }
        for v in skViews { v.isPaused = false }
        for w in windows + catchers { w.orderFrontRegardless() }
    }

    func checkRendering() {
        guard skViews.contains(where: { $0.isPaused }) || scenes.contains(where: { $0.isPaused }) else { return }
        resumeRendering()
    }

    func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "❄︎"
        let menu = NSMenu()

        pauseItem = NSMenuItem(title: "Pause Snow", action: #selector(togglePause), keyEquivalent: "p")
        pauseItem.target = self
        menu.addItem(pauseItem)

        let amount = NSMenuItem(title: "Snow Amount", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (title, n) in [("Light", 120), ("Medium", 260), ("Heavy", 500)] {
            let it = NSMenuItem(title: title, action: #selector(setAmount(_:)), keyEquivalent: "")
            it.target = self
            it.tag = n
            it.state = (n == Cfg.targetFlakes) ? .on : .off
            sub.addItem(it)
            amountItems.append(it)
        }
        amount.submenu = sub
        menu.addItem(amount)

        lightsItem = NSMenuItem(title: "Fairy Lights ✨", action: #selector(toggleLights), keyEquivalent: "l")
        lightsItem.target = self
        lightsItem.state = UserDefaults.standard.bool(forKey: "fairyLights") ? .on : .off
        menu.addItem(lightsItem)

        elfItem = NSMenuItem(title: "Snow-Shoveling Elf", action: #selector(toggleElf), keyEquivalent: "e")
        elfItem.target = self
        elfItem.state = ((UserDefaults.standard.object(forKey: "elf") as? Bool) ?? true) ? .on : .off
        menu.addItem(elfItem)

        frostItem = NSMenuItem(title: "Frost When Away 🧊", action: #selector(toggleFrost), keyEquivalent: "")
        frostItem.target = self
        frostItem.state = frostOn ? .on : .off
        menu.addItem(frostItem)

        let freeze = NSMenuItem(title: "Freeze Screen Now", action: #selector(freezeNow), keyEquivalent: "f")
        freeze.target = self
        menu.addItem(freeze)
        hammerItem = NSMenuItem(title: "Hammer 🔨", action: #selector(toggleHammer), keyEquivalent: "h")
        hammerItem.target = self
        menu.addItem(hammerItem)

        menu.addItem(.separator())
        fightsItem = NSMenuItem(title: "Snowball Fights 🎯", action: #selector(toggleFights), keyEquivalent: "")
        fightsItem.target = self
        fightsItem.state = fightsOn ? .on : .off
        menu.addItem(fightsItem)
        let throwItem = NSMenuItem(title: "Throw Snowballs At", action: nil, keyEquivalent: "")
        throwMenu = NSMenu()
        throwMenu.delegate = self
        throwItem.submenu = throwMenu
        menu.addItem(throwItem)
        nameItem = NSMenuItem(title: "Your Name: \(myName)…", action: #selector(setName), keyEquivalent: "")
        nameItem.target = self
        menu.addItem(nameItem)
        let snowItem = NSMenuItem(title: "Send Snowman To", action: nil, keyEquivalent: "")
        snowmanMenu = NSMenu()
        snowmanMenu.delegate = self
        snowItem.submenu = snowmanMenu
        menu.addItem(snowItem)
        menu.addItem(.separator())

        let clear = NSMenuItem(title: "Clear Snow", action: #selector(clearSnow), keyEquivalent: "c")
        clear.target = self
        menu.addItem(clear)

        let guide = NSMenuItem(title: "How to Play ❔", action: #selector(showGuide), keyEquivalent: "")
        guide.target = self
        menu.addItem(guide)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc func togglePause() {
        userPaused.toggle()
        if userPaused {
            for s in scenes { s.isPaused = true }
            for v in skViews { v.isPaused = true }
            for w in windows + catchers { w.orderOut(nil) }
            pauseItem.title = "Resume Snow"
        } else {
            pauseItem.title = "Pause Snow"
            resumeRendering()
        }
    }

    @objc func setAmount(_ sender: NSMenuItem) {
        Cfg.targetFlakes = sender.tag
        for it in amountItems { it.state = (it === sender) ? .on : .off }
    }

    @objc func clearSnow() { for s in scenes { s.clearAll() } }

    /// A small how-to-play note: the app has no window or Dock icon, so this is where people learn the tricks
    @objc func showGuide() {
        let alert = NSAlert()
        alert.messageText = "Welcome to WinterIsComing ❄️"
        alert.informativeText = """
        It's snowing on your desktop! Here's what you can do:

        ⚪  Roll a snowball: slide your mouse sideways over snow
        🎳  Push it: roll one snowball into another
        🖐️  Carry it: hold the left mouse button on a snowball and drag
        ⛄  Build a snowman: stack three snowballs
        🧤  Move a snowman: drag any part of it (hold ⌥ Option to take it apart)
        🧝  Meet the elf: he keeps the snow away from the clock. Poke him, or bury him in snow!
        🪟  Make snow fly: drag a window
        ✨  Hang fairy lights: ❄︎ menu → Fairy Lights
        🧊  Leave your Mac alone and the screen frosts over from the edges. Click the ice to shatter it, or just keep working and it melts
        🎯  Snowball fights: pick a friend on the same network under ❄︎ → Throw Snowballs At, then fling a snowball (or a whole snowman) hard
        🔫  Snow guns: set medium or bigger snowballs down by hand in one of the shapes below (drag one right next to another and let go; pushing them together doesn't count) and they get sculpted into a snow gun. Drop snowballs anywhere on it to load its magazine, as many as you like: they stack up exactly as they are, never become snowmen and don't burst. Click the gun to fire at the friend you picked (nobody picked: it fires across your screen). ⌥ Option-click a gun to smash it
            • Machine gun: 2 stacked + 1 set beside the top one; it points toward that side. Fires the top snowball at its own size, as fast as you can click
            • Cannon: 2 side by side + 1 stacked on top of one. Click to light the fuse; 3 seconds later it fires a giant snowball, 1.5× bigger than you can roll, away from the ball without the barrel
        🔨  Hammer: ❄︎ menu → Hammer. Click to smash snowmen, snowballs and snow guns, shatter all the frost at once, or bonk the elf. Turn it off in the menu to use your apps again

        Find everything under the ❄︎ in your menu bar. To get snow on the Dock too, allow this app in System Settings → Privacy & Security → Accessibility.
        """
        let pic = NSImageView(frame: NSRect(x: 0, y: 0, width: 540, height: 205))
        pic.image = gunPicture()
        alert.accessoryView = pic
        alert.addButton(withTitle: "Let it snow!")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// How to build the two guns, and what they turn into, for the How to Play window
    func gunPicture() -> NSImage {
        let mg = makeSnowGunArt(cannon: false, width: 200), cn = makeSnowGunArt(cannon: true, width: 190)
        return NSImage(size: NSSize(width: 540, height: 340), flipped: false) { _ in
            let line = NSColor.secondaryLabelColor, text = NSColor.labelColor
            func ball(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, ammo: Bool = false) {
                let p = NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                NSColor.white.setFill()
                p.fill()
                line.setStroke()
                p.lineWidth = 1.5
                if ammo { p.setLineDash([4, 3], count: 2, phase: 0) }
                p.stroke()
            }
            func label(_ s: String, _ x: CGFloat, _ y: CGFloat, bold: Bool = false) {
                let a: [NSAttributedString.Key: Any] = [.font: bold ? NSFont.boldSystemFont(ofSize: 13) : NSFont.systemFont(ofSize: 11),
                                                        .foregroundColor: bold ? text : line]
                let w = (s as NSString).size(withAttributes: a).width
                (s as NSString).draw(at: NSPoint(x: x - w / 2, y: y), withAttributes: a)
            }
            func ground(_ x0: CGFloat, _ x1: CGFloat, _ y: CGFloat) {
                let p = NSBezierPath()
                p.move(to: NSPoint(x: x0, y: y)); p.line(to: NSPoint(x: x1, y: y))
                line.setStroke(); p.lineWidth = 1; p.stroke()
            }
            func arrow(_ x: CGFloat) {
                let p = NSBezierPath()
                p.move(to: NSPoint(x: x, y: 92)); p.line(to: NSPoint(x: x, y: 118))
                p.move(to: NSPoint(x: x - 6, y: 111)); p.line(to: NSPoint(x: x, y: 118)); p.line(to: NSPoint(x: x + 6, y: 111))
                line.setStroke(); p.lineWidth = 1.5; p.stroke()
            }
            func gun(_ art: SnowGunArt, _ cx: CGFloat, ammo: Int) {
                let o = NSPoint(x: cx - art.image.size.width / 2, y: 128)
                ground(cx - 120, cx + 120, 128)
                art.image.draw(at: o, from: .zero, operation: .sourceOver, fraction: 1)
                var y = o.y + art.seat.y + 14 * 0.82
                for _ in 0..<ammo { ball(o.x + art.seat.x, y, 14, ammo: true); y += 14 + 14 * 0.82 }
            }
            label("Machine gun", 135, 318, bold: true)
            gun(mg, 135, ammo: 3)
            arrow(135)
            ground(40, 230, 30)
            ball(120, 52, 22); ball(120, 86, 15); ball(150, 86, 15)
            label("2 stacked + 1 set beside the top", 135, 8)
            label("Cannon", 405, 318, bold: true)
            gun(cn, 405, ammo: 2)
            arrow(405)
            ground(310, 500, 30)
            ball(383, 52, 22); ball(427, 52, 22); ball(427, 87, 15)
            label("2 side by side + 1 stacked on top", 405, 8)
            return true
        }
    }

    /// While the hammer is on, clicks smash things instead of reaching your apps (turn it off here again)
    @objc func toggleHammer() {
        let on = hammerItem.state != .on
        hammerItem.state = on ? .on : .off
        for s in scenes { s.setHammer(on) }
    }

    @objc func toggleLights() {
        let on = lightsItem.state != .on
        for s in scenes { s.setLights(on) }
        lightsItem.state = on ? .on : .off
    }

    @objc func toggleElf() {
        let on = elfItem.state != .on
        for s in scenes { s.setElf(on) }
        elfItem.state = on ? .on : .off
    }

    @objc func screensChanged() {
        // Rebuild only if the set of displays really changed (this also runs on every wake-up)
        if windows.map(\.frame) != NSScreen.screens.map(\.frame) { buildWindows() }
    }
}

/// The friend lists are filled in every time a menu opens, from whoever is around right now
extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let names = net.peers.keys.sorted()
        if menu === throwMenu {
            let none = NSMenuItem(title: "Nobody (keep them here)", action: #selector(pickTarget(_:)), keyEquivalent: "")
            none.target = self
            none.state = throwTarget == nil ? .on : .off
            menu.addItem(none)
            if !names.isEmpty { menu.addItem(.separator()) }
        }
        for n in names {
            let it = NSMenuItem(title: n, action: menu === throwMenu ? #selector(pickTarget(_:)) : #selector(sendSnowman(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = n
            if menu === throwMenu { it.state = n == throwTarget ? .on : .off }
            menu.addItem(it)
        }
        if names.isEmpty {
            let it = NSMenuItem(title: fightsOn ? "No one nearby yet" : "Snowball Fights is off", action: nil, keyEquivalent: "")
            it.isEnabled = false
            menu.addItem(it)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // no Dock icon
app.run()
