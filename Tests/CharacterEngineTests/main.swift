import Foundation
import simd

// Every character, state and motion style, simulated for a few seconds:
// the shader inputs must stay finite, and the bubble's pop must complete.
var failed = 0
func finite(_ v: SIMD4<Float>) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite && v.w.isFinite }

let vp = CharacterViewport(size: [112, 74], center: [56, 37], scale: 24)
for kind in CharacterKind.allCases {
    for motion in CharacterMotion.allCases {
        for state in CharacterState.allCases {
            let puppet = CharacterPuppet(kind: kind, state: .work, now: 0)
            var ok = true
            for f in 0..<240 {
                let t = Double(f)/60
                if f == 60 { puppet.setState(state, now: t, motion: motion.params) }
                let pose = puppet.pose(now: t, motion: motion.params)
                let (u, pts) = puppet.uniforms(pose, viewport: vp, finish: .obsidian, time: t, gazeOverride: nil)
                let all = [u.resCenter, u.a, u.b, u.c, u.d, u.pos, u.pivot, u.rot, u.gazeEye, u.lidFace, u.eyeA,
                           u.base, u.eyeCol, u.accent, u.bound, u.P0, u.P1, u.V0, u.V1, u.V2, u.V3] + pts
                if !all.allSatisfy(finite) || pts.count != 32 || u.bound.w <= 0 { ok = false; break }
            }
            if !ok { failed += 1; print("FAIL \(kind) \(motion) work → \(state): non-finite or malformed uniforms") }
        }
    }
}
print(failed == 0 ? "PASS uniforms stay finite for every character × motion × state transition" : "")

// The bubble pinches off, pops (burst sweeps to π) and regrows during "done".
do {
    let p = CharacterPuppet(kind: .bubble, state: .done, now: 0)
    var sawBurst = false, sawGone = false, regrown = false
    for f in 0..<180 {
        let pose = p.pose(now: Double(f)/60, motion: CharacterMotion.springy.params)
        if pose.p[5] > 0.5 && pose.p[5] < 3.1 { sawBurst = true }
        if p.bubbleGone { sawGone = true }
        if sawGone && !p.bubbleGone && pose.p[0] > 0.1 { regrown = true }
    }
    let ok = sawBurst && sawGone && regrown
    print("\(ok ? "PASS" : "FAIL") bubble done: tears open, disappears, regrows")
    if !ok { failed += 1 }
}

// Every trick stays finite, at full and Calm strength, and hands back exactly
// the pose it started from once it's over.
do {
    var ok = true
    for trick in PeekTrick.allCases {
        for strength: Float in [1, 0.65] {
            let puppet = CharacterPuppet(kind: .peek, state: .work, now: 0)
            puppet.trick = (trick, 1, strength)
            var t = 0.0
            while t < 1 + Double(trick.duration) + 0.2 {
                let pose = puppet.pose(now: t, motion: CharacterMotion.gooey.params)
                let (u, pts) = puppet.uniforms(pose, viewport: vp, finish: .neon, time: t, gazeOverride: nil)
                let all = [u.pos, u.pivot, u.rot, u.gazeEye, u.lidFace, u.eyeA, u.V0, u.V1, u.V2, u.V3] + pts
                if !all.allSatisfy(finite) { ok = false; failed += 1; print("FAIL \(trick) at \(t): non-finite"); break }
                t += 1.0/60
            }
            if puppet.trick != nil { ok = false; failed += 1; print("FAIL \(trick) never ended") }
        }
        // An event mid-trick cuts it off.
        let cut = CharacterPuppet(kind: .peek, state: .work, now: 0)
        cut.trick = (trick, 0, 1)
        _ = cut.pose(now: 0.5, motion: CharacterMotion.gooey.params)
        cut.setState(.need, now: 0.6, motion: CharacterMotion.gooey.params)
        // ...except an answer to the user (nod, shake), which plays on over the new state.
        if (cut.trick != nil) != trick.isAcknowledgement { ok = false; failed += 1; print("FAIL \(trick) \(cut.trick == nil ? "was cut off by" : "survived") a state change") }
    }
    // Dozing nods off, and any state change wakes it.
    let sleeper = CharacterPuppet(kind: .peek, state: .done, now: 0)
    sleeper.setDozing(true, now: 1)
    let asleep = sleeper.pose(now: 3, motion: CharacterMotion.gooey.params)
    if asleep.eye[3] < 0.9 { ok = false; failed += 1; print("FAIL dozing doesn't close the eyes") }
    sleeper.setState(.need, now: 3.1, motion: CharacterMotion.gooey.params)
    if sleeper.isDozing { ok = false; failed += 1; print("FAIL a state change didn't wake it") }
    if ok { print("PASS tricks stay finite, end on time, give way to events; dozing wakes") }
}

