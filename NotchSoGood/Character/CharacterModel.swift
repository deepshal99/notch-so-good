import SwiftUI
import simd

/// The four notch characters. Peek is the default.
enum CharacterKind: String, CaseIterable, Identifiable {
    case peek, tail, roost, bubble

    var id: String { rawValue }

    /// Function-constant value in the shader.
    var shaderIndex: Int32 {
        switch self {
        case .peek: return 0
        case .tail: return 1
        case .roost: return 2
        case .bubble: return 3
        }
    }

    var displayName: String {
        switch self {
        case .peek: return "Peek"
        case .tail: return "Tail"
        case .roost: return "Roost"
        case .bubble: return "Bubble"
        }
    }

    var tagline: String {
        switch self {
        case .peek: return "Hangs off the notch. The more it needs you, the further it climbs out."
        case .tail: return "The notch is a cat. Its tail does the talking."
        case .roost: return "Hangs upside down. Spreads its wings when it needs you."
        case .bubble: return "A soap bubble that grows while it waits, and pops when it's done."
        }
    }

    /// Face placement and framing, in character units.
    struct Spec {
        let squashPivotY: Float
        let face: SIMD2<Float>
        let eyeSeparation: Float
        let eyeSize: SIMD2<Float>
        let aura: Float
    }

    /// The finishes that suit this character, best first. Each character has
    /// its own: a soap bubble has films, not ceramics.
    /// The characters offered to people. The others stay in the engine for
    /// later; for now it's Peek.
    static let available: [CharacterKind] = [.peek]

    var finishes: [CharacterFinish] {
        switch self {
        // Six, each tuned for Peek, so every one reads in the notch and on a light page alike.
        case .peek: return [.neon, .obsidian, .porcelain, .gold, .balloon, .gummy]
        case .tail: return [.obsidian, .glass, .chrome, .pearl]
        case .roost: return [.obsidian, .velvet, .anodised, .porcelain]
        case .bubble: return [.glass, .pearl, .obsidian, .chrome]
        }
    }

    /// How many character units fit in the notch's height. Each character gets
    /// as big as its tallest pose allows: Peek is compact, Roost hangs long.
    var notchUnits: Float {
        switch self {
        case .peek: return 2.1
        case .tail: return 2.85
        case .roost: return 3.05
        case .bubble: return 2.7
        }
    }

    var spec: Spec {
        switch self {
        case .peek:   return Spec(squashPivotY: 0.8, face: [0, -0.08], eyeSeparation: 0.30, eyeSize: [0.085, 0.19], aura: 0.10)
        case .tail:   return Spec(squashPivotY: 0, face: [-0.42, -0.40], eyeSeparation: 0.3, eyeSize: [0.105, 0.23], aura: 0.10)
        case .roost:  return Spec(squashPivotY: 0.8, face: [0, -0.36], eyeSeparation: 0.26, eyeSize: [0.075, 0.16], aura: 0.10)
        case .bubble: return Spec(squashPivotY: 0, face: [0, -0.05], eyeSeparation: 0.24, eyeSize: [0.075, 0.165], aura: 0.03)
        }
    }
}

/// What the character is expressing. One colour language everywhere.
enum CharacterState: String, CaseIterable {
    case idle, work, think, need, done, warn, error

    var accentHex: String {
        switch self {
        case .idle:  return "8E8E93"
        case .work:  return "6FB6FF"
        case .think: return "B79CFF"
        case .need:  return "FFA54D"
        case .done:  return "5BE49B"
        case .warn:  return "FFD45C"
        case .error: return "FF6B61"
        }
    }

    var accent: SIMD3<Float> { SIMD3<Float>(hex: accentHex) }
    var color: Color { Color(hex: accentHex) }

    var label: String {
        switch self {
        case .idle: return "idle"
        case .work: return "working"
        case .think: return "thinking"
        case .need: return "needs you"
        case .done: return "done"
        case .warn: return "heads-up"
        case .error: return "error"
        }
    }
}

/// Surface materials. A personal setting; the state colour always shows through as rim light.
enum CharacterFinish: String, CaseIterable, Identifiable {
    // Order is the shader's FINISH index: append new finishes at the end.
    case obsidian, soft, porcelain, clay, glass, chrome, anodised, pearl, velvet
    case gold, holo, neon, gummy, frosted, balloon

