import AppKit
import MetalKit
import QuartzCore
import simd

/// Shared Metal state: one device, one library compiled from source in the
/// background at launch, and a lazily built pipeline per (character, finish).
final class CharacterRenderer {
    static let shared = CharacterRenderer()

    let device: MTLDevice?
    let queue: MTLCommandQueue?
    private var library: MTLLibrary?
    private var pipelines: [String: MTLRenderPipelineState] = [:]
    private var building: Set<String> = []
    /// Pipelines that failed to build. Never retried: a failure is deterministic,
    /// and retrying from `draw` would recompile every frame.
    private var failed: Set<String> = []
    private var libraryRequested = false
    private let lock = NSLock()
    private let compileQueue = DispatchQueue(label: "notchsogood.character.compile", qos: .userInitiated)

    private init() {
        device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
    }

    /// Compile the shader library early so the first character appears instantly.
    func prepare(warm: [(CharacterKind, CharacterFinish)] = []) {
        lock.lock()
        let needsLibrary = !libraryRequested
        libraryRequested = true
        lock.unlock()
        guard needsLibrary, let device else { return }
        compileQueue.async { [weak self] in
            do {
                let lib = try device.makeLibrary(source: CharacterShaderSource.metal, options: nil)
                self?.lock.lock(); self?.library = lib; self?.lock.unlock()
                for (k, f) in warm { _ = self?.buildPipeline(kind: k, finish: f) }
            } catch {
                NSLog("NotchSoGood: character shader failed to compile: \(error)")
            }
        }
    }

    /// The pipeline if it's ready; otherwise starts building it and returns nil
    /// (the view simply draws nothing for a frame or two).
    func pipeline(kind: CharacterKind, finish: CharacterFinish) -> MTLRenderPipelineState? {
        let key = "\(kind.rawValue)_\(finish.rawValue)"
        lock.lock()
        if let p = pipelines[key] { lock.unlock(); return p }
        let start = library != nil && !building.contains(key) && !failed.contains(key)
        if start { building.insert(key) }
        lock.unlock()
        if !libraryRequested { prepare() }
        if start {
            compileQueue.async { [weak self] in _ = self?.buildPipeline(kind: kind, finish: finish) }
        }
        return nil
    }

    /// Blocking variant for still frames (`snapshot`).
    func pipelineBlocking(kind: CharacterKind, finish: CharacterFinish) -> MTLRenderPipelineState? {
        lock.lock(); let hasLibrary = library != nil; libraryRequested = true; lock.unlock()
        if !hasLibrary, let device, let lib = try? device.makeLibrary(source: CharacterShaderSource.metal, options: nil) {
            lock.lock(); if library == nil { library = lib }; lock.unlock()
        }
        return buildPipeline(kind: kind, finish: finish)
    }

    /// One still frame of a character, `t` seconds into a state, as an image.
    /// Blocks until the pipeline exists (it compiles on first use), so call it
    /// off the main thread. Used where a live Metal layer can't be composited
    /// (menu bar windows) and by the debug snapshot harness.
    func snapshot(kind: CharacterKind, state: CharacterState, finish: CharacterFinish, tone: CharacterTone? = nil, motion: CharacterMotion = .gooey,
                  framing: CharacterFraming, sizePt: CGSize, scale: CGFloat, t: Double, gaze: SIMD2<Float>? = nil,
                  aura: Bool = true) -> CGImage? {
        guard let device, let queue, let pipeline = pipelineBlocking(kind: kind, finish: finish) else { return nil }
        let w = Int(sizePt.width*scale), h = Int(sizePt.height*scale)
        guard w > 0, h > 0 else { return nil }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]; td.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: td) else { return nil }
        // Step the puppet at 60 Hz so springs settle exactly as they do live.
        let puppet = CharacterPuppet(kind: kind, state: state, now: 0)
        var pose = puppet.pose(now: 0, motion: motion.params)
        for f in 1...max(1, Int(t*60)) { pose = puppet.pose(now: Double(f)/60, motion: motion.params) }
        let vp = framing.viewport(sizePt: sizePt, pixelsPerPoint: scale, kind: kind, state: state)
        var (u, pts) = puppet.uniforms(pose, viewport: vp, finish: finish, tone: tone, time: t, gazeOverride: gaze)
        if !framing.allowsAura || !aura { u.c.w = 0 }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let cb = queue.makeCommandBuffer(), let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<CharacterUniforms>.stride, index: 0)
        pts.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w*h*4)
        tex.getBytes(&bytes, bytesPerRow: w*4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info) else { return nil }
        return ctx.makeImage()
    }

    @discardableResult
    private func buildPipeline(kind: CharacterKind, finish: CharacterFinish) -> MTLRenderPipelineState? {
        let key = "\(kind.rawValue)_\(finish.rawValue)"
        lock.lock()
        if let p = pipelines[key] { lock.unlock(); return p }
        let lib = library
        lock.unlock()
        guard let lib, let device else { return nil }
        do {
            let constants = MTLFunctionConstantValues()
            var k = kind.shaderIndex, f = finish.shaderIndex
            constants.setConstantValue(&k, type: .int, index: 0)
            constants.setConstantValue(&f, type: .int, index: 1)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: "characterVertex")
            desc.fragmentFunction = try lib.makeFunction(name: "characterFragment", constantValues: constants)
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            let state = try device.makeRenderPipelineState(descriptor: desc)
            lock.lock(); pipelines[key] = state; building.remove(key); lock.unlock()
            return state
        } catch {
            lock.lock(); building.remove(key); failed.insert(key); lock.unlock()
            NSLog("NotchSoGood: character pipeline \(key) failed: \(error)")
            return nil
        }
    }
}

