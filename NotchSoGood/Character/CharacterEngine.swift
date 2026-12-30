import Foundation
import simd

// The character choreography: one shared face system (eyes, gaze, colour) and
// per-character body language for every state. Poses are plain numbers, so any
// state morphs into any other: the old pose and the live new pose are blended
// along a spring curve picked by the motion style. Bubble runs real physics.
//
// Positions are in character units, relative to the notch edge (y up).

// MARK: - Pose

struct CharacterPose {
    var pos = SIMD3<Float>(0, 0, 0)
    var pivotX: Float = 0
    var roll: Float = 0, yaw: Float = 0, pitch: Float = 0
    var squash: Float = 1
    var spin: Float = 0, spinR: Float = 0            // additive, never blended
    var gaze = SIMD2<Float>(0, 0)
    var eye: [Float] = [1, 0, 0, 0, 0]               // pill, happy arc, X, closed dash, dot
    var eyeScale: Float = 1
    var lid = SIMD2<Float>(0, 0)
    var blink: Float = 0
    var think: Float = 0
    var glow: Float = 0.5, rim: Float = 0.3, dark: Float = 0
    var accent = SIMD3<Float>(1, 1, 1)
    var p = [Float](repeating: 0, count: 12)
    var drops: [SIMD4<Float>] = []                   // never blended
    /// Peek's soft body, set by the puppet after everything else and never blended: how far
    /// the belly trails sideways, how much weight has sunk to the bottom, and where a paw
    /// that has let go has swung to.
    var bend: Float = 0, pear: Float = 0
    var dangle = SIMD2<Float>(0, 0)

    static func blend(_ a: CharacterPose, _ b: CharacterPose, _ k: Float) -> CharacterPose {
        func l(_ x: Float, _ y: Float) -> Float { x + (y - x)*k }
        var o = b
        o.pos = a.pos + (b.pos - a.pos)*k
        o.pivotX = l(a.pivotX, b.pivotX); o.roll = l(a.roll, b.roll); o.yaw = l(a.yaw, b.yaw); o.pitch = l(a.pitch, b.pitch)
        o.squash = l(a.squash, b.squash)
        o.gaze = a.gaze + (b.gaze - a.gaze)*k
        o.eye = zip(a.eye, b.eye).map { max(0, l($0, $1)) }
        o.eyeScale = l(a.eyeScale, b.eyeScale)
        o.lid = a.lid + (b.lid - a.lid)*k
        o.blink = l(a.blink, b.blink); o.think = l(a.think, b.think)
        o.glow = max(0, l(a.glow, b.glow)); o.rim = l(a.rim, b.rim); o.dark = l(a.dark, b.dark)
        o.accent = simd_clamp(a.accent + (b.accent - a.accent)*k, SIMD3(repeating: 0), SIMD3(repeating: 1.2))
        o.p = zip(a.p, b.p).map { l($0, $1) }
        return o
    }
}

// MARK: - Helpers

private func clampf(_ x: Float, _ a: Float, _ b: Float) -> Float { min(max(x, a), b) }
private func ease(_ x: Float) -> Float { let v = clampf(x, 0, 1); return 1 - pow(1 - v, 3) }
private func sstep(_ a: Float, _ b: Float, _ x: Float) -> Float { let v = clampf((x - a)/(b - a), 0, 1); return v*v*(3 - 2*v) }
private func pop(_ t: Float, _ f: Float = 10, _ z: Float = 5) -> Float { t < 0 ? 1 : exp(-z*t)*cos(f*t) }
private func hash(_ i: Float) -> Float { let x = sin(Double(i)*127.1 + 311.7)*43758.5453; return Float(x - floor(x)) }
private func fmodPos(_ a: Float, _ b: Float) -> Float { let m = fmod(a, b); return m < 0 ? m + b : m }
/// A blink: the lid drops fast, rests a moment, and opens more slowly.
private func blinkCurve(_ x: Float, _ dur: Float = 0.2) -> Float {
    guard x > 0, x < dur else { return 0 }
    let u = x/dur
    return u < 0.34 ? sstep(0, 0.34, u) : 1 - sstep(0.42, 1, u)
}
private func blinkAt(_ t: Float, _ period: Float = 3.7) -> Float { blinkCurve(fmodPos(t, period)) }
/// A smooth 0→1→0 swell lasting `dur`, with no kink at either end.
private func swell(_ x: Float, _ dur: Float) -> Float {
    guard x > 0, x < dur else { return 0 }
    let s = sin(.pi*x/dur); return s*s
}
/// Breathing: a sine whose depth and pace drift a little, so no two breaths are the same.
private func breath(_ t: Float, _ rate: Float, _ phase: Float = 0) -> Float {
    sin(t*rate + phase + 0.35*sin(t*0.23 + phase))*(1 + 0.22*sin(t*0.37 + 1.3))
}
/// Irregular keystroke-like pulses, 0…1.
private func taps(_ t: Float, _ rate: Float) -> Float {
    let b = t*rate, i = floor(b), f = b - i
    if hash(i) < 0.22 { return 0 }
    return exp(-f*8)*(1 - exp(-f*50))
}
/// Eyes reading lines: sweep right, snap back, next line.
/// Eyes reading lines the way eyes do: a quick jump to each word, a hold on
/// it, then back to the start of the next line. Holding still between jumps
/// also means nothing needs redrawing for most of the time.
private func read(_ t: Float) -> SIMD2<Float> {
    let per: Float = 1.6, i = floor(t/per), c = fmodPos(t, per)
    let stops: [Float] = [-0.11, -0.04, 0.03, 0.10]
    let hold: Float = 0.3, jump: Float = 0.07
    var x = stops[0]
    for k in 1..<stops.count {
        let at = Float(k)*hold
        x += (stops[k] - stops[k - 1])*sstep(at, at + jump, c)
    }
    // Back to the next line's start, a little slower.
    x += (stops[0] - stops[stops.count - 1])*sstep(1.42, 1.56, c)
    let line = Float(Int(i) % 3), next = Float((Int(i) + 1) % 3)
    let y = 0.025 - (line + (next - line)*sstep(1.42, 1.56, c))*0.025
    return [x, y]
}

/// A smooth 0→1→0 bump lasting `dur`.
private func bump(_ x: Float, _ dur: Float) -> Float { (x > 0 && x < dur) ? sin(.pi*x/dur) : 0 }

// MARK: - Ambient life
//
// What keeps a character from looking like a still between events: blinks at
// irregular moments, a glance somewhere every few seconds (often at you), and
// now and then a little swing on its grip. All deterministic in `t`, so any
// state can blend in or out of them.

/// One blink at a random moment in every ~4 s window; sometimes a double.
private func lifeBlink(_ t: Float) -> Float {
    let per: Float = 4.2, i = floor(t/per), c = t - i*per
    let at = 0.5 + hash(i)*2.8
    var b = blinkCurve(c - at)
    if hash(i + 41) > 0.72 { b = max(b, blinkCurve(c - at - 0.3)) }
    return b
}

/// Every ~7 s it stops what it's doing and looks somewhere for about a second
/// and a half: at you (down), or off to one side.
private func glance(_ t: Float) -> (k: Float, dir: SIMD2<Float>) {
    let per: Float = 7.3, i = floor(t/per), c = t - i*per
    let k = sstep(4.5, 4.8, c)*(1 - sstep(6.1, 6.5, c))
    let h = hash(i + 7)
    let dir: SIMD2<Float> = h < 0.45 ? [0, -0.08] : (h < 0.72 ? [-0.13, 0.01] : [0.13, 0.01])
    return (k, dir)
}

/// Every ~11 s a little swing on its grip: a decaying pendulum, -1…1.
private func fidget(_ t: Float) -> Float {
    let per: Float = 11, i = floor(t/per), c = t - i*per - (1.5 + hash(i + 3)*6)
    return c > 0 ? exp(-1.4*c)*sin(c*5.2) : 0
}

// MARK: - Face (shared by every character)