    var id: String { rawValue }

    var shaderIndex: Int32 {
        Int32(Self.allCases.firstIndex(of: self) ?? 0)
    }

    /// What the finish is called on a given character (a bubble's are films).
    func displayName(for kind: CharacterKind) -> String {
        guard kind == .bubble else { return displayName }
        switch self {
        case .glass: return "Soap"
        case .pearl: return "Pearl"
        case .obsidian: return "Smoke"
        case .chrome: return "Mercury"
        default: return displayName
        }
    }

    /// The swatch, as it looks on a given character.
    func swatch(for kind: CharacterKind) -> AnyShapeStyle {
        guard kind == .bubble else { return swatch }
        switch self {
        case .glass:
            return AnyShapeStyle(AngularGradient(colors: [Color(hex: "BFE3FF").opacity(0.55), Color(hex: "F5C6FF").opacity(0.45),
                                                          Color(hex: "C9FFE4").opacity(0.5), Color(hex: "BFE3FF").opacity(0.55)], center: .center))
        case .obsidian:
            return AnyShapeStyle(RadialGradient(colors: [Color(hex: "6A6E78"), Color(hex: "1C1D22")], center: .init(x: 0.35, y: 0.3), startRadius: 0, endRadius: 14))
        default: return swatch
        }
    }

    var displayName: String {
        switch self {
        case .obsidian: return "Obsidian"
        case .soft: return "Soft-touch"
        case .porcelain: return "Porcelain"
        case .clay: return "Clay"
        case .glass: return "Glass"
        case .chrome: return "Chrome"
        case .anodised: return "Anodised"
        case .pearl: return "Pearl"
        case .velvet: return "Velvet"
        case .gold: return "Gold"
        case .holo: return "Holo"
        case .neon: return "Neon"
        case .gummy: return "Gummy"
        case .frosted: return "Frosted"
        case .balloon: return "Balloon"
        }
    }

    var base: SIMD3<Float> {
        switch self {
        case .obsidian: return [0.02, 0.02, 0.025]
        case .soft: return [0.17, 0.175, 0.19]
        case .porcelain: return [0.92, 0.91, 0.89]
        case .clay: return [0.80, 0.44, 0.31]
        case .glass: return [0.62, 0.72, 0.92]
        case .chrome: return [0.92, 0.92, 0.95]
        case .anodised: return [0.24, 0.27, 0.34]
        case .pearl: return [0.92, 0.92, 0.92]
        case .velvet: return [0.42, 0.29, 0.60]
        case .gold: return [1.0, 0.79, 0.42]
        case .holo: return [0.55, 0.56, 0.62]
        case .neon: return [0.03, 0.03, 0.04]
        case .gummy: return [0.92, 0.05, 0.14]
        case .frosted: return [0.86, 0.9, 0.97]
        case .balloon: return [1.0, 0.16, 0.52]
        }
    }

    /// Eyes glow white on dark bodies and go dark on light ones.
    var eyeColor: SIMD3<Float> {
        switch self {
        case .chrome: return [0.04, 0.04, 0.05]
        case .glass: return [0.98, 0.98, 1.0]
        default: return Self.eyeColor(on: base)
        }
    }

    /// Eyes glow white on a dark body and go dark on a light one.
    static func eyeColor(on b: SIMD3<Float>) -> SIMD3<Float> {
        let lum = b.x*0.299 + b.y*0.587 + b.z*0.114
        return lum < 0.42 ? [0.97, 0.97, 0.98] : [0.05, 0.05, 0.06]
    }