/// How a character sits in its view.
enum CharacterFraming: Equatable {
    /// The compact pill's ear: the view's top edge is the notch line.
    case pill
    /// The pill's size, set by the notch height, in a view taller than the
    /// notch: room below for poses that hang lower (reaching for you).
    case notch(height: CGFloat)
    /// A notification card: hangs beside the notch at a fixed size (points per unit).
    case card(scale: CGFloat)
    /// A square preview tile (settings), framed like the lab's tiles.
    case tile
    /// An icon-sized tile: closer in, so the character fills it.
    case portrait
    /// An avatar in a box: the whole character with air on every side, hanging
    /// from a notch drawn just inside the box's top edge (see `NotchTile`).
    case badge

    func viewport(sizePt: CGSize, pixelsPerPoint s: CGFloat, kind: CharacterKind, state: CharacterState) -> CharacterViewport {
        let w = Float(sizePt.width*s), h = Float(sizePt.height*s)
        switch self {
        case .pill:
            let scale = h/kind.notchUnits
            return CharacterViewport(size: [w, h], center: [w/2, h/2], scale: scale)
        case .notch(let height):
            return CharacterViewport(size: [w, h], center: [w/2, h/2], scale: Float(height*s)/kind.notchUnits)
        case .card(let unit):
            return CharacterViewport(size: [w, h], center: [w/2, h/2], scale: Float(unit*s))
        // Tiles and portraits hang from their top edge like the notch does, sized
        // from each character's own proportions: a tile shows the whole
        // character with a little air, a portrait comes in close.
        case .tile:
            // Out cold, Peek dangles lower and off to one side: step back a little so it stays in the tile.
            let wide = kind == .peek && state == .error
            let scale = h/(kind.notchUnits*(wide ? 1.26 : 1.12))
            return CharacterViewport(size: [w, h], center: [w/2 - (wide ? 0.14*scale : 0), h/2], scale: scale)
        case .portrait:
            return CharacterViewport(size: [w, h], center: [w/2, h/2], scale: h/(kind.notchUnits*0.86))
        case .badge:
            let fit = Self.badgeFit(for: state), scale = h/(kind.notchUnits*fit.units)
            return CharacterViewport(size: [w, h], center: [w/2 - fit.shiftX*scale, h/2], scale: scale,
                                     notchY: h*Float(Self.badgeNotch.height))
        }
    }

    /// How much taller than the character a badge is, and its notch as a
    /// fraction of the box: deep enough to hold the grip, wide enough to cover it.
    /// How much taller than the character a badge is in each pose, and how far
    /// (in character units) the pose leans right. Reaching out for you, Peek
    /// hangs at arm's length; out cold, it dangles from one arm, off to the side.
    static func badgeFit(for state: CharacterState) -> (units: Float, shiftX: Float) {
        switch state {
        case .need: return (1.42, 0)
        case .error: return (1.32, 0.14)
        default: return (1.12, 0)
        }
    }
    static let badgeNotch = CGSize(width: 0.8, height: 0.11)