private func face(_ s: CharacterState, _ t: Float, _ A: Float, _ P: inout CharacterPose) {
    P.accent = s.accent
    switch s {
    case .idle:
        P.eye = [0, 0, 0, 1, 0]; P.glow = 0.12; P.rim = 0.08; P.gaze = [0, -0.03]
    case .work:
        let g = glance(t)
        P.gaze = read(t)*(1 - g.k) + g.dir*g.k; P.blink = lifeBlink(t); P.glow = 0.5; P.rim = 0.32
    case .think:
        // glance up, fold the eyes into pulsing dots, break out to glance the other way
        let per: Float = 3.6, c = fmodPos(t, per), side: Float = Int(t/per) % 2 == 1 ? -1 : 1
        P.think = sstep(0.35, 0.7, c)*(1 - sstep(2.75, 3.05, c))
        P.gaze = [0.10*side*(1 - P.think), 0.10 - 0.03*P.think]
        P.blink = lifeBlink(t + 1.3)*(1 - P.think)
        P.eyeScale = 0.92; P.glow = 0.55 + 0.1*sin(t*2.5); P.rim = 0.4
    case .need:
        // eyes wide and on you; the light swells with each knock (see `knock`)
        let k = knock(t)
        P.eyeScale = 1.2 + 0.07*k; P.gaze = [0, -0.05]
        P.glow = 0.8 + 0.2*k; P.rim = 1.0 + 0.4*exp(-3*t) + 0.45*k
        P.blink = t > 2 ? lifeBlink(t + 2.2) : 0
    case .done:
        P.eye = [0, 1, 0, 0, 0]; P.eyeScale = 0.85 + 0.17*swell(t - 0.1, 0.5); P.gaze = [0, 0.02]
        P.glow = 0.6 + 0.6*exp(-1.5*t); P.rim = 0.9
    case .warn:
        // wary: half-lidded eyes that dart from side to side, and a swell of light with each shiver
        P.eyeScale = 0.92; P.lid = [0.32, 0.42]
        let c = fmodPos(t, 2.8), sh = shiver(t)
        P.gaze = [0.07*(2*sstep(0.7, 0.78, c) - 2*sstep(2.1, 2.18, c) - 1), -0.02]; P.blink = blinkAt(t + 0.5, 3.1)
        P.glow = 0.55 + 0.35*sh; P.rim = 0.7 + 0.2*sh
    case .error:
        // a lamp failing: it stutters as it goes out, then holds low and catches now and then
        P.eye = [0, 0, 1, 0, 0]; P.eyeScale = 0.85
        P.glow = t < 0.9 ? (hash(floor(t*11)) > 0.45 ? 1 : 0.3) : 0.7*(1 - 0.5*lively(A)*swell(fmodPos(t, 5.3) - 4.8, 0.3))
        P.rim = 1
    }
}

/// "Needs you" knocks twice every few seconds: 0…1, two swells close together.
private func knock(_ t: Float) -> Float {
    guard t > 1.5 else { return 0 }
    let c = fmodPos(t - 1.5, 2.9)
    return swell(c, 0.3) + 0.75*swell(c - 0.3, 0.3)
}
/// Calm motion (and Reduce Motion, which uses it) comes to a complete rest once a state has
/// arrived: the small ongoing sways of "done" and "error" are for the livelier styles only.
private func lively(_ A: Float) -> Float { sstep(0.55, 0.9, A) }
/// "Heads-up" shivers for a moment every few seconds, 0…1, and holds still in between.
private func shiver(_ t: Float) -> Float { swell(fmodPos(t, 2.8) - 0.12, 0.6) }

// MARK: - Bodies

private func body(_ kind: CharacterKind, _ s: CharacterState, _ t: Float, _ A: Float, _ P: inout CharacterPose) {
    switch kind {
    case .peek:
        // p: lift left paw, lift right paw, left paw dx, right paw dx
        switch s {
        case .idle:
            // Dozing just under the notch, breathing. Every so often it slips out, looks one way
            // and the other, and tucks back in. The longer nothing happens the sleepier it gets:
            // slower breaths, a shorter look with heavy lids.
            let sl = sstep(40, 110, t), rate = 1.3 - 0.35*sl
            let per = 9 + 3*sl, i = floor(t/per), c = t - i*per - (4.6 + 1.2*hash(i + 11))
            let out = sstep(0, 0.45, c)*(1 - sstep(2.0, 2.7, c))
            P.pos.y = -0.38 + (0.03 + 0.012*sl)*breath(t, rate) - (0.42 - 0.16*sl)*out
            P.squash = 1 + (0.025 + 0.012*sl)*breath(t, rate, 0.8)
            P.roll = 0.04*sin(t*0.6)
            if out > 0.02 {
                let o = sstep(0.3, 0.75, out)
                let look = keys(c, [(0.45, 0), (0.55, -1), (1.05, -1), (1.17, 1), (1.7, 1), (1.82, 0)])
                P.eye = [o, 0, 0, 1 - o, 0]; P.gaze = [0.1*look*o*(1 - 0.6*sl), -0.02]
                P.lid = [0.3*sl*o, 0]; P.glow = 0.12 + 0.2*out
            }
        case .work:
            let g = glance(t)
            P.pos.y = -0.9 + 0.025*breath(t, 1.9); P.squash = 1 + 0.02*breath(t, 1.9, 1)
            P.yaw = -P.gaze.x*1.6; P.pitch = 0.12*g.k*(g.dir.y < 0 ? 1 : 0)
            P.roll = 0.14*A*fidget(t)
            P.p[0] = 0.07*taps(t, 3.1)*A; P.p[1] = 0.07*taps(t + 0.17, 3.1)*A
        case .think:
            P.pos.y = -0.86 + 0.02*breath(t, 1.5); P.squash = 1 + 0.02*breath(t, 1.5, 1)
            P.roll = 0.14*A + 0.04*sin(t*0.8) + 0.1*A*fidget(t + 4); P.pitch = -0.1
        case .need:
            // Hangs at arm's length, leaning toward you. It swings in, the swing dies away, and
            // then every few seconds it knocks twice: a small double dip out of the notch.
            let k = knock(t)
            P.pos.y = -1.2 + 0.02*breath(t, 1.7) - 0.085*A*k
            P.squash = 1 + 0.03*A*k
            P.pitch = 0.12 + 0.09*k
            P.roll = 0.17*A*sin(t*4.4)*exp(-1.1*t) + 0.02*sin(t*1.1)
        case .done:
            // A small crouch up, a hop down with a shimmy, then a slow, pleased sway.
            let u = t - 0.1, rest = sstep(1.1, 2.3, t)*lively(A)
            P.pos.y = -0.92 + 0.07*swell(t, 0.22) - (u > 0 ? 0.3*A*exp(-3.4*u)*sin(8.6*u) : 0) + 0.02*breath(t, 1.5)*rest
            P.squash = 1 - 0.06*swell(t, 0.22) + 0.02*breath(t, 1.5, 1)*rest
            P.roll = (u > 0 ? 0.11*A*exp(-2.4*u)*sin(10.5*u) : 0) + 0.035*sin(t*0.9)*rest
        case .warn:
            // Tucked up and peeking out warily. A shiver runs through it every few seconds;
            // in between it holds still.
            let sh = shiver(t)
            P.pos.y = -0.36 + 0.035*sh + 0.012*breath(t, 1.6)
            P.roll = 0.03*A*sin(t*31)*sh; P.p[2] = -0.1; P.p[3] = -0.1
        case .error:
            // Lets go with one paw and swings down on the other like a dead weight. The swing
            // dies away; the paw that still holds slides in so the body stays inside the pill.
            let sw = exp(-1.25*t)*cos(5.0*t)
            P.pos = [-0.1, -1.16, 0]; P.pivotX = 0.3; P.p[3] = -0.26
            P.roll = -0.3*(1 - sw) + 0.018*sin(t*0.8)*sstep(2, 4, t)*lively(A)
            P.p[0] = 1
        }
    case .tail:
        // p: length, base angle, curl, tip curl, wave, wave speed, thickness, fluff
        P.p[6] = 1.35
        switch s {
        case .idle:  P.p[0] = 1.05; P.p[1] = 0.25; P.p[2] = 1.9; P.p[3] = 1.2; P.p[4] = 0.25; P.p[5] = 0.6
        case .work:  P.p[0] = 2.1; P.p[1] = 0.2*A*sin(t*2.2); P.p[3] = 0.6; P.p[4] = 0.55*A; P.p[5] = 2.6
        case .think: P.p[0] = 2.0; P.p[1] = -0.12 + 0.05*sin(t*0.9); P.p[2] = 0.15; P.p[3] = 2.7; P.p[4] = 0.12; P.p[5] = 0.8
        case .need:  P.p[0] = 2.35; P.p[1] = 0.32*A*sin(t*7.5); P.p[3] = 0.5; P.p[4] = 0.45*A; P.p[5] = 6.5
        case .done:  P.p[0] = 2.7; P.p[1] = 0.05; P.p[2] = 0.1; P.p[3] = 4.4*(0.4 + 0.6*ease(t/0.5)); P.p[4] = 0.1; P.p[5] = 1
        case .warn:  P.p[0] = 1.55; P.p[1] = 0.04*A*sin(t*38); P.p[3] = 0.3; P.p[4] = 0.05; P.p[5] = 1; P.p[6] = 2.1; P.p[7] = 1
        case .error: P.p[0] = 2.45; P.p[1] = 0.06*sin(t*1.2); P.p[3] = -0.5; P.p[4] = 0.04; P.p[5] = 0.5; P.p[6] = 1.1; P.dark = 0.25
        }
    case .roost:
        // p: wing spread, wing wrap, flap, ear perk, lift left foot, lift right foot
        P.pos.y = -1.3
        switch s {
        case .idle:  P.p[1] = 1; P.roll = 0.03*sin(t*1.1); P.pos.y = -1.25
        case .work:
            P.p[1] = 0.25; P.p[0] = 0.1; P.p[3] = 0.3 + 0.4*taps(t, 1.3); P.roll = 0.05*sin(t*1.6) + 0.18*A*fidget(t); P.yaw = -P.gaze.x*1.2
            P.p[4] = 0.08*taps(t, 2.2)*A; P.p[5] = 0.08*taps(t + 0.3, 2.2)*A
        case .think: P.p[1] = 0.35; P.p[3] = 0.6; P.roll = 0.16*A + 0.03*sin(t*0.9); P.yaw = 0.28*sin(t*0.7)
        case .need:
            P.p[1] = 0; P.p[0] = 1; P.p[2] = 0.45*A*sin(t*10); P.p[3] = 1
            P.roll = 0.2*A*sin(t*4.2)*(0.6 + 0.4*exp(-t)); P.pos.y = -1.36
        case .done:
            P.p[0] = 0.9; P.p[3] = 1; P.p[2] = 0.35*A*sin(t*11)*exp(-0.8*t)
            P.roll = 0.55*A*sin(t*5.2)*exp(-0.6*t); P.pos.y = -1.3 + 0.06*sin(t*10.4)*exp(-0.6*t)
        case .warn:  P.p[1] = 1; P.p[3] = -0.3; P.roll = 0.025*A*sin(t*30)
        case .error: P.p[4] = 1; P.pivotX = 0.22; P.roll = -0.35 - 0.12*A*pop(t, 6, 1.8); P.p[0] = 0.35; P.p[3] = -0.5; P.pos.y = -1.4
        }
    case .bubble:
        // targets only; the puppet runs the physics. p: radius, neck, turbulence, -, hang factor, thought bubbles, film thinning
        P.p[1] = 1; P.p[2] = 0.25; P.p[4] = 1.04
        switch s {
        case .idle:  P.p[0] = 0.46; P.p[4] = 0.55; P.p[2] = 0.18
        case .work:  P.p[0] = 0.7 + 0.05*sin(t*2.1); P.p[2] = 0.35; P.p[6] = 0.1
        case .think: P.p[0] = 0.66; P.p[2] = 0.2; P.p[5] = 1
        case .need:  let w = ease(t/7); P.p[0] = 0.8 + 0.34*w; P.p[2] = 0.3 + 0.3*w; P.p[6] = 0.15 + 0.85*w
        case .done:  P.p[0] = 0.95; P.p[6] = 0.35
        case .warn:  P.p[0] = 0.8; P.p[2] = 1.4; P.p[6] = 0.55 + 0.35*(sin(t*11) > 0.55 ? 1 : 0)
        case .error: P.p[0] = 0.58
        }
    }
}