    /// The colours this finish comes in, first one the default. Empty when the
    /// finish takes its colour from elsewhere (Neon glows in the state's colour).
    var tones: [CharacterTone] {
        switch self {
        case .obsidian: return [
            CharacterTone(id: "black", name: "Black", base: [0.02, 0.02, 0.025]),
            CharacterTone(id: "midnight", name: "Midnight", base: [0.012, 0.03, 0.085]),
            CharacterTone(id: "plum", name: "Plum", base: [0.055, 0.016, 0.06]),
            CharacterTone(id: "forest", name: "Forest", base: [0.01, 0.045, 0.03]),
        ]
        case .porcelain: return [
            CharacterTone(id: "white", name: "White", base: [0.92, 0.91, 0.89]),
            CharacterTone(id: "sage", name: "Sage", base: [0.72, 0.8, 0.72]),
            CharacterTone(id: "blush", name: "Blush", base: [0.95, 0.8, 0.78]),
            CharacterTone(id: "sky", name: "Sky", base: [0.76, 0.84, 0.93]),
        ]
        case .gold: return [
            CharacterTone(id: "gold", name: "Gold", base: [1.0, 0.79, 0.42]),
            CharacterTone(id: "rose", name: "Rose", base: [1.0, 0.68, 0.58]),
            CharacterTone(id: "white", name: "White gold", base: [0.93, 0.9, 0.84]),
        ]
        case .balloon: return [
            CharacterTone(id: "pink", name: "Hot pink", base: [1.0, 0.16, 0.52]),
            CharacterTone(id: "sky", name: "Sky", base: [0.26, 0.58, 1.0]),
            CharacterTone(id: "lemon", name: "Lemon", base: [1.0, 0.78, 0.2]),
            CharacterTone(id: "lilac", name: "Lilac", base: [0.6, 0.38, 1.0]),
        ]
        case .gummy: return [
            CharacterTone(id: "cherry", name: "Cherry", base: [0.92, 0.05, 0.14]),
            CharacterTone(id: "lime", name: "Lime", base: [0.38, 0.82, 0.06]),
            CharacterTone(id: "tangerine", name: "Tangerine", base: [1.0, 0.42, 0.02]),
            CharacterTone(id: "grape", name: "Grape", base: [0.42, 0.1, 0.7]),
        ]
        default: return []
        }
    }

    /// Swatch for the settings picker.
    var swatch: AnyShapeStyle {
        switch self {
        case .obsidian: return AnyShapeStyle(RadialGradient(colors: [Color(hex: "555555"), .black], center: .init(x: 0.35, y: 0.3), startRadius: 0, endRadius: 14))
        case .soft: return AnyShapeStyle(Color(hex: "3A3B41"))
        case .porcelain: return AnyShapeStyle(RadialGradient(colors: [.white, Color(hex: "D9D7D2")], center: .init(x: 0.35, y: 0.3), startRadius: 0, endRadius: 14))
        case .clay: return AnyShapeStyle(Color(hex: "C9714F"))
        case .glass: return AnyShapeStyle(LinearGradient(colors: [Color(hex: "A0BEFF").opacity(0.9), Color(hex: "3C5078").opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing))
        case .chrome: return AnyShapeStyle(LinearGradient(colors: [.white, Color(hex: "7A7D85"), Color(hex: "F2F2F2"), Color(hex: "55585F")], startPoint: .topLeading, endPoint: .bottomTrailing))
        case .anodised: return AnyShapeStyle(LinearGradient(colors: [Color(hex: "566074"), Color(hex: "2B313D")], startPoint: .topLeading, endPoint: .bottomTrailing))
        case .pearl: return AnyShapeStyle(AngularGradient(colors: [Color(hex: "F6E7F2"), Color(hex: "E2F1F6"), Color(hex: "EEF6E2"), Color(hex: "F6EFE2"), Color(hex: "F6E7F2")], center: .center))
        case .velvet: return AnyShapeStyle(RadialGradient(colors: [Color(hex: "9A78C4"), Color(hex: "4E3570")], center: .init(x: 0.35, y: 0.3), startRadius: 0, endRadius: 14))
        case .gold: return AnyShapeStyle(LinearGradient(colors: [Color(hex: "FFF1C4"), Color(hex: "E7B04A"), Color(hex: "FFE08A"), Color(hex: "9A6A1C")], startPoint: .topLeading, endPoint: .bottomTrailing))
        case .holo: return AnyShapeStyle(AngularGradient(colors: [Color(hex: "9FE7FF"), Color(hex: "C7A6FF"), Color(hex: "FFB3E0"), Color(hex: "FFE3A3"), Color(hex: "A6FFD4"), Color(hex: "9FE7FF")], center: .center))
        case .neon: return AnyShapeStyle(RadialGradient(colors: [Color(hex: "101014"), Color(hex: "101014"), Color(hex: "6FB6FF")], center: .center, startRadius: 0, endRadius: 13))
        case .gummy: return AnyShapeStyle(RadialGradient(colors: [Color(hex: "FF5A6E"), Color(hex: "EB0D24"), Color(hex: "8A0414")], center: .init(x: 0.4, y: 0.35), startRadius: 0, endRadius: 14))
        case .frosted: return AnyShapeStyle(LinearGradient(colors: [Color.white.opacity(0.9), Color(hex: "C9D6EC").opacity(0.75)], startPoint: .topLeading, endPoint: .bottomTrailing))
        case .balloon: return AnyShapeStyle(RadialGradient(colors: [Color(hex: "FF7AB4"), Color(hex: "FF2985"), Color(hex: "B0105A")], center: .init(x: 0.36, y: 0.3), startRadius: 0, endRadius: 15))
        }
    }
}

/// One colour of a finish: the same shader with a different body. The eyes
/// follow the body (light on dark, dark on light).
struct CharacterTone: Identifiable, Hashable {
    let id: String
    let name: String
    let base: SIMD3<Float>