// Session status maps onto the right expression.
do {
    let checks: [(CharacterState, CharacterState)] = [
        (CharacterState(notification: NotchNotification(type: .permission, message: "x", permissionRequestId: "r")), .need),
        (CharacterState(notification: NotchNotification(type: .complete, message: "x")), .done),
        (CharacterState(notification: NotchNotification(type: .general, message: "x", title: NotchNotification.limitsTitle)), .warn),
        (CharacterState(notification: NotchNotification(type: .general, message: "x", title: NotchNotification.limitsOutTitle)), .error),
        (CharacterState(notification: NotchNotification(type: .error, message: "x")), .error),
        (CharacterState(notification: NotchNotification(type: .general, message: "x", title: NotchNotification.nudgeTitle)), .need),
    ]
    for (got, want) in checks where got != want { failed += 1; print("FAIL notification maps to \(got), want \(want)") }
    if checks.allSatisfy({ $0.0 == $0.1 }) { print("PASS notifications map to need / done / warn / error") }
}

// A turn that died on an API error reads as plain words, with the next step.
do {
    var ok = true
    func expect(_ got: StopFailure.Copy, _ title: String, _ message: String) {
        if got != StopFailure.Copy(title: title, message: message) { ok = false; failed += 1; print("FAIL stop failure copy: \(got)") }
    }
    expect(StopFailure.copy(error: "rate_limit", details: nil, resetsIn: "1h 12m"), NotchNotification.limitsOutTitle, "Hit the usage limit. Resets in 1h 12m.")
    expect(StopFailure.copy(error: "rate_limit", details: nil), NotchNotification.limitsOutTitle, "Hit the usage limit. Try again once it resets.")
    expect(StopFailure.copy(error: "authentication_failed", details: "401"), "Signed out", "Run /login in Claude Code, then try again.")
    expect(StopFailure.copy(error: nil, details: "{\"type\":\"error\"}"), "Stopped on an error", "The turn ended on an API error.")
    expect(StopFailure.copy(error: "something_new", details: "Context window\nexceeded"), "Stopped on an error", "Context window exceeded")
    if ok { print("PASS stop failures read as plain words") }
}