private func springCurve(_ t: Float, _ M: CharacterMotion.Params) -> Float {
    let w = M.omega, z = M.zeta
    if t <= 0 { return 0 }
    if z >= 1 { return 1 - exp(-w*t)*(1 + w*t) }
    let wd = w*sqrt(1 - z*z)
    return 1 - exp(-z*w*t)*(cos(wd*t) + (z*w/wd)*sin(wd*t))
}

private func target(_ kind: CharacterKind, _ s: CharacterState, _ t: Float, _ M: CharacterMotion.Params) -> CharacterPose {
    var P = CharacterPose()
    let ts = t*M.speed
    face(s, ts, M.amp, &P)
    body(kind, s, ts, M.amp, &P)
    return P
}

// MARK: - Bubble physics

/// A soap bubble on a wand: radius and centre ride springs (so it sways on its
/// neck), and its shape rings in three vibration modes driven by its own
/// acceleration and inflation. Done: pinch off, float, tear open, spray, regrow.
/// Error: pop at once and leave a soap drop on the notch.
private final class BubbleSim {
    var r: Float = 0.46, vr: Float = 0
    var x: Float = 0, vx: Float = 0, y: Float = -0.2, vy: Float = 0
    var m: [Float] = [0, 0, 0], mv: [Float] = [0, 0, 0]
    var neck: Float = 1, burst: Float = 0, gone = false, dropK: Float = 0
    var seq: Double = -1, popAt: Float = -1, detached = false
    struct Drop { let t0: Double; let p: SIMD3<Float>; let v: SIMD3<Float>; let r: Float }
    var drops: [Drop] = []

    static let tear: SIMD3<Float> = simd_normalize(SIMD3(-0.55, 0.62, 0.56))

    func regrow() {
        gone = false; burst = 0; r = 0.03; vr = 0; x = 0; vx = 0; y = -0.02; vy = 0
        neck = 1; m = [0, 0, 0]; mv = [0.4, 0, 0]; popAt = -1; detached = false
    }

    func spray(now: Double) {
        // droplets leave the rim as it passes: earlier near the tear point, later on the far side
        let u = Self.tear
        let a: SIMD3<Float> = abs(u.y) < 0.9 ? [0, 1, 0] : [1, 0, 0]
        let e1 = simd_normalize(simd_cross(u, a)), e2 = simd_cross(u, e1)
        for i in 0..<22 {
            let fi = Float(i)
            let th = acos(1 - 2*hash(fi*7.3)), ph = hash(fi*3.1 + 1)*6.283
            let ring = e1*cos(ph) + e2*sin(ph)
            let dir = u*cos(th) + ring*sin(th)
            let tang = -u*sin(th) + ring*cos(th)
            let sp = 1.6 + 1.2*hash(fi)
            drops.append(Drop(t0: now + Double(0.14*th/Float.pi), p: SIMD3(x, y, 0) + dir*r, v: tang*sp + dir*0.5, r: 0.016 + 0.018*hash(fi + 5)))
        }
    }