    var eyeColor: SIMD3<Float> { CharacterFinish.eyeColor(on: base) }

    /// The swatch: a glossy sphere of the body colour.
    var swatch: AnyShapeStyle {
        let c = Color(.sRGB, red: Double(base.x), green: Double(base.y), blue: Double(base.z))
        let lum = Double(base.x*0.299 + base.y*0.587 + base.z*0.114)
        let hi = Color.white.opacity(lum < 0.2 ? 0.28 : 0.55)
        return AnyShapeStyle(RadialGradient(colors: [hi, c, c.opacity(0.85)], center: .init(x: 0.35, y: 0.3), startRadius: 0, endRadius: 15))
    }
}

/// How the character itself moves. The island always moves with one clean overshoot.
enum CharacterMotion: String, CaseIterable, Identifiable {
    case calm, springy, gooey

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .calm: return "Calm"
        case .springy: return "Springy"
        case .gooey: return "Gooey"
        }
    }

    var note: String {
        switch self {
        case .calm: return "No overshoot, no jiggle."
        case .springy: return "One clean overshoot on every change."
        case .gooey: return "A little blob: it sags, stretches and jiggles."
        }
    }

    /// `omega`/`zeta`: the spring a state change settles on. `amp`/`speed`: how big and how
    /// fast the choreography plays. `soft`, `jiggle`, `jiggleDamping`: Peek's soft body (how
    /// far its belly trails, and the spring it jiggles on). `sag`: how much it stretches the
    /// lower it hangs. `wobble`/`goo`: the simpler squash the other characters use.
    struct Params {
        let omega: Float, zeta: Float, amp: Float, speed: Float, wobble: Float, goo: Float, sag: Float, filmDamping: Float
        let soft: Float, jiggle: Float, jiggleDamping: Float
    }

    var params: Params {
        switch self {
        case .calm:    return Params(omega: 13, zeta: 1.0, amp: 0.55, speed: 0.8, wobble: 0, goo: 0, sag: 0, filmDamping: 0.35,
                                     soft: 0, jiggle: 20, jiggleDamping: 1)
        case .springy: return Params(omega: 15, zeta: 0.5, amp: 1.0, speed: 1.0, wobble: 0.06, goo: 0.025, sag: 0.4, filmDamping: 0.12,
                                     soft: 0.4, jiggle: 24, jiggleDamping: 0.42)
        case .gooey:   return Params(omega: 11, zeta: 0.45, amp: 1.3, speed: 0.92, wobble: 0.17, goo: 0.07, sag: 1, filmDamping: 0.07,
                                     soft: 1, jiggle: 19, jiggleDamping: 0.22)
        }
    }
}

extension SIMD3 where Scalar == Float {
    init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&v)
        self.init(Float((v >> 16) & 0xFF)/255, Float((v >> 8) & 0xFF)/255, Float(v & 0xFF)/255)
    }
}