// Peek's six finishes and their colours: what Settings offers, and what the landing page
// mirrors (site/peek.js FINISHES and site/app.js LOOKS use the same indices, ids and colours).
do {
    var ok = true
    func bad(_ m: String) { ok = false; failed += 1; print("FAIL finishes: \(m)") }
    let peek = CharacterKind.peek.finishes
    if peek != [.neon, .obsidian, .porcelain, .gold, .balloon, .gummy] { bad("Peek offers \(peek)") }
    // the shader picks a finish by index, and the web port hard-codes the same ones
    let index: [(CharacterFinish, Int32)] = [(.obsidian, 0), (.porcelain, 2), (.gold, 9), (.neon, 11), (.gummy, 12), (.balloon, 14)]
    for (f, i) in index where f.shaderIndex != i { bad("\(f) is shader index \(f.shaderIndex), want \(i)") }
    let tones: [CharacterFinish: [String]] = [
        .neon: [],
        .obsidian: ["black", "midnight", "plum", "forest"],
        .porcelain: ["white", "sage", "blush", "sky"],
        .gold: ["gold", "rose", "white"],
        .balloon: ["pink", "sky", "lemon", "lilac"],
        .gummy: ["cherry", "lime", "tangerine", "grape"],
    ]
    for f in peek {
        let ts = f.tones
        if ts.map(\.id) != tones[f] { bad("\(f) has tones \(ts.map(\.id))") }
        if Set(ts.map(\.name)).count != ts.count || ts.contains(where: { $0.name.isEmpty }) { bad("\(f) tone names are empty or repeated") }
        for t in ts where !(0...2).allSatisfy({ (0...1).contains(t.base[$0]) }) { bad("\(f).\(t.id) base \(t.base) is out of range") }
        // with no colour saved, the finish looks exactly like its first colour
        if let first = ts.first, first.base != f.base { bad("\(f) base \(f.base) isn't its first tone's \(first.base)") }
        // every look renders: finite uniforms, its colour in the body, eyes that stand out from it
        for t in ts.isEmpty ? [nil] : ts.map(Optional.some) {
            let puppet = CharacterPuppet(kind: .peek, state: .work, now: 0)
            let (u, pts) = puppet.uniforms(puppet.pose(now: 1, motion: CharacterMotion.gooey.params), viewport: vp, finish: f, tone: t, time: 1, gazeOverride: nil)
            let name = "\(f)\(t.map { "." + $0.id } ?? "")"
            if !([u.base, u.eyeCol] + pts).allSatisfy(finite) { bad("\(name) has non-finite uniforms"); continue }
            let body = t?.base ?? f.base, eye = SIMD3(u.eyeCol.x, u.eyeCol.y, u.eyeCol.z)
            if SIMD3(u.base.x, u.base.y, u.base.z) != body { bad("\(name) renders base \(u.base), want \(body)") }
            let lum = { (c: SIMD3<Float>) in c.x*0.299 + c.y*0.587 + c.z*0.114 }
            if abs(lum(eye) - lum(body)) < 0.3 { bad("\(name) eyes don't stand out from the body") }
        }
    }
    if ok { print("PASS Peek's six finishes, 19 colours: ids, shader indices, uniforms, eye contrast") }
}


// MARK: - Peek in motion
//
// What the eye would catch: a jump between two frames, a pose that runs out of the pill,
// a body that balloons or thins, a "still" pose that never comes to rest.

/// What decides where things are on screen, as plain numbers (character units and radians).
func geometry(_ u: CharacterUniforms) -> [Float] {
    [u.pos.x, u.pos.y, u.pos.z, u.pivot.x, u.rot.x, u.rot.y, u.rot.z, u.a.w,
     u.V0.x, u.V0.y, u.V0.z, u.V1.x, u.V1.y, u.V1.z, u.V2.x, u.V2.y, u.V3.x, u.V3.y, u.P0.x, u.P0.y]
}
/// The face and the light: gaze, eye size, lids, blink, think, eye shapes, glow, rim, accent.
func expression(_ u: CharacterUniforms) -> [Float] {
    [u.gazeEye.x, u.gazeEye.y, u.gazeEye.z, u.gazeEye.w, u.lidFace.x, u.lidFace.y, u.b.w,
     u.eyeA.x, u.eyeA.y, u.eyeA.z, u.eyeA.w, u.d.x, u.c.x, u.c.y, u.accent.x, u.accent.y, u.accent.z]
}
func step(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).map { abs($0 - $1) }.max() ?? 0 }

/// The pill's wing, in character units from the notch edge: 56 pt wide, 37 + 14 pt tall, at
/// `CharacterKind.peek.notchUnits` units per notch height.
let wing: (x: Float, bottom: Float) = {
    let perUnit = Float(37)/CharacterKind.peek.notchUnits
    return (28/perUnit, -51/perUnit)
}()