    func step(_ P: inout CharacterPose, now: Double, t: Float, state s: CharacterState, since: Double, motion M: CharacterMotion.Params, dt: Float) {
        let T = P.p
        if seq != since {                                           // entering a state
            seq = since; popAt = -1; detached = false
            if gone && s != .error { regrow() }
            if s == .error && !gone { popAt = 0 }                    // pop straight away
        }
        let rT = T[0], hang = T[4]
        var neckT = T[1]
        if s == .done {
            if t < 0.3 { neckT = 1 - t/0.3 } else {
                neckT = 0
                if !detached { detached = true; mv[0] += 1.6; vy += 0.15 }
            }
            if t >= 1.0 && popAt < 0 && !gone { popAt = t }
            if t >= 1.75 && gone { regrow() }
        }
        if s == .error {
            neckT = 0
            if gone { dropK += (min(1, max(0, (t - 0.3)/0.6)) - dropK)*min(1, dt*8) }
        } else {
            dropK += (0 - dropK)*min(1, dt*8)
        }
        // the tear: the hole opens from one point and sweeps the whole film in ~0.14 s
        if popAt >= 0 && !gone {
            let k = (t - popAt)/0.14
            if burst == 0 { spray(now: now) }
            burst = max(0.0011, .pi*min(1, ease(k)))
            if k >= 1 { gone = true; r = 0.02 }
        }
        let n = 3, h = dt/Float(n)
        for _ in 0..<n where dt > 0 {
            let r0 = r
            if !gone { vr += (-64*(r - rT) - 2*0.75*8*vr)*h; r += vr*h }
            neck += (neckT - neck)*min(1, h*10)
            let ax: Float, ay: Float
            if !detached || s != .done {
                let tx = 0.18*T[2]*(sin(Float(now)*1.3) + 0.6*sin(Float(now)*2.3 + 1)), ty = -r*hang
                ax = -42*(x - tx) - 2*0.22*6.5*vx; ay = -42*(y - ty) - 2*0.22*6.5*vy
            } else {                                                 // floating free: drifts down and away
                ax = -1.4*(x - 0.12*(t - 0.3)) - 1.4*vx; ay = -1.4*(y - (-r*hang - 0.2*(t - 0.3))) - 1.4*vy
            }
            vx += ax*h; vy += ay*h; x += vx*h; y += vy*h
            let dr = (r - r0)/h, w = 11*pow(0.6/max(r, 0.25), 0.75)
            let nf = Float(now)
            let f: [Float] = [-0.012*ay + 0.35*dr + 0.02*T[2]*sin(nf*3.1), 0.012*ax + 0.015*T[2]*sin(nf*2.7 + 2), 0.008*ay + 0.01*T[2]*sin(nf*4.3)]
            for j in 0..<3 {
                let wj = w*[1, 1, 1.6][j]
                mv[j] += (f[j]*wj*wj*0.08 - wj*wj*m[j] - 2*M.filmDamping*wj*mv[j])*h
                m[j] = clampf(m[j] + mv[j]*h, -0.2, 0.2)
            }
        }
        // droplets: flung off the racing rim, then fall
        drops.removeAll { now - $0.t0 > 0.9 }
        var out: [SIMD4<Float>] = []
        for d in drops {
            let a = Float(now - d.t0); if a < 0 { continue }
            let q = d.p + d.v*a - SIMD3(0, 2.4*a*a, 0)
            out.append(SIMD4(q, d.r*max(0, 1 - a/0.85)))
        }
        if T[5] > 0.02 && !gone {                                    // thinking: tiny bubbles drift up off it
            for i in 0..<3 {
                let f = fmodPos(Float(now)*0.3 + Float(i)/3, 1), a = Float(i)*2.1 + Float(now)*0.6
                out.append(SIMD4(x + cos(a)*(r + 0.12 + 0.12*f), y - r*0.1 + f*0.9, sin(a)*0.35, 0.055*sin(.pi*f)))
            }
        }
        if s == .error && dropK > 0.9 {
            let f = fmodPos(Float(now)*0.45, 1)
            if f < 0.7 { out.append(SIMD4(0, -0.62 - f*f*1.6, 0.05, 0.05*(1 - f*0.4))) }
        }
        P.p = [gone ? 0.02 : r, m[0], m[1], m[2], neck, gone ? .pi : burst, T[6], dropK, 0, 0, 0, 0]
        P.pos = SIMD3(x, y, 0)
        P.drops = out
        if gone && s != .error { P.eye = [0, 1, 0, 0, 0] }
    }
}

// MARK: - Transitions
//
// Changing state never cross-fades two poses. The new state's choreography takes over at
// once, and the difference from where the character was (and, for the body, how fast it was
// moving) is carried as an offset that dies away. So any state can follow any other, at any
// moment, without a jump or a stall, and each part settles at its own pace: the eyes and the
// colour first, the body after them on its spring.

private let bodyChannels = 19, faceChannels = 13

private extension CharacterPose {
    /// Everything that carries over a state change, in a fixed order: body, then face, then light.
    var channels: [Float] {
        [pos.x, pos.y, pos.z, roll, pitch, yaw, squash] + p
            + [pivotX, gaze.x, gaze.y, eyeScale, lid.x, lid.y, think, blink] + eye
            + [glow, rim, dark, accent.x, accent.y, accent.z]
    }

    mutating func add(_ o: [Float]) {
        pos += SIMD3(o[0], o[1], o[2]); roll += o[3]; pitch += o[4]; yaw += o[5]; squash += o[6]
        for i in 0..<12 { p[i] += o[7 + i] }
        pivotX += o[19]; gaze += SIMD2(o[20], o[21]); eyeScale = max(0.3, eyeScale + o[22])
        lid += SIMD2(o[23], o[24]); think += o[25]; blink = clampf(blink + o[26], 0, 1)
        for i in 0..<5 { eye[i] = max(0, eye[i] + o[27 + i]) }
        glow = max(0, glow + o[32]); rim += o[33]; dark += o[34]
        accent = simd_clamp(accent + SIMD3(o[35], o[36], o[37]), SIMD3(repeating: 0), SIMD3(repeating: 1.2))
    }
}

/// What is left of the previous pose, `t` seconds after a state change.
private struct Carry {
    let offset: [Float]
    let velocity: [Float]       // body channels only

    func remaining(_ t: Float, _ M: CharacterMotion.Params) -> [Float] {
        var o = offset
        let w = M.omega, z = M.zeta
        if z >= 1 {
            let e = exp(-w*t)
            for i in 0..<bodyChannels { o[i] = (offset[i] + (velocity[i] + w*offset[i])*t)*e }
        } else {
            let wd = w*sqrt(1 - z*z), e = exp(-z*w*t), c = cos(wd*t), sn = sin(wd*t)
            for i in 0..<bodyChannels { o[i] = e*(offset[i]*c + (velocity[i] + z*w*offset[i])/wd*sn) }
        }
        // the face and the light ease over without any bounce
        let f = (1 + 20*t)*exp(-20*t), l = (1 + 16*t)*exp(-16*t)
        for i in bodyChannels..<(bodyChannels + faceChannels) { o[i] *= f }
        for i in (bodyChannels + faceChannels)..<o.count { o[i] *= l }
        return o
    }
}

// MARK: - Soft body (Peek)

/// Peek is a blob, not a box: its weight hangs below its grip on a spring of its own. When the
/// body moves, the belly follows late, overshoots and jiggles to rest. How far it trails is
/// what bends and stretches the shape.
private struct SoftBody {
    var b = SIMD2<Float>(0, 0), v = SIMD2<Float>(0, 0)
    var last: SIMD2<Float>?

    /// Where the belly is relative to where a rigid body would have it.
    mutating func step(anchor a: SIMD2<Float>, dt: Float, omega w: Float, zeta z: Float) -> SIMD2<Float> {
        guard let from = last, dt > 0 else { last = a; b = a; v = .zero; return .zero }
        var va = (a - from)/dt
        let speed = simd_length(va)
        if speed > 14 { va *= 14/speed }
        let n = 4, h = dt/Float(n)
        for i in 1...n {
            let ai = from + (a - from)*(Float(i)/Float(n))
            v += (-w*w*(b - ai) - 2*z*w*(v - va))*h
            b += v*h
        }
        last = a
        var e = b - a
        let m = simd_length(e)
        if m > 0.3 { e *= 0.3/m; b = a + e }
        if m < 3e-4 && simd_length(v - va) < 4e-3 { b = a; v = va; e = .zero }      // at rest: exactly still
        return e
    }

    mutating func reset() { last = nil }
}

// MARK: - Puppet

/// One animated character instance: owns its timeline, carries one state into the next,
/// and runs the physics. Every view gets its own puppet.
final class CharacterPuppet {
    let kind: CharacterKind
    private(set) var state: CharacterState
    private var since: Double
    private var carry: Carry?
    private var carryAt: Double = 0
    private var lastNow: Double?
    private var vy: Float = 0, lastY: Float?
    private(set) var phase: Float = 0
    private let bubble = BubbleSim()
    private var lastPose: CharacterPose?
    /// The pose before the soft body is laid over it, and how fast its body channels are moving.
    private var primary: [Float]?
    private var velocity = [Float](repeating: 0, count: bodyChannels)
    private var soft = SoftBody()
    private var headLag: SIMD2<Float>?
    /// A trick in progress, when it started, and how big it plays (1, or less for Calm).
    var trick: (kind: PeekTrick, start: Double, strength: Float)?
    /// When it nodded off (nil while awake), when it last woke up, and how deep asleep it was.
    private var dozeFrom: Double?
    private var wokeAt: Double?
    private var wokeFrom: Float = 1
    /// When the pointer last came over the pill, for a happy squint.
    private var greetedAt: Double?

    var isDozing: Bool { dozeFrom != nil }
    /// True while something is moving that a resting frame rate would make
    /// choppy: a trick, waking up, a greeting, nodding off, a glance, or the
    /// first moments of a state that arrives with a move of its own.
    func isPerforming(now: Double) -> Bool {
        trick != nil || (wokeAt.map { now - $0 < 1.2 } ?? false) || (greetedAt.map { now - $0 < 0.9 } ?? false)
            || (dozeFrom.map { now - $0 < 1.2 } ?? false) || isGlancing(now: now) || isArriving(now: now)
    }

    /// The quick eye moves of `glance` (see Ambient life): about 0.7 s in every 7.3.
    private func isGlancing(now: Double) -> Bool {
        guard state == .work, dozeFrom == nil else { return false }
        let c = fmodPos(Float(now - since), 7.3)
        return (c > 4.4 && c < 4.9) || (c > 6.0 && c < 6.6)
    }