    /// The glow around the character only works where nothing clips it.
    var allowsAura: Bool { self == .tile || self == .portrait || self == .badge }
}

/// A transparent Metal view that draws one animated character. It owns its puppet
/// and timeline, pauses itself whenever its window isn't visible, and never takes
/// mouse events (clicks fall through to the SwiftUI view underneath).
final class CharacterMTKView: MTKView, MTKViewDelegate {
    private(set) var kind: CharacterKind = .peek
    private(set) var state: CharacterState = .idle
    var finish: CharacterFinish = .obsidian
    var tone: CharacterTone?
    var motion: CharacterMotion = .gooey
    var framing: CharacterFraming = .pill
    var gazeOverride: SIMD2<Float>? {
        didSet { if oldValue == nil, gazeOverride != nil, lively { puppet.greet(now: now) } }
    }
    var reduceMotion = false
    /// The pill's character has a life of its own between events: tricks, a
    /// doze when nothing's happened for a while, eyes on your pointer. Off
    /// everywhere else (cards, previews), where it should hold its pose.
    var lively = false
    /// The rate SwiftUI asked for; tricks and the pointer run at 60 while they last.
    var baseFramesPerSecond = 60 { didSet { updateFrameRate() } }

    private var puppet: CharacterPuppet
    /// The last pipeline drawn for this character, kept while a new finish compiles
    /// so changing finish never blanks the view.
    private var lastPipeline: (kind: CharacterKind, state: MTLRenderPipelineState)?
    private let start = CACurrentMediaTime()
    private var windowObservers: [NSObjectProtocol] = []

    private var now: Double { CACurrentMediaTime() - start }