/// Runs Peek through a script at 60 Hz. `events` fire at their frame; `each` sees every frame.
func run(_ start: CharacterState, motion: CharacterMotion, frames: Int, events: [Int: (CharacterPuppet, Double) -> Void],
         each: (Int, CharacterPuppet, CharacterPose, CharacterUniforms) -> Void) {
    let M = motion.params
    let puppet = CharacterPuppet(kind: .peek, state: start, now: 0)
    for f in 0..<frames {
        let t = Double(f)/60
        events[f]?(puppet, t)
        let pose = puppet.pose(now: t, motion: M)
        let (u, _) = puppet.uniforms(pose, viewport: vp, finish: .neon, time: t, gazeOverride: nil)
        each(f, puppet, pose, u)
    }
}

// No pops: any state into any other, early or late, and a second change on top of the first.
// The frame a state changes on must carry on from the frames around it (no jump, and no
// stall either), and nothing on screen may ever move further in one frame than the fastest
// ordinary motion: a paw catching hold again on the Springy setting, about a third of a unit.
do {
    var worstMove: Float = 0, worstSwitch: Float = 0, worstFace: Float = 0, ok = true
    let maxMove: Float = 0.36, maxFace: Float = 0.12
    func bad(_ m: String) { if ok { print("FAIL \(m)") }; ok = false; failed += 1 }
    for motion in CharacterMotion.allCases {
        let M = motion.params
        for a in CharacterState.allCases {
            for b in CharacterState.allCases where b != a {
                for at in [20, 75, 200] {                           // mid-arrival, settling, at rest
                    let c = CharacterState.allCases[(CharacterState.allCases.firstIndex(of: b)! + 3) % CharacterState.allCases.count]
                    let first = 8 + at, second = first + 14         // 0.23 s apart: the first change is still in flight
                    var lastG: [Float]?, lastE: [Float]?, moves: [Float] = [0], faces: [Float] = [0]
                    run(.work, motion: motion, frames: at + 150, events: [
                        8: { p, t in p.setState(a, now: t, motion: M) },
                        first: { p, t in p.setState(b, now: t, motion: M) },
                        second: { p, t in if c != b { p.setState(c, now: t, motion: M) } },
                    ]) { _, _, _, u in
                        let g = geometry(u), e = expression(u)
                        if let lastG, let lastE { moves.append(step(lastG, g)); faces.append(step(lastE, e)) }
                        lastG = g; lastE = e
                    }
                    let name = "\(motion) \(a) → \(b) → \(c) (\(at))"
                    worstMove = max(worstMove, moves.max() ?? 0)
                    if let f = moves.firstIndex(where: { $0 > maxMove }) { bad("pop: \(name), frame \(f): moved \(moves[f])") }
                    for f in [first, second] {
                        // the change may not stand out from the frames either side of it
                        let around = max(moves[f - 1], moves[f + 1]), jump = moves[f] - around
                        worstSwitch = max(worstSwitch, jump); worstFace = max(worstFace, faces[f])
                        if jump > 0.02 + 0.5*around { bad("pop on the change: \(name), frame \(f): moved \(moves[f]), \(around) around it") }
                        if moves[f] < 0.4*min(moves[f - 1], moves[f + 1]) - 0.004 { bad("stall on the change: \(name), frame \(f): moved \(moves[f]), \(moves[f - 1]) before and \(moves[f + 1]) after") }
                        if faces[f] > maxFace { bad("the face jumps on the change: \(name), frame \(f): \(faces[f])") }
                    }
                }
            }
        }
    }
    print("\(ok ? "PASS" : "FAIL") no pops or stalls between any two states, at any moment (largest step \(worstMove) units; a change stands out from its neighbours by at most \(worstSwitch); face \(worstFace))")
}