    /// Done, heads-up and error each arrive with a move (a hop, a flinch, a fall).
    private func isArriving(now: Double) -> Bool {
        carry != nil && now - since < 1.0 && (state == .done || state == .warn || state == .error)
    }

    func setDozing(_ on: Bool, now: Double) {
        if on, dozeFrom == nil { dozeFrom = now; trick = nil }
        if !on, let from = dozeFrom { wokeFrom = sstep(0, 1.1, Float(now - from)); dozeFrom = nil; wokeAt = now }
    }

    func greet(now: Double) { greetedAt = now }

    init(kind: CharacterKind, state: CharacterState, now: Double) {
        self.kind = kind; self.state = state; self.since = now
    }

    func setState(_ s: CharacterState, now: Double, motion: CharacterMotion.Params) {
        guard s != state else { return }
        carryOver(now: now, motion: motion) {
            state = s; since = now
            // an answer to the user plays on over the new state; anything else gives way
            if let playing = trick, !playing.kind.isAcknowledgement { trick = nil }
            if let asleep = dozeFrom { wokeFrom = sstep(0, 1.1, Float(now - asleep)); dozeFrom = nil; wokeAt = now }
        }
    }

    /// Start a trick now. Over nothing it simply fades in; over another trick it takes over
    /// without a jump, the way one state follows another.
    func play(_ kind: PeekTrick, now: Double, strength: Float = 1, motion: CharacterMotion.Params) {
        guard trick != nil else { trick = (kind, now, strength); return }
        carryOver(now: now, motion: motion) { trick = (kind, now, strength) }
    }

    /// Makes `change`, and carries the difference between the pose that was showing and the
    /// one now asked for (and how fast the body was moving) as an offset that dies away.
    private func carryOver(now: Double, motion: CharacterMotion.Params, _ change: () -> Void) {
        if primary == nil { _ = pose(now: now, motion: motion) }
        var from = primary ?? aim(now: now, motion: motion).channels
        // `primary` is the last frame drawn; the body has kept moving since, so it doesn't stall for a frame
        let since = Float(min(0.05, max(0, now - (lastNow ?? now))))
        for i in 0..<bodyChannels { from[i] += velocity[i]*since }
        change()
        // What is wanted right now, and how fast that is moving.
        let to = aim(now: now, motion: motion).channels, next = aim(now: now + 1.0/120, motion: motion).channels
        var offset = [Float](repeating: 0, count: to.count), speed = [Float](repeating: 0, count: bodyChannels)
        for i in to.indices { offset[i] = from[i] - to[i] }
        for i in 0..<bodyChannels { speed[i] = clampf(velocity[i] - (next[i] - to[i])*120, -9, 9) }
        // a paw in mid-air isn't flung on: letting go and catching hold stay quick, not whip-fast
        if kind == .peek { for i in 7...8 { speed[i] = clampf(speed[i], -3, 3) } }
        carry = Carry(offset: offset, velocity: speed); carryAt = now
    }

    /// The pose the current state is asking for: its choreography, with a trick,
    /// a doze or a greeting laid over it.
    private func aim(now: Double, motion M: CharacterMotion.Params) -> CharacterPose {
        let t = Float(now - since)
        var tgt = target(kind, state, t, M)
        if let trick {
            let u = Float(now - trick.start)
            if u >= trick.kind.duration { self.trick = nil } else { tgt = .withTrick(trick.kind, u, base: tgt, strength: trick.strength) }
        }
        if let dozeFrom {
            tgt = dozePose(base: tgt, sleep: sstep(0, 1.1, Float(now - dozeFrom)), t: Float(now), wake: -1)
        } else if let wokeAt, now - wokeAt < 1.2 {
            // the sleep lifts over a quarter of a second, under the jolt
            let w = Float(now - wokeAt)
            tgt = dozePose(base: tgt, sleep: wokeFrom*(1 - sstep(0, 0.28, w)), t: Float(now), wake: w)
        }
        if let greetedAt, now - greetedAt < 0.9 {
            let k = bump(Float(now - greetedAt), 0.9)
            tgt.eye = zip(tgt.eye, [Float(0), 1, 0, 0, 0]).map { $0 + ($1 - $0)*k }
            tgt.glow += 0.35*k; tgt.blink *= 1 - k
        }
        return tgt
    }

    func pose(now: Double, motion M: CharacterMotion.Params) -> CharacterPose {
        let t = Float(now - since)
        var P = aim(now: now, motion: M)
        let wanted = P.p
        if let carry {
            let tc = Float(now - carryAt)
            if tc < 3 { P.add(carry.remaining(tc, M)) } else { self.carry = nil }
            if t < 1.6 && (kind == .tail || kind == .roost) { P.squash *= 1 + M.wobble*exp(-5*t)*sin(17*t) }
        }
        let elapsed = lastNow.map { now - $0 } ?? 0
        let dt = Float(min(0.05, max(0, elapsed)))
        // how fast the body is moving, for the next state change to pick up
        let channels = P.channels
        if dt > 0, let primary {
            for i in 0..<bodyChannels { velocity[i] += ((channels[i] - primary[i])/dt - velocity[i])*0.6 }
        }
        primary = channels

        if kind == .bubble {
            P.p = wanted                                                 // the physics does the morphing, not the carry
            bubble.step(&P, now: now, t: t*M.speed, state: state, since: since, motion: M, dt: dt)
        }
        if kind == .peek {
            soften(&P, dt: dt, fresh: elapsed <= 0 || elapsed > 0.25, motion: M)
        } else if kind == .roost {
            // stretch while dropping, squash on the way up, sag the further it hangs
            if dt > 0, let lastY { vy += ((P.pos.y - lastY)/dt - vy)*0.25 }
            lastY = P.pos.y
            P.squash *= 1 + clampf(-vy*M.goo, -0.12, 0.22) + M.sag*max(0, -P.pos.y - 0.6)*0.05
        }
        if kind == .tail { phase += P.p[5]*dt*2.2 }                 // integrate wave speed so speed changes never jump
        lastNow = now
        lastPose = P
        return P
    }

    /// Peek's secondary motion, laid over the pose: the head turns a beat after the eyes,
    /// and the belly trails the body, which bends it, stretches it and sinks its weight.
    private func soften(_ P: inout CharacterPose, dt: Float, fresh: Bool, motion M: CharacterMotion.Params) {
        let turn = SIMD2(P.yaw, P.pitch)
        let lag = fresh ? turn : (headLag ?? turn) + (turn - (headLag ?? turn))*(1 - exp(-dt*11))
        headLag = lag
        P.yaw = lag.x; P.pitch = lag.y

        var e = SIMD2<Float>(0, 0)
        if M.soft > 0 {
            if fresh { soft.reset() }
            let a = fwd(SIMD3(0, -0.5, 0), P, P.pos, SIMD3(P.pivotX, 0, 0), kind.spec.squashPivotY)
            e = soft.step(anchor: SIMD2(a.x, a.y), dt: dt, omega: M.jiggle, zeta: M.jiggleDamping)*M.soft
        }
        let (lx, ly) = R2(-(P.roll + P.spinR), e.x, e.y)             // into the body's own frame
        let hang = M.sag*max(0, -P.pos.y - 0.6)
        let stretch = clampf(1 - ly/1.3, 0.88, 1.18)
        P.bend = clampf(lx*cos(P.yaw + P.spin), -0.3, 0.3)
        P.squash *= stretch*(1 + hang*0.05)
        P.pear = 0.03 + 0.015*min(hang, 1) + clampf((stretch - 1)*0.5, -0.03, 0.06)
        P.dangle = e*1.5
    }

    /// For the bubble: whether the face currently sits on the soap drop.
    var bubbleGone: Bool { bubble.gone }
}

// MARK: - Uniforms

/// Matches `Uniforms` in the shader: only float4 members, so Swift and Metal agree on layout.
struct CharacterUniforms {
    var resCenter = SIMD4<Float>(), a = SIMD4<Float>(), b = SIMD4<Float>(), c = SIMD4<Float>(), d = SIMD4<Float>()
    var pos = SIMD4<Float>(), pivot = SIMD4<Float>(), rot = SIMD4<Float>()
    var gazeEye = SIMD4<Float>(), lidFace = SIMD4<Float>(), eyeA = SIMD4<Float>()
    var base = SIMD4<Float>(), eyeCol = SIMD4<Float>(), accent = SIMD4<Float>(), bound = SIMD4<Float>()
    var P0 = SIMD4<Float>(), P1 = SIMD4<Float>()
    var V0 = SIMD4<Float>(), V1 = SIMD4<Float>(), V2 = SIMD4<Float>(), V3 = SIMD4<Float>()
}