    init(kind: CharacterKind, state: CharacterState) {
        self.kind = kind
        self.state = state
        self.puppet = CharacterPuppet(kind: kind, state: state, now: 0)
        super.init(frame: .zero, device: CharacterRenderer.shared.device)
        delegate = self
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        framebufferOnly = true
        // The drawable is sized when the view is, not checked on every frame:
        // MTKView's per-frame resize check dirtied the window's layout, and
        // SwiftUI redid the whole pill's layout behind each character frame.
        autoResizeDrawable = false
        enableSetNeedsDisplay = false
        preferredFramesPerSecond = 60
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = .clear
        (layer as? CAMetalLayer)?.isOpaque = false
        CharacterRenderer.shared.prepare()
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        windowObservers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setKind(_ k: CharacterKind) {
        guard k != kind else { return }
        kind = k
        puppet = CharacterPuppet(kind: k, state: state, now: now)
    }

    func setState(_ s: CharacterState) {
        guard s != state else { return }
        state = s
        puppet.setState(s, now: now, motion: effectiveMotion)
        noteActivity()
    }

    // MARK: Life between events (pill only)

    /// When to try the next trick, the last one played, and the last loop-de-loop.
    private var nextTrickAt = CharacterMTKView.trickGap()
    private var lastTrick: PeekTrick?
    private var lastTwirl: Double = -.infinity
    private var lastActivity: Double = 0
    /// How much the eyes are on the pointer (eased 0…1), and where.
    private var pointerWeight: Float = 0
    private var pointerGaze = SIMD2<Float>(0, 0)
    private var lastTick: Double?
    private var activityToken = 0

    /// Calm states only: anything that needs you has to read in under a second.
    private var calmState: Bool { state == .work || state == .think || state == .done }

    /// Do this trick now (once per request), e.g. a hello wave on the tour. A nod or a shake
    /// answers the user, so it starts at once even over another trick; the rest wait their turn.
    func perform(_ trick: PeekTrick) {
        guard kind == .peek, !reduceMotion, puppet.trick == nil || trick.isAcknowledgement else { return }
        puppet.play(trick, now: now, strength: motion == .calm ? 0.65 : 1, motion: effectiveMotion)
        if trick.isAcknowledgement { noteActivity() }           // wakes it, and puts off the next trick
        updateFrameRate()
    }

    /// Something happened (an event, a state change): wake up, and no trick right away.
    func noteActivity(_ token: Int? = nil) {
        if let token { guard token != activityToken else { return }; activityToken = token }
        lastActivity = now
        puppet.setDozing(false, now: now)
        scheduleTrick(from: now)
    }

    private func scheduleTrick(from t: Double) { nextTrickAt = t + Self.trickGap() }

    #if DEBUG
    /// Debug builds: NSG_TRICK_EVERY / NSG_DOZE_AFTER (seconds) shorten the waits for testing.
    private static let env = ProcessInfo.processInfo.environment
    private static func trickGap() -> Double { env["NSG_TRICK_EVERY"].flatMap(Double.init) ?? Double.random(in: 25...60) }
    private static let dozeAfter = env["NSG_DOZE_AFTER"].flatMap(Double.init) ?? 180
    #else
    private static func trickGap() -> Double { Double.random(in: 25...60) }
    private static let dozeAfter: Double = 180
    #endif

    private func pickTrick(at t: Double) -> PeekTrick? {
        var pool = PeekTrick.idlePool
        pool.removeAll { $0 == lastTrick }
        if motion == .calm || t - lastTwirl < 300 { pool.removeAll { $0 == .twirl } }
        return pool.randomElement()
    }

    /// One tick of the director: start a trick when it's due, doze after three
    /// quiet minutes, follow the pointer when it's near.
    private func live(_ pose: inout CharacterPose, at t: Double) {
        let dt = Float(min(0.1, max(0, t - (lastTick ?? t)))); lastTick = t
        guard lively, kind == .peek else { return }
        let hovered = gazeOverride != nil

        // Doze after three minutes with nothing happening.
        if calmState, !puppet.isDozing, t - lastActivity > Self.dozeAfter { puppet.setDozing(true, now: t) }

        // Tricks: calm states, not hovered, not asleep, not with Reduce Motion.
        if t >= nextTrickAt {
            if calmState, !hovered, !puppet.isDozing, !reduceMotion, puppet.trick == nil, let trick = pickTrick(at: t) {
                puppet.trick = (trick, t, motion == .calm ? 0.65 : 1)
                lastTrick = trick
                if trick == .twirl { lastTwirl = t }
            }
            scheduleTrick(from: t)
        }

        // Eyes on the pointer when it's near the notch.
        var target: Float = 0
        if calmState, !hovered, !puppet.isDozing, puppet.trick == nil, let window, let screen = window.screen {
            let mouse = NSEvent.mouseLocation
            let me = window.convertToScreen(convert(bounds, to: nil))
            let dx = Float(mouse.x - me.midX), below = Float(me.maxY - mouse.y)
            if abs(dx) < 320, below > 0, below < 200, screen.frame.contains(mouse) {
                target = 1
                pointerGaze = [0.14*max(-1, min(1, dx/220)), -0.05 - 0.04*max(0, min(1, below/150))]
            }
        }
        pointerWeight += (target - pointerWeight)*min(1, dt*7)
        if pointerWeight > 0.005 {
            let w = pointerWeight
            pose.gaze = pose.gaze*(1 - w) + pointerGaze*w
            pose.yaw = pose.yaw*(1 - w) + (-pointerGaze.x*1.6)*w
        }
        updateFrameRate(at: t)
    }

    private func updateFrameRate(at t: Double? = nil) {
        let busy = lively && (puppet.isPerforming(now: t ?? now) || pointerWeight > 0.005)
        let fps = busy ? 60 : baseFramesPerSecond
        if preferredFramesPerSecond != fps { preferredFramesPerSecond = fps }
    }

    private var effectiveMotion: CharacterMotion.Params {
        reduceMotion ? CharacterMotion.calm.params : motion.params
    }

    // Pause when hidden: the pill and cards are ordered out far more than they're shown.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        windowObservers = []
        guard let window else { isPaused = true; return }
        resizeDrawable()
        updatePause(window)
        // Occlusion alone isn't enough: menu bar and settings windows are often
        // still offscreen when the view arrives and can become visible without
        // an occlusion change reaching us, which left the character never drawn.
        // A Space change can hide a panel without an occlusion notice reaching
        // us (full-screen apps): recheck then too, so a hidden character never
        // keeps drawing.
        windowObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, let w = self.window else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.updatePause(w) }
        })
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didExposeNotification, NSWindow.didResizeNotification] {
            windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                guard let self, let w = note.object as? NSWindow else { return }
                self.updatePause(w)
            })
        }
        for delay in [0.05, 0.25, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let w = self.window else { return }
                self.updatePause(w)
            }
        }
    }

    private func updatePause(_ window: NSWindow) {
        let visible = window.isVisible && window.occlusionState.contains(.visible)
        // Coming back into view: redraw for certain rather than trust the layer.
        if visible && isPaused { lastDrawn = nil; scheduleTrick(from: now) }
        isPaused = !visible
        // Never leave a blank view: draw one frame whenever we resume.
        if visible { draw() }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { lastDrawn = nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resizeDrawable()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resizeDrawable()
    }

    private func resizeDrawable() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let size = CGSize(width: (bounds.width*scale).rounded(), height: (bounds.height*scale).rounded())
        guard size.width > 0, size.height > 0, size != drawableSize else { return }
        drawableSize = size
        lastDrawn = nil
    }

    /// What was last put on screen. Each tick computes the pose (cheap), but
    /// only takes a drawable and commits GPU work when the picture would
    /// actually change: a character holding still costs next to nothing.
    private var lastDrawn: (uniforms: CharacterUniforms, points: [SIMD4<Float>], pipeline: ObjectIdentifier)?

    /// Uniform slots that move things on screen (position, pivot, rotation,
    /// gaze, lids, bounds, the character's own points), in character units or
    /// radians: compared in on-screen pixels. Everything else (colours, glow,
    /// eye shapes) is compared as a plain value.
    private static let geometrySlots: [Bool] = {
        let count = MemoryLayout<CharacterUniforms>.stride / MemoryLayout<Float>.stride
        return (0..<count).map { (20...39).contains($0) || (56...83).contains($0) }
    }()

    /// Glow and rim light (c.x, c.y): soft light, where a 2% step is invisible.
    private static let lightSlots: Set<Int> = [12, 13]

    /// True when two frames would look the same: nothing has moved a third of
    /// a pixel, and no colour or glow changed visibly. Ignores the clock
    /// unless something on screen is driven by it (think dots, Bubble's film).
    /// Slow motion (breathing, reading) then redraws only as often as it
    /// visibly moves, at any frame rate.
    private func looksSame(_ a: CharacterUniforms, _ b: CharacterUniforms, _ pa: [SIMD4<Float>], _ pb: [SIMD4<Float>], pixelsPerUnit: Float) -> Bool {
        let timeMatters = kind == .bubble || b.b.w > 0.001
        let geometry = 0.35/max(pixelsPerUnit, 1), value: Float = 0.006
        let slots = Self.geometrySlots
        let same = withUnsafeBytes(of: a) { ra in
            withUnsafeBytes(of: b) { rb in
                let fa = ra.bindMemory(to: Float.self), fb = rb.bindMemory(to: Float.self)
                for i in 0..<fa.count where i != 6 || timeMatters {     // a.z is the clock
                    let tolerance = i < slots.count && slots[i] ? geometry : (Self.lightSlots.contains(i) ? 0.02 : value)
                    if abs(fa[i] - fb[i]) > tolerance { return false }
                }
                return true
            }
        }
        guard same, pa.count == pb.count else { return false }
        for i in pa.indices where simd_reduce_max(simd_abs(pa[i] - pb[i])) > geometry { return false }
        return true
    }

    func draw(in view: MTKView) {
        let fresh = CharacterRenderer.shared.pipeline(kind: kind, finish: finish)
        if let fresh { lastPipeline = (kind, fresh) }
        guard let pipeline = fresh ?? (lastPipeline?.kind == kind ? lastPipeline?.state : nil) else { return }

        let t = now
        var pose = puppet.pose(now: t, motion: effectiveMotion)
        live(&pose, at: t)
        let pixelsPerPoint = bounds.width > 0 ? drawableSize.width/bounds.width : (window?.backingScaleFactor ?? 2)
        let vp = framing.viewport(sizePt: bounds.size, pixelsPerPoint: pixelsPerPoint, kind: kind, state: state)
        var (uniforms, points) = puppet.uniforms(pose, viewport: vp, finish: finish, tone: tone, time: t, gazeOverride: gazeOverride)
        if !framing.allowsAura { uniforms.c.w = 0 }

        if let last = lastDrawn, last.pipeline == ObjectIdentifier(pipeline),
           looksSame(last.uniforms, uniforms, last.points, points, pixelsPerUnit: vp.scale) {
            return
        }
        guard let queue = CharacterRenderer.shared.queue,
              let pass = currentRenderPassDescriptor,
              let drawable = currentDrawable,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        lastDrawn = (uniforms, points, ObjectIdentifier(pipeline))

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CharacterUniforms>.stride, index: 0)
        points.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}