// Waking from a doze, a trick cut short, and one trick taking over another: no jumps either.
do {
    var ok = true, worst: Float = 0
    let M = CharacterMotion.gooey.params
    let scripts: [(String, [Int: (CharacterPuppet, Double) -> Void])] = [
        ("wake from a doze", [30: { p, t in p.setDozing(true, now: t) }, 200: { p, t in p.setState(.need, now: t, motion: M) }]),
        ("wake, same state", [30: { p, t in p.setDozing(true, now: t) }, 200: { p, t in p.setDozing(false, now: t) }]),
        ("a trick cut short", [30: { p, t in p.play(.oneHand, now: t, motion: M) }, 75: { p, t in p.setState(.done, now: t, motion: M) }]),
        ("a nod over a trick", [30: { p, t in p.play(.wave, now: t, motion: M) }, 80: { p, t in p.play(.nod, now: t, motion: M) }]),
        ("a shake, then a new state", [30: { p, t in p.play(.shake, now: t, motion: M) }, 45: { p, t in p.setState(.think, now: t, motion: M) }]),
        ("a greeting", [30: { p, t in p.greet(now: t) }]),
    ]
    for (name, events) in scripts {
        var last: [Float]?
        run(.work, motion: .gooey, frames: 360, events: events) { f, _, _, u in
            let g = geometry(u)
            if let last {
                let move = step(last, g); worst = max(worst, move)
                if move > 0.2 { ok = false; failed += 1; print("FAIL pop: \(name), frame \(f): moved \(move)") }
            }
            last = g
        }
    }
    print("\(ok ? "PASS" : "FAIL") waking, cutting a trick short and swapping tricks never jump (largest step \(worst) units)")
}

// Framing: in every state and motion, through the arrival and at rest, and through every
// trick, Peek's outline stays inside the pill's wing. Nothing is cut off at its edges.
do {
    var ok = true
    func inside(_ p: CharacterPuppet, _ pose: CharacterPose, _ what: @autoclosure () -> String) {
        for q in p.peekOutline(pose) where abs(q.x) > wing.x - 0.02 || q.y < wing.bottom + 0.02 {
            if ok { print("FAIL framing: \(what()) reaches (\(q.x), \(q.y)); the wing is ±\(wing.x) wide and \(wing.bottom) deep") }
            ok = false; failed += 1; return
        }
    }
    for motion in CharacterMotion.allCases {
        let M = motion.params
        for from in [CharacterState.work, .need, .idle] {
            for state in CharacterState.allCases where state != from {
                run(from, motion: motion, frames: 60 + 720, events: [60: { p, t in p.setState(state, now: t, motion: M) }]) { f, p, pose, _ in
                    inside(p, pose, "\(motion) \(from) → \(state) at frame \(f)")
                }
            }
        }
    }
    for trick in PeekTrick.allCases {
        // on their own they only play over the calm states; an answer can come over "needs you" too
        for state in [CharacterState.work, .think, .done] + (trick.isAcknowledgement ? [.need] : []) {
            let M = CharacterMotion.gooey.params
            run(state, motion: .gooey, frames: 120 + Int(trick.duration*60) + 90, events: [120: { p, t in p.play(trick, now: t, motion: M) }]) { f, p, pose, _ in
                inside(p, pose, "\(trick) over \(state) at frame \(f)")
            }
        }
    }
    print("\(ok ? "PASS" : "FAIL") every state, transition and trick stays inside the pill's wing")
}