/// Where the character sits in the drawable: pixels per unit, and the pixel the
/// origin maps to (top-left origin). The notch line is `notchY` pixels below
/// the drawable's top edge (usually the edge itself).
struct CharacterViewport {
    var size: SIMD2<Float>
    var center: SIMD2<Float>
    var scale: Float
    var notchY: Float = 0
    var topY: Float { (center.y - notchY)/scale }
}

private func R2(_ a: Float, _ x: Float, _ y: Float) -> (Float, Float) { let c = cos(a), s = sin(a); return (c*x + s*y, -s*x + c*y) }

/// Object space → world space (the inverse of `toObj` and `peekWarp` in the shader).
private func fwd(_ o: SIMD3<Float>, _ P: CharacterPose, _ pos: SIMD3<Float>, _ pivot: SIMD3<Float>, _ sqY: Float) -> SIMD3<Float> {
    var x = o.x, y = o.y, z = o.z
    // Peek's soft body (see `peekWarp` in the shader): the weight sunk low, the belly trailing
    let wide = 1 + P.pear*(y - 0.3), low = 0.8 - y
    x = x/wide + P.bend*low*low*0.59; z /= wide
    (y, z) = R2(-P.pitch, y, z)
    (x, z) = R2(-(P.yaw + P.spin), x, z)
    let s = P.squash; y = (y - sqY)*s + sqY; x /= sqrt(s); z /= sqrt(s)
    x += pos.x; y += pos.y; z += pos.z
    x -= pivot.x; y -= pivot.y
    (x, y) = R2(P.roll + P.spinR, x, y)
    return SIMD3(x + pivot.x, y + pivot.y, z)
}

extension CharacterPuppet {
    /// Peek's outline in a pose, in character units from the notch edge (y up): the body's
    /// rim and both paws. For checking that a pose stays inside the view that shows it.
    func peekOutline(_ P: CharacterPose) -> [SIMD2<Float>] {
        let K = kind.spec, pos = P.pos, pivot = SIMD3<Float>(P.pivotX, 0, 0)
        var pts: [SIMD2<Float>] = []
        for i in 0..<48 {
            let a = Float(i)/48*2*Float.pi, c = cos(a), s = sin(a)
            let q = fwd(SIMD3((c < 0 ? -0.32 : 0.32) + 0.6*c, (s < 0 ? -0.2 : 0.2) + 0.6*s, 0), P, pos, pivot, K.squashPivotY)
            pts.append(SIMD2(q.x, q.y))
        }
        for (i, sx) in [Float(-1), 1].enumerated() {
            let sh = fwd(SIMD3(sx*0.62, 0.3, 0.2), P, pos, pivot, K.squashPivotY)
            let grip = SIMD3(sx*(0.56 + P.p[2 + i]), -0.03, 0.3)
            let hangPt = SIMD3(sh.x + sx*0.36 + P.dangle.x, sh.y - 0.5 + 0.5*P.dangle.y, sh.z + 0.12)
            let end = grip + (hangPt - grip)*clampf(P.p[i], 0, 1)
            pts.append(SIMD2(end.x + sx*0.2, end.y - 0.13))
        }
        return pts
    }
}

/// A curve hanging from the notch, built from curvature: 16 points with their heading.
private func chain(base: SIMD2<Float>, L: Float, th0: Float, k0: Float, k1: Float, wave: Float, phase: Float, loopZ: Float) -> [(SIMD3<Float>, Float)] {
    let steps = 60, ds = L/Float(steps)
    var pts: [(SIMD3<Float>, Float)] = []
    var x = base.x, y = base.y, z: Float = 0, th = th0
    for i in 0...steps {
        let u = Float(i)/Float(steps)
        if i % 4 == 0 { pts.append((SIMD3(x, y, z), u)) }
        let k = k0 + k1*sstep(0.36, 0.56, u) + wave*sin(u*6.9 - phase)*(0.35 + u)
        th += k*ds; x += sin(th)*ds; y -= cos(th)*ds; z -= loopZ*u*ds
    }
    return pts
}

extension CharacterPuppet {
    func uniforms(_ P: CharacterPose, viewport vp: CharacterViewport, finish: CharacterFinish, tone: CharacterTone? = nil, time: Double, gazeOverride: SIMD2<Float>?) -> (CharacterUniforms, [SIMD4<Float>]) {
        let K = kind.spec
        let topY = vp.topY
        var pos = SIMD3(P.pos.x, P.pos.y + topY, P.pos.z)
        var pivot = SIMD3(P.pivotX, topY, 0)
        var params = Array(P.p.prefix(8))
        var V = [SIMD3<Float>](repeating: .zero, count: 4)
        var T = [SIMD4<Float>](repeating: .zero, count: 32)
        var face = K.face, eyeSize = SIMD2(K.eyeSize.x*min(P.eyeScale, 1.06), K.eyeSize.y*P.eyeScale), sep = K.eyeSeparation
        var eyeCol = tone?.eyeColor ?? finish.eyeColor
        var bc = SIMD3<Float>(0, topY - 1.1, 0), br: Float = 1.9

        switch kind {
        case .peek, .roost:
            let roost = kind == .roost
            var limbs: [(end: SIMD3<Float>, sh: SIMD3<Float>)] = []
            for (i, sx) in [Float(-1), 1].enumerated() {
                let sh = fwd(roost ? SIMD3(sx*0.2, 0.8, 0) : SIMD3(sx*0.62, 0.3, 0.2), P, pos, pivot, K.squashPivotY)
                let grip = roost ? SIMD3(sx*0.22, topY - 0.04, 0.02) : SIMD3(sx*(0.56 + P.p[2 + i]), topY - 0.03, 0.3)
                let lift = roost ? P.p[4 + i] : P.p[i]
                // a paw that has let go hangs from the shoulder, and swings with the belly
                let hangPt = roost ? SIMD3(grip.x + sx*0.45, grip.y - 0.35, 0.15)
                    : SIMD3(sh.x + sx*0.36 + P.dangle.x, sh.y - 0.5 + 0.5*P.dangle.y, sh.z + 0.12)
                limbs.append((grip + (hangPt - grip)*clampf(lift, 0, 1), sh))
            }
            V = [limbs[0].end, limbs[1].end, limbs[0].sh, limbs[1].sh]
            if roost {
                params = [P.p[0], P.p[1], P.p[2], P.p[3], 0, 0, 0, 0]
            } else {
                // Arms are strands of the same goo: thinner the further they stretch (the volume
                // stays), bowing out when they go slack and trailing the body when it swings.
                // Each paw spreads into a pad where it holds the notch, and rounds off when it lets go.
                var arm: [Float] = [], bow: [Float] = [], pad: [Float] = []
                for (i, sx) in [Float(-1), 1].enumerated() {
                    let L = simd_length(limbs[i].end - limbs[i].sh), held = 1 - clampf(P.p[i], 0, 1)
                    arm.append(clampf(0.09*sqrt(0.55/max(L, 0.3)), 0.056, 0.102))
                    bow.append(sx*max(0, 0.45 - L)*0.4*held + 0.6*P.bend)
                    pad.append(held)
                }
                params = [P.bend, P.pear, arm[0], arm[1], bow[0], bow[1], pad[0], pad[1]]
            }
            let bot = pos.y - (roost ? 1.75 : 1.45)
            bc = SIMD3(P.pivotX*0.5, (topY + 0.1 + bot)/2, 0)
            br = max((topY + 0.1 - bot)/2 + 0.35, roost ? 1.95 : 1.5)

        case .tail:
            let p = P.p
            let pts = chain(base: [0.22, topY + 0.3], L: p[0] + 0.3, th0: p[1], k0: p[2], k1: p[3], wave: p[4], phase: phase, loopZ: clampf(p[3]/4.4, 0, 1)*0.35)
            for (i, (q, u)) in pts.prefix(16).enumerated() { T[i] = SIMD4(q, p[6]*(0.21 - 0.05*u)) }
            params = [p[7], 0, 0, 0, 0, 0, 0, 0]
            face = SIMD2(K.face.x, topY + K.face.y)
            eyeCol = [0.98, 0.98, 1]
            var lo = SIMD2<Float>(face.x - 0.55, face.y - 0.3), hi = SIMD2<Float>(face.x + 0.55, topY)
            for (q, _) in pts { lo = simd_min(lo, SIMD2(q.x, q.y)); hi = simd_max(hi, SIMD2(q.x, q.y)) }
            bc = SIMD3((lo + hi)/2, 0); br = simd_length(hi - lo)/2 + 0.45

        case .bubble:
            let r = max(P.p[0], 0.02), dk = P.p[7]
            V[0] = BubbleSim.tear
            eyeCol = [0.98, 0.98, 1]
            var k = max(r, 0.3)/0.7
            if bubbleGone && dk > 0.02 { pos = SIMD3(0, topY - 0.36*dk, 0); k = 0.6*dk }
            pivot = pos
            eyeSize = SIMD2(K.eyeSize.x*k*min(P.eyeScale, 1.06), K.eyeSize.y*k*P.eyeScale); sep = K.eyeSeparation*k; face = SIMD2(0, K.face.y*k)
            for (i, d) in P.drops.prefix(24).enumerated() { T[i] = SIMD4(d.x, d.y + topY, d.z, d.w) }
            bc = SIMD3(pos.x, pos.y, 0)
            br = max(r*1.35 + 0.45, P.drops.isEmpty ? 0 : 2.4, dk > 0.02 ? 1.4 : 0)
        }

        let gaze = gazeOverride ?? P.gaze
        var u = CharacterUniforms()
        u.resCenter = SIMD4(vp.size.x, vp.size.y, vp.center.x, vp.center.y)
        u.a = SIMD4(vp.scale, topY, Float(time.truncatingRemainder(dividingBy: 10_000)), P.squash)
        // Halfway between two eye shapes the eye is shut: every change of expression passes
        // through a blink instead of an in-between shape.
        let weight = P.eye.reduce(0, +), mixed = weight > 1e-4 ? 1 - (P.eye.max() ?? 0)/weight : 0
        u.b = SIMD4(kind == .bubble ? 0 : K.squashPivotY, sep, max(P.blink, sstep(0, 0.42, mixed)), P.think)
        u.c = SIMD4(P.glow, P.rim, P.dark, K.aura)
        u.d = SIMD4(P.eye[4], 0, 0, 0)
        u.pos = SIMD4(pos, 0); u.pivot = SIMD4(pivot, 0)
        u.rot = SIMD4(P.roll + P.spinR, P.yaw + P.spin, P.pitch, 0)
        u.gazeEye = SIMD4(gaze.x, gaze.y, eyeSize.x, eyeSize.y)
        u.lidFace = SIMD4(P.lid.x, P.lid.y, face.x, face.y)
        u.eyeA = SIMD4(P.eye[0], P.eye[1], P.eye[2], P.eye[3])
        u.base = SIMD4(tone?.base ?? finish.base, 0); u.eyeCol = SIMD4(eyeCol, 0); u.accent = SIMD4(P.accent, 0)
        u.bound = SIMD4(bc, br + 0.8)
        u.P0 = SIMD4(params[0], params[1], params[2], params[3]); u.P1 = SIMD4(params[4], params[5], params[6], params[7])
        u.V0 = SIMD4(V[0], 0); u.V1 = SIMD4(V[1], 0); u.V2 = SIMD4(V[2], 0); u.V3 = SIMD4(V[3], 0)
        return (u, T)
    }
}