// The soft body: it keeps its volume (stretch and squash stay modest, arms thin as they
// lengthen), Calm has none, and it comes to exact rest so a still Peek costs nothing to draw.
do {
    var ok = true
    func bad(_ m: String) { if ok { print("FAIL soft body: \(m)") }; ok = false; failed += 1 }
    var thin: Float = 1, thick: Float = 0, reach: (short: Float, long: Float) = (9, 0)
    for motion in CharacterMotion.allCases {
        let M = motion.params
        for state in CharacterState.allCases where state != .work {
            run(.work, motion: motion, frames: 420, events: [40: { p, t in p.setState(state, now: t, motion: M) }]) { f, _, pose, u in
                if !(0.78...1.3).contains(pose.squash) { bad("\(motion) \(state) frame \(f): squash \(pose.squash)") }
                if abs(pose.bend) > 0.3001 || !(0...0.12).contains(pose.pear) { bad("\(motion) \(state) frame \(f): bend \(pose.bend), pear \(pose.pear)") }
                if motion == .calm && (pose.bend != 0 || pose.dangle != .zero) { bad("calm \(state) frame \(f) has a soft body: bend \(pose.bend)") }
                // an arm's cross-section shrinks as it stretches: radius² × length stays about the same
                for (r, end, sh) in [(u.P0.z, u.V0, u.V2), (u.P0.w, u.V1, u.V3)] {
                    let L = simd_length(SIMD3(end.x - sh.x, end.y - sh.y, end.z - sh.z))
                    if !(0.055...0.103).contains(r) { bad("\(motion) \(state) frame \(f): arm radius \(r)") }
                    if L < reach.short { reach.short = L; thick = r }
                    if L > reach.long { reach.long = L; thin = r }
                }
            }
        }
    }
    if !(reach.long > reach.short*1.5 && thin < thick*0.85) { bad("arms don't thin as they stretch: \(thick) at \(reach.short) long, \(thin) at \(reach.long)") }

    // At rest it is exactly still: Calm (which Reduce Motion uses) after "done" and "error".
    for state in [CharacterState.done, .error] {
        var first: [Float]?
        run(.work, motion: .calm, frames: 600, events: [10: { p, t in p.setState(state, now: t, motion: CharacterMotion.calm.params) }]) { f, _, _, u in
            guard f >= 420 else { return }
            let g = geometry(u) + expression(u)
            // (the last of the arrival glow is still fading; the renderer skips anything under 0.006)
            if let first, step(first, g) > 5e-4 { bad("calm \(state) is still moving at frame \(f): \(step(first, g))") }
            if first == nil { first = g }
        }
    }
    // Gooey after a hard swing: the belly's jiggle dies out completely instead of creeping forever.
    do {
        var bends: [Float] = []
        run(.work, motion: .gooey, frames: 900, events: [10: { p, t in p.setState(.error, now: t, motion: CharacterMotion.gooey.params) }]) { f, _, pose, _ in
            if f >= 840 { bends.append(pose.bend) }
        }
        if (bends.max() ?? 1) - (bends.min() ?? 0) > 0.004 { bad("gooey error never settles: bend still swings \(bends.min() ?? 0)…\(bends.max() ?? 0)") }
    }
    print("\(ok ? "PASS" : "FAIL") soft body keeps its volume, thins its arms as they stretch (\(thick) → \(thin)), rests exactly, and Calm has none")
}

// Expressions change through a blink, never through a shape halfway between two eyes.
do {
    var ok = true, sawShut = false
    let M = CharacterMotion.gooey.params
    run(.work, motion: .gooey, frames: 200, events: [60: { p, t in p.setState(.done, now: t, motion: M) }, 130: { p, t in p.setState(.error, now: t, motion: M) }]) { f, _, pose, u in
        let total = pose.eye.reduce(0, +), share = (pose.eye.max() ?? 0)/max(total, 1e-4)
        if share < 0.58 {
            sawShut = true
            if u.b.z < 0.95 { ok = false; failed += 1; print("FAIL eyes are open halfway between two shapes at frame \(f): blink \(u.b.z), share \(share)") }
        }
    }
    if !sawShut { ok = false; failed += 1; print("FAIL eye shapes never crossed over") }
    if ok { print("PASS eyes shut on the way from one shape to another") }
}