// MARK: - Tricks (Peek)
//
// Short moves Peek does on its own between events. Each is a pose laid over
// whatever state it's in, faded in and out, so it can start or be cut off at
// any moment and the state underneath carries on.

enum PeekTrick: String, CaseIterable {
    case peekaboo, oneHand, pullUp, monkeyBars, twirl, slip, wave, stretch, doze, watch
    /// Answers to the user: a nod for "yes", a shake of the head for "no".
    case nod, shake

    /// What Peek does on its own between events. The answers are never picked at random.
    static let idlePool: [PeekTrick] = [.peekaboo, .oneHand, .pullUp, .monkeyBars, .twirl, .slip, .wave, .stretch]

    /// A reply to something the user just did: it starts at once, over whatever is playing,
    /// and a state change underneath doesn't cut it short.
    var isAcknowledgement: Bool { self == .nod || self == .shake }

    /// How long it takes to blend in over the pose underneath, and back out at the end.
    var fade: (in: Float, out: Float) { isAcknowledgement ? (0.06, 0.3) : (0.3, 0.4) }

    var duration: Float {
        switch self {
        case .peekaboo: return 3.3
        case .oneHand: return 3.4
        case .pullUp: return 3.0
        case .monkeyBars: return 3.9
        case .twirl: return 3.6
        case .slip: return 2.9
        case .wave: return 3.0
        case .stretch: return 2.6
        case .doze: return 6.2
        case .watch: return 4.4
        case .nod: return 0.9
        case .shake: return 1.0
        }
    }

    var title: String {
        switch self {
        case .peekaboo: return "Peekaboo"
        case .oneHand: return "One-paw hang"
        case .pullUp: return "Pull-up"
        case .monkeyBars: return "Monkey bars"
        case .twirl: return "Loop-de-loop"
        case .slip: return "Slip and catch"
        case .wave: return "Wave"
        case .stretch: return "Stretch"
        case .doze: return "Dozing"
        case .watch: return "Watches your cursor"
        case .nod: return "Nod"
        case .shake: return "Head shake"
        }
    }
}

/// Piecewise ease through (time, value) keys; holds the ends.
private func keys(_ u: Float, _ k: [(Float, Float)]) -> Float {
    guard let first = k.first, let last = k.last else { return 0 }
    if u <= first.0 { return first.1 }
    if u >= last.0 { return last.1 }
    for i in 0..<(k.count - 1) where u < k[i + 1].0 {
        return k[i].1 + (k[i + 1].1 - k[i].1)*sstep(k[i].0, k[i + 1].0, u)
    }
    return last.1
}

/// A pop that only starts at `at`.
private func popAt(_ u: Float, _ at: Float, _ f: Float = 10, _ z: Float = 4) -> Float { u > at ? pop(u - at, f, z) : 0 }

private func eyes(open: Float = 0, happy: Float = 0, x: Float = 0, closed: Float = 0) -> [Float] {
    let rest = max(0, 1 - happy - x - closed)
    return [max(open, rest), happy, x, closed, 0]
}