// The two answers: a nod for Allow, a shake for Deny. They start at once, read at notch size,
// stay inside the pill, never jump, hand back the pose underneath, and are never picked at random.
do {
    var ok = true
    func bad(_ m: String) { print("FAIL answers: \(m)"); ok = false; failed += 1 }
    if PeekTrick.idlePool.contains(where: { $0.isAcknowledgement || $0 == .doze || $0 == .watch }) { bad("the random pool holds \(PeekTrick.idlePool)") }
    if !PeekTrick.nod.isAcknowledgement || !PeekTrick.shake.isAcknowledgement || PeekTrick.wave.isAcknowledgement { bad("wrong tricks count as answers") }
    if PeekTrick.nod.title != "Nod" || PeekTrick.shake.title != "Head shake" { bad("titles are \(PeekTrick.nod.title), \(PeekTrick.shake.title)") }
    if !(0.8...1.0).contains(PeekTrick.nod.duration) || !(0.9...1.1).contains(PeekTrick.shake.duration) { bad("durations are \(PeekTrick.nod.duration), \(PeekTrick.shake.duration)") }
    let perUnit = Float(37)/CharacterKind.peek.notchUnits            // points per unit in the pill
    for motion in [CharacterMotion.gooey, .springy, .calm] {
        let M = motion.params, strength: Float = motion == .calm ? 0.65 : 1
        for state in [CharacterState.work, .think, .need, .done] {
            for trick in [PeekTrick.nod, .shake] {
                // the same Peek twice: one answers, the other doesn't
                let plain = CharacterPuppet(kind: .peek, state: state, now: 0), acting = CharacterPuppet(kind: .peek, state: state, now: 0)
                var early: Float = 0, peak: Float = 0, squint: Float = 0, last: [Float]?, after: Float = 0
                for f in 0..<300 {
                    let t = Double(f)/60
                    if f == 120 { acting.play(trick, now: t, strength: strength, motion: M) }
                    let a = acting.pose(now: t, motion: M), b = plain.pose(now: t, motion: M)
                    let (ua, _) = acting.uniforms(a, viewport: vp, finish: .neon, time: t, gazeOverride: nil)
                    let (ub, _) = plain.uniforms(b, viewport: vp, finish: .neon, time: t, gazeOverride: nil)
                    // how far the face has moved on screen, in points: down for a nod, sideways for a shake
                    let face = trick == .nod ? (ub.pos.y - ua.pos.y) + 0.64*sin(ua.rot.z - ub.rot.z) : abs((ua.pos.x - ub.pos.x) - 0.64*sin(ua.rot.y - ub.rot.y))
                    let moved = face*perUnit
                    if f > 120 && f <= 129 { early = max(early, moved) }
                    if f > 120 && f <= 120 + Int(trick.duration*60) { peak = max(peak, moved); squint = max(squint, a.eye[1] - b.eye[1]) }
                    if f >= 120 + Int(trick.duration*60) + 75 { after = max(after, step(geometry(ua), geometry(ub))) }
                    let g = geometry(ua)
                    if let last, step(last, g) > 0.2 { bad("\(trick) over \(state) (\(motion)) jumps \(step(last, g)) at frame \(f)") }
                    last = g
                    for q in acting.peekOutline(a) where abs(q.x) > wing.x - 0.02 || q.y < wing.bottom + 0.02 { bad("\(trick) over \(state) (\(motion)) leaves the pill at frame \(f)"); break }
                }
                let name = "\(trick) over \(state) (\(motion))"
                if early < 0.5 { bad("\(name) hasn't started after 0.15 s: the face moved \(early) pt") }
                if peak < (motion == .calm ? 1.2 : 2.0) { bad("\(name) is too small to read: the face moves \(peak) pt") }
                if peak > 7 { bad("\(name) is too big: the face moves \(peak) pt") }
                if trick == .nod && state != .done && squint < 0.6*strength { bad("\(name) has no happy squint (\(squint))") }
                if acting.trick != nil { bad("\(name) never ended") }
                if after > 0.004 { bad("\(name) doesn't hand back the pose underneath: off by \(after)") }
            }
        }
    }
    // A state change mid-answer: the answer plays on, over the new state.
    let p = CharacterPuppet(kind: .peek, state: .need, now: 0), M = CharacterMotion.gooey.params
    _ = p.pose(now: 0.5, motion: M)
    p.play(.nod, now: 1, motion: M)
    _ = p.pose(now: 1.1, motion: M)
    p.setState(.work, now: 1.2, motion: M)
    if p.trick?.kind != .nod || p.state != .work { bad("a state change cut the nod off") }
    _ = p.pose(now: 2.1, motion: M)
    if p.trick != nil { bad("the nod didn't end on time after a state change") }
    if ok { print("PASS nod and shake start at once, read at notch size, stay in the pill, never jump, and aren't picked at random") }
}

if failed > 0 { print("\(failed) character case(s) failed"); exit(1) }
print("\nAll character cases passed")