/// The trick's pose over `base`, `u` seconds in. The caller fades it in and out.
func trickPose(_ trick: PeekTrick, _ u: Float, base: CharacterPose) -> CharacterPose {
    var P = base
    P.blink = 0
    switch trick {
    case .peekaboo:
        // hides in the notch, peeks out to check around, hides again, then pops out
        P.pos.y = keys(u, [(0, base.pos.y), (0.45, 0.05), (0.85, 0.05), (1.1, -0.42), (1.75, -0.42), (1.95, 0.05), (2.2, 0.05), (2.38, -0.98)])
            - 0.14*popAt(u, 2.38, 11, 4)
        P.squash = 1 + 0.12*popAt(u, 2.38, 11, 4)
        P.gaze = [keys(u, [(1.1, -0.13), (1.35, -0.13), (1.5, 0.13), (1.75, 0.13)])*(u < 2.2 ? 1 : 0), u > 2.3 ? -0.08 : 0]
        P.eyeScale = 1 + 0.32*bump(u - 2.38, 0.6)
        P.eye = eyes(happy: keys(u, [(2.75, 0), (2.9, 1)]))
        P.roll = 0
    case .oneHand:
        let w = keys(u, [(0.15, 0), (0.45, 1), (2.75, 1), (3.05, 0)])
        P.p[0] = w; P.pivotX = 0.56*w
        P.roll = w*(-0.24 + 0.16*(u > 0.45 ? sin((u - 0.45)*3.6)*exp(-0.45*(u - 0.45)) : 0))
        P.pos.y = base.pos.y - 0.12*w
        P.eye = eyes(happy: w); P.gaze = [0.04, -0.04]
    case .pullUp:
        let up = keys(u, [(0.2, 0), (0.7, 1), (0.95, 1), (1.3, 0), (1.55, 0), (2.0, 1), (2.2, 1), (2.55, 0)])
        P.pos.y = base.pos.y + 0.5*up - 0.05*popAt(u, 1.3, 12, 5) - 0.05*popAt(u, 2.55, 12, 5)
        P.squash = 1 - 0.07*up
        P.eye = eyes(closed: 0.75*up); P.eyeScale = 1 - 0.1*up
        P.glow = base.glow + 0.25*up; P.gaze = [0, 0.03*up]
        P.roll = 0.03*sin(u*24)*up
    case .monkeyBars:
        // paw over paw along the notch edge, a look around, and back
        let R = keys(u, [(0.2, 0), (0.45, 0.25), (0.8, 0.25), (1.05, 0.5), (2.6, 0.5), (2.85, 0.25), (3.2, 0.25), (3.45, 0)])
        let L = keys(u, [(0.5, 0), (0.75, 0.25), (1.1, 0.25), (1.35, 0.5), (2.3, 0.5), (2.55, 0.25), (2.9, 0.25), (3.15, 0)])
        let liftR = bump(u - 0.2, 0.25) + bump(u - 0.8, 0.25) + bump(u - 2.6, 0.25) + bump(u - 3.2, 0.25)
        let liftL = bump(u - 0.5, 0.25) + bump(u - 1.1, 0.25) + bump(u - 2.3, 0.25) + bump(u - 2.9, 0.25)
        P.p[1] = 0.4*liftR; P.p[0] = 0.4*liftL
        P.p[3] = R; P.p[2] = -L
        P.pos.x = (R + L)/2
        P.roll = -0.14*(liftR - liftL)
        let look = keys(u, [(1.4, 0), (1.55, 1), (1.85, 1), (1.95, -1), (2.15, -1), (2.25, 0)])
        P.gaze = [0.13*look, -0.02]
        P.yaw = -P.gaze.x*1.6
    case .twirl:
        // swings to build speed, spins round its grip, lands
        let amp = keys(u, [(0.1, 0), (1.5, 0.3), (1.75, 0)])
        P.roll = amp*sin((u - 0.1)*2*Float.pi/0.95)
        P.spin = 2*Float.pi*sstep(1.65, 2.45, u)
        P.squash = 1 + 0.11*popAt(u, 2.45, 10, 4)
        P.pos.y = base.pos.y - 0.08*popAt(u, 2.45, 10, 4)
        P.eye = eyes(happy: keys(u, [(2.45, 0), (2.6, 1)])); P.gaze = [0, -0.04]
    case .slip:
        // the paw that still holds slides in as it takes the weight, so the swing stays inside the pill
        let w = keys(u, [(0.35, 0), (0.45, 1), (1.5, 1), (1.8, 0)])
        P.p[0] = w; P.p[3] = -0.24*w; P.pivotX = 0.32*w
        P.roll = -0.28*w - 0.13*popAt(u, 0.45, 8, 3)*(u < 1.8 ? 1 : 0)
        P.pos.x = base.pos.x - 0.16*w; P.pos.y = base.pos.y - 0.16*w
        let x = bump(u - 0.45, 0.35) > 0.25 ? Float(1) : 0
        let relief = keys(u, [(1.9, 0), (2.0, 1), (2.15, 1), (2.3, 0)])
        P.eye = eyes(happy: keys(u, [(2.3, 0), (2.45, 1)]), x: x, closed: relief)
        P.eyeScale = 1 + 0.3*bump(u - 0.8, 0.9)
        P.gaze = [0, u > 0.8 && u < 1.7 ? 0.06 : -0.04]
    case .wave:
        let w = keys(u, [(0.15, 0), (0.45, 1), (2.45, 1), (2.75, 0)])
        P.p[0] = 0.42*w
        P.p[2] = w*0.55*sin(max(0, u - 0.45)*10)
        P.pivotX = 0.56*w; P.roll = -0.1*w
        P.eye = eyes(happy: w); P.gaze = [0.02, -0.09*w]
    case .stretch:
        P.squash = keys(u, [(0.15, 1), (0.85, 1.15), (1.45, 1.15), (1.62, 0.9), (1.85, 1.05), (2.1, 1)])
        P.eye = eyes(closed: keys(u, [(0.3, 0), (0.55, 1), (1.45, 1), (1.6, 0)]))
        P.roll = 0.05*sin(u*5)*keys(u, [(0.6, 0), (0.9, 1), (1.4, 1), (1.5, 0)])
        P.glow = base.glow + 0.2*keys(u, [(0.5, 0), (1, 1), (1.5, 0)])
        P.gaze = [0, 0.04]
    case .doze:
        // nods off, sags, breathes slow; then something happens and it jolts awake
        P = dozePose(base: base, sleep: keys(u, [(0.2, 0), (1.3, 1), (4.1, 1), (4.15, 0)]), t: u, wake: u - 4.15)
    case .watch:
        let c = watchCursor(u)
        P.gaze = [0.14*c.x, -0.05 - 0.04*c.y]
        P.yaw = -P.gaze.x*1.6
        let hover = keys(u, [(2.6, 0), (2.75, 1), (3.4, 1), (3.55, 0)])
        P.eye = eyes(happy: hover); P.glow = base.glow + 0.35*hover
        P.squash = 1 + 0.05*bump(u - 2.6, 0.4)
    case .nod:
        // "Yes": one warm dip, chin toward you, with a happy squint on the way down, and it
        // springs back. Laid over the pose underneath, so whatever the state is doing carries on.
        let d = exp(-4.2*u)*sin(8.2*u)
        let h = keys(u, [(0.03, 0), (0.15, 1), (0.48, 1), (0.64, 0)])
        P.pos.y = base.pos.y - 0.36*d
        P.pitch = base.pitch + 0.62*d
        P.squash = base.squash*(1 + 0.04*d)
        P.eye = zip(base.eye, [Float(0), 1, 0, 0, 0]).map { $0 + ($1 - $0)*h }
        P.think = base.think*(1 - h); P.blink = base.blink*(1 - h)
        P.gaze = base.gaze*(1 - h) + SIMD2(0, -0.03)*h
        P.glow = base.glow + 0.25*h
    case .shake:
        // "No": two quick, small turns of the head, each smaller than the last, the eyes a
        // touch ahead of it, and a blink as it settles. Good-natured, never a refusal.
        let env = sstep(0, 0.06, u)*exp(-1.7*u)*(1 - sstep(0.68, 0.96, u))
        let ph = u*2*Float.pi/0.38, s = sin(ph)*env
        P.yaw = base.yaw + 0.9*s
        P.pos.x = base.pos.x + 0.09*s
        P.roll = base.roll - 0.05*s
        P.gaze = base.gaze + SIMD2(-0.07*sin(ph + 0.7)*env, 0)
        P.blink = max(base.blink*(1 - sstep(0, 0.1, u)*(1 - sstep(0.6, 0.7, u))), blinkCurve(u - 0.76))
    }
    return P
}

/// Dozing: `sleep` 0…1 nods it off (eyes shut, a slow breath, a sag); `wake`
/// is seconds since it woke (negative while asleep or never), for the jolt.
func dozePose(base: CharacterPose, sleep: Float, t: Float, wake: Float) -> CharacterPose {
    var P = base
    let jolt = wake >= 0 ? bump(wake, 0.45) : 0, wide = wake >= 0 ? bump(wake, 0.9) : 0
    P.pos.y = base.pos.y - 0.12*sleep + 0.035*sin(t*1.7)*sleep + 0.2*jolt
    P.squash = base.squash*(1 + 0.03*sin(t*1.7 + 0.8)*sleep + (wake >= 0 ? 0.12*exp(-4*wake)*sin(12*wake) : 0))
    P.roll = base.roll*(1 - sleep) + 0.07*sin(t*0.75)*sleep
    P.eye = zip(base.eye, [Float(0), 0, 0, 1, 0]).map { $0 + ($1 - $0)*sleep }
    P.blink = base.blink*(1 - sleep)
    P.eyeScale = base.eyeScale + 0.35*wide
    P.glow = base.glow*(1 - 0.6*sleep)
    P.gaze = base.gaze*(1 - sleep) + SIMD2(0, -0.05)*sleep
    if sleep > 0 { P.yaw = base.yaw*(1 - sleep) }
    return P
}

/// The demo cursor for `.watch`, -1…1 across the pill, 0 at the notch line.
func watchCursor(_ u: Float) -> SIMD2<Float> {
    [keys(u, [(0.1, -1), (1.1, 1), (1.9, -0.4), (2.6, 0), (3.6, 0), (4.3, -1)]),
     keys(u, [(0.1, 1), (1.1, 0.6), (2.6, 0.2), (3.6, 0.2), (4.3, 1)])]
}

extension CharacterPose {
    /// `base` with `trick` laid over it, faded in and out (see `PeekTrick.fade`).
    /// `strength` below 1 plays a smaller, softer version (Calm motion).
    static func withTrick(_ trick: PeekTrick, _ u: Float, base: CharacterPose, strength: Float = 1) -> CharacterPose {
        let D = trick.duration
        guard u > 0, u < D else { return base }
        let k = strength*sstep(0, trick.fade.in, u)*(1 - sstep(D - trick.fade.out, D, u))
        var P = blend(base, trickPose(trick, u, base: base), k)
        P.spin = trickPose(trick, u, base: base).spin
        return P
    }
}
