import Foundation

/// Metal source for the notch characters (Peek, Tail, Roost, Bubble).
///
/// Every character is a signed-distance field, raymarched per pixel and shaded with
/// one of nine finishes. `KIND` and `FINISH` are function constants, so each
/// (character, finish) pair compiles into its own lean pipeline with every other
/// branch stripped out.
///
/// It's compiled from source at runtime rather than by the build, because
/// `swift build` (which ships this app) doesn't compile `.metal` files.
///
/// Coordinates: x right, y up, z toward the viewer, in "character units" (a body
/// is about 2 units tall). `topY` is the notch edge; anything above it is hidden.
enum CharacterShaderSource {
    static let metal = #"""
#include <metal_stdlib>
using namespace metal;

constant int KIND   [[function_constant(0)]];   // 0 Peek · 1 Tail · 2 Roost · 3 Bubble
constant int FINISH [[function_constant(1)]];   // see CharacterFinish

struct Uniforms {
    float4 resCenter;   // drawable size (px), centre of the character's origin (px, top-left origin)
    float4 a;           // scale (px per unit), topY, time, squash
    float4 b;           // squash pivot y, eye separation, blink, think
    float4 c;           // glow, rim, dark, aura
    float4 d;           // eye dot weight, flat (debug: silhouette white, eyes black, unshaded)
    float4 pos, pivot, rot;          // rot = roll, yaw, pitch
    float4 gazeEye;     // gaze.xy, eye size.xy
    float4 lidFace;     // lid amount + angle, face centre.xy
    float4 eyeA;        // eye shape weights: pill, happy arc, X, closed dash
    float4 base, eyeCol, accent, bound;
    float4 P0, P1;      // per-character parameters
    float4 V0, V1, V2, V3;           // per-character points
};

struct Ctx {
    constant Uniforms* u;
    constant float4* T;  // Tail: chain points (xyz, radius) · Bubble: droplets
    float mat;           // 0 body with a face · 1 no face · 3 soap drop (face) · 4 burst rim
    float rim;
    float edge;          // how near the ray passed the outline, in pixels (0: on a grazing rim)
};

#define U        (*(c.u))
#define uScale   U.a.x
#define uTopY    U.a.y
#define uTime    U.a.z
#define uSquash  U.a.w
#define uSqY     U.b.x
#define uEyeSep  U.b.y
#define uBlink   U.b.z
#define uThink   U.b.w
#define uGlow    U.c.x
#define uRimK    U.c.y
#define uDark    U.c.z
#define uAura    U.c.w
#define uEyeDot  U.d.x
#define uPos     U.pos.xyz
#define uPivot   U.pivot.xyz
#define uRot     U.rot.xyz
#define uGaze    U.gazeEye.xy
#define uEyeSize U.gazeEye.zw
#define uLid     U.lidFace.xy
#define uFace    U.lidFace.zw
#define uEyeA    U.eyeA
#define uBase    U.base.xyz
#define uEyeCol  U.eyeCol.xyz
#define uAccent  U.accent.xyz
#define uBound   U.bound
#define uP(i)    ((i) < 4 ? U.P0[(i)] : U.P1[(i) - 4])
#define uT(i)    (c.T[(i)])

static float3 uV(thread Ctx& c, int i) { return (i == 0 ? U.V0 : i == 1 ? U.V1 : i == 2 ? U.V2 : U.V3).xyz; }

static float2x2 rot2(float a) { float co = cos(a), s = sin(a); return float2x2(float2(co, -s), float2(s, co)); }
static float3 mix3(float3 a, float3 b, float t) { return a + (b - a)*t; }
static float smin(float a, float b, float k) { float h = clamp(0.5 + 0.5*(b - a)/k, 0.0, 1.0); return mix(b, a, h) - k*h*(1.0 - h); }
static float smax(float a, float b, float k) { return -smin(-a, -b, k); }
static float sdRoundBox(float3 p, float3 b, float r) { float3 q = abs(p) - b + r; return length(max(q, float3(0.0))) + min(max(q.x, max(q.y, q.z)), 0.0) - r; }
static float sdEll(float3 p, float3 r) { float k0 = length(p/r), k1 = length(p/(r*r)); return k0*(k0 - 1.0)/k1; }
static float sdCap(float3 p, float3 a, float3 b, float r) { float3 pa = p - a, ba = b - a; float h = clamp(dot(pa, ba)/dot(ba, ba), 0.0, 1.0); return length(pa - ba*h) - r; }
static float sdTaper(float3 p, float3 a, float3 b, float ra, float rb) { float3 pa = p - a, ba = b - a; float h = clamp(dot(pa, ba)/max(dot(ba, ba), 1e-6), 0.0, 1.0); return length(pa - ba*h) - mix(ra, rb, h); }

static float3 rotV(thread Ctx& c, float3 v) {
    v.xy = rot2(-uRot.x)*v.xy; v.xz = rot2(uRot.y)*v.xz; v.yz = rot2(uRot.z)*v.yz; return v;
}
static float3 toObj(thread Ctx& c, float3 p) {
    p -= uPivot; p.xy = rot2(-uRot.x)*p.xy; p += uPivot;
    p -= uPos;
    p.y = (p.y - uSqY)/uSquash + uSqY; p.xz *= sqrt(uSquash);
    p.xz = rot2(uRot.y)*p.xz; p.yz = rot2(uRot.z)*p.yz;
    return p;
}

// ---------------------------------------------------------------- characters
// Peek: a soft squircle hanging off the notch edge by two stretchy arms.
// uP: belly lag, sunk weight, arm radius (left, right), arm bow (left, right), paw pad (left, right)
//
// The body is a blob, not a box. Its weight sits low (a little wider at the bottom, narrower
// at the shoulders), and its belly trails the rest when it moves: a sideways shear that grows
// toward the bottom. Both are warps of the space the squircle is measured in.
static float3 peekWarp(thread Ctx& c, float3 q) {
    float low = 0.8 - q.y;
    q.x -= uP(0)*low*low*0.59;
    q.xz *= 1.0 + uP(1)*(q.y - 0.3);
    return q;
}
// An arm is a strand of the same goo: thickest where it flows out of the shoulder, thinnest in
// the middle, bowed sideways when slack or trailing. a: paw, b: shoulder.
static float peekArm(float3 p, float3 a, float3 b, float bow, float r) {
    float3 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba)/max(dot(ba, ba), 1e-5), 0.0, 1.0);
    float3 d = pa - ba*h; d.x -= bow*4.0*h*(1.0 - h);
    float g = 1.0 - h;
    return length(d) - (r + 0.055*h*h*h*h + 0.04*g*g*g);
}
// A paw holding the notch spreads into a pad against it; let go, it rounds off.
static float peekPaw(float3 p, float pad) {
    return sdEll(p, mix(float3(0.15, 0.13, 0.15), float3(0.235, 0.105, 0.2), pad));
}
static float peek(thread Ctx& c, float3 q, float3 p) {
    // Balloon is a touch softer at the corners, as if inflated; still Peek's shape
    float b = sdRoundBox(peekWarp(c, q), float3(0.92, 0.80, 0.64), FINISH == 14 ? 0.66 : 0.60);
    // Most of the body hangs below its arms. Down there the arms can't be nearer than the gap
    // up to their lowest point, so that gap stands in for them: same surface, half the work.
    float clear = min(min(uV(c, 0).y, uV(c, 1).y), min(uV(c, 2).y, uV(c, 3).y)) - 0.27 - p.y;
    if (clear > 0.4) return min(b, clear);
    float l = smin(peekPaw(p - uV(c, 0), uP(6)), peekArm(p, uV(c, 0), uV(c, 2), uP(4), uP(2)), 0.06);
    float r = smin(peekPaw(p - uV(c, 1), uP(7)), peekArm(p, uV(c, 1), uV(c, 3), uP(5), uP(3)), 0.06);
    return smin(b, min(l, r), 0.13);
}
// Tail: the notch is a cat; the tail is a tapered chain.
static float tail(thread Ctx& c, float3 p) {
    float d = 1e9;
    for (int i = 0; i < 15; i++) { float4 a = uT(i), b = uT(i + 1); d = min(d, sdTaper(p, a.xyz, b.xyz, a.w, b.w)); }
    float fl = uP(0);
    if (fl > 0.01) d -= fl*0.04*(0.5 + 0.5*sin(p.x*38.0)*sin(p.y*43.0 + 1.0)*sin(p.z*41.0 + 2.0));   // bristles
    return d;
}
// Roost: hangs upside down by its feet, wraps itself in scalloped wings.
static float wing(thread Ctx& c, float3 q, float sx) {
    float3 l = q - float3(sx*0.50, 0.26, 0.02); l.x *= sx;
    l.xz = rot2(uP(1)*1.3)*l.xz;
    l.xy = rot2(mix(-1.3, 0.3, uP(0)) + uP(2))*l.xy;
    float w = sdEll(l - float3(0.46, 0.0, 0.0), float3(0.50, 0.31, 0.045));
    w = smax(w, -(length(l.xy - float2(0.27, -0.37)) - 0.13), 0.03);
    w = smax(w, -(length(l.xy - float2(0.64, -0.32)) - 0.12), 0.03);
    return w;
}
static float roost(thread Ctx& c, float3 q, float3 p) {
    float b = smin(sdEll(q - float3(0.0, -0.12, 0.0), float3(0.70, 0.80, 0.62)), sdEll(q - float3(0.0, 0.52, 0.0), float3(0.38, 0.36, 0.34)), 0.3);
    float2 dl = normalize(float2(-(0.9 + uP(3)*0.7), -1.0)), dr = normalize(float2(0.9 + uP(3)*0.7, -1.0));
    float3 al = float3(-0.40, -0.62, 0.0), ar = float3(0.40, -0.62, 0.0);
    float3 sq = float3(1.0, 1.0, 2.6);
    float ears = min(sdTaper(q*sq, al*sq, (al + float3(dl*0.58, 0.0))*sq, 0.26, 0.03),
                     sdTaper(q*sq, ar*sq, (ar + float3(dr*0.58, 0.0))*sq, 0.26, 0.03))/2.6;
    b = smin(b, ears, 0.1);
    float legs = min(sdTaper(p, uV(c, 2), uV(c, 0), 0.085, 0.07), sdTaper(p, uV(c, 3), uV(c, 1), 0.085, 0.07));
    float feet = min(sdEll(p - uV(c, 0), float3(0.13, 0.07, 0.12)), sdEll(p - uV(c, 1), float3(0.13, 0.07, 0.12)));
    b = smin(b, min(legs, feet), 0.1);
    float wg = min(wing(c, q, -1.0), wing(c, q, 1.0));
    if (wg < b) c.mat = 1.0;
    return smin(b, wg, 0.04);
}
// Bubble: a thin soap film around a sphere that rings in its first vibration modes,
// hangs from the notch on a film neck, and pops by tearing open from one point.
// uP: radius, mode l2, mode l2 sideways, mode l3, neck, burst angle, film thinning, soap drop
static float bubble(thread Ctx& c, float3 q, float3 p) {
    float r = max(uP(0), 0.02), d = 1e9;
    float3 n = q/max(length(q), 1e-4);
    float R = r*(1.0 + uP(1)*0.5*(3.0*n.y*n.y - 1.0) + uP(2)*(n.x*n.x - n.z*n.z) + uP(3)*0.5*(5.0*n.y*n.y*n.y - 3.0*n.y));
    float s = length(q) - R;
    if (uP(4) > 0.01) s = smin(s, sdCap(p, float3(0.0, uTopY + 0.2, 0.0), uPos + float3(0.0, r*0.8, 0.0), 0.13*uP(4)), 0.18*uP(4));
    float shell = abs(s) - 0.011;
    c.rim = 1e9;
    if (uP(5) > 0.001) {
        float ang = acos(clamp(dot(n, normalize(uV(c, 0))), -1.0, 1.0));
        shell = max(shell, (uP(5) - ang)*R);
        c.rim = length(float2(s, (ang - uP(5))*R)) - 0.02;
        shell = min(shell, c.rim);
    }
    if (r > 0.03 && uP(5) < 3.13) d = shell;
    if (uP(7) > 0.01) {
        float k = uP(7);
        float drop = smin(sdEll(p - float3(0.0, uTopY - 0.36*k, 0.0), float3(0.25, 0.3, 0.25)*k),
                          sdCap(p, float3(0.0, uTopY + 0.1, 0.0), float3(0.0, uTopY - 0.2*k, 0.0), 0.05*k), 0.16);
        if (drop < d) c.mat = 3.0;
        d = min(d, drop);
    }
    if (c.rim < d + 0.001) c.mat = 4.0;
    for (int i = 0; i < 24; i++) {
        float4 dr = uT(i);
        if (dr.w > 0.003) { float dd = length(p - dr.xyz) - dr.w; if (dd < d) c.mat = 1.0; d = min(d, dd); }
    }
    return d;
}
static float map(thread Ctx& c, float3 p) {
    c.mat = 0.0;
    float3 q = toObj(c, p);
    float d;
    if (KIND == 0) return peek(c, q, p)*(0.82/(1.0 + 0.5*abs(uP(0))));   // the shear stretches distances: step shorter the more it bends
    else if (KIND == 1) { d = tail(c, p); c.mat = 1.0; }
    else if (KIND == 2) d = roost(c, q, p);
    else d = bubble(c, q, p);
    return d*0.82;
}
static float3 nrm(thread Ctx& c, float3 p) {
    float2 k = float2(1.0, -1.0)*0.0015;
    return normalize(k.xyy*map(c, p + k.xyy) + k.yyx*map(c, p + k.yyx) + k.yxy*map(c, p + k.yxy) + k.xxx*map(c, p + k.xxx));
}
static float ao(thread Ctx& c, float3 p, float3 n) {
    float a = 0.0, s = 1.0;
    for (int i = 1; i < 5; i++) { float h = 0.06*float(i); a += (h - map(c, p + n*h))*s; s *= 0.6; }
    return clamp(1.0 - a*2.2, 0.0, 1.0);
}

// ---------------------------------------------------------------- face
static float sdSeg(float2 p, float2 a, float2 b) { float2 pa = p - a, ba = b - a; float h = clamp(dot(pa, ba)/dot(ba, ba), 0.0, 1.0); return length(pa - ba*h); }
static float eyeShape(thread Ctx& c, float2 d, float side) {
    float w = uEyeSize.x, h = uEyeSize.y;
    // a blink shuts the eye, whatever its shape, to a short flat line: squashed down, a little wider
    float shut = 1.0 - 0.86*uBlink;
    d = float2(d.x/(1.0 + 0.3*uBlink), d.y/shut);
    float dp = sdSeg(d, float2(0.0, -h + w), float2(0.0, h - w)) - w;
    float2 cc = float2(0.0, -h*0.50); float R = h*0.80;
    float da = abs(length(d - cc) - R) - w*0.72; da = smax(da, (cc.y + R*0.15) - d.y, 0.02);
    float k = h*0.52;
    float dx = min(sdSeg(d, float2(-k, -k), float2(k, k)), sdSeg(d, float2(-k, k), float2(k, -k))) - w*0.62;
    float dd = sdSeg(d, float2(-h*0.52, -h*0.12), float2(h*0.52, -h*0.12)) - w*0.55;
    float dt = length(d) - w*1.35;
    float ws = uEyeA.x + uEyeA.y + uEyeA.z + uEyeA.w + uEyeDot + 1e-4;
    float e = (uEyeA.x*dp + uEyeA.y*da + uEyeA.z*dx + uEyeA.w*dd + uEyeDot*dt)/ws;
    if (uLid.x > 0.001) {
        float2 nl = float2(-side*sin(uLid.y), cos(uLid.y));
        e = max(e, dot(d - float2(0.0, h - 2.0*h*uLid.x), nl));
    }
    return e*shut;
}
// thinking: the two eyes fold into a three-dot "typing" indicator that pulses in a wave
static float thinkDots(thread Ctx& c, float2 fc) {
    float d = 1e9;
    for (int i = 0; i < 3; i++) {
        float fi = float(i);
        float ph = fract(uTime*0.8 - fi*0.16);
        float pulse = ph < 0.5 ? 0.5 - 0.5*cos(ph*12.566) : 0.0;
        float2 cc = float2((fi - 1.0)*uEyeSep*0.95, uEyeSize.y*0.25*pulse);
        d = min(d, length(fc - cc) - uEyeSize.x*(1.05 + 0.5*pulse));
    }
    return d;
}
static float eyes(thread Ctx& c, float2 fc) {
    float e = min(eyeShape(c, fc - float2(-uEyeSep, 0.0), 1.0), eyeShape(c, (fc - float2(uEyeSep, 0.0))*float2(-1.0, 1.0), -1.0));
    if (uThink > 0.001) e = mix(e, thinkDots(c, fc), clamp(uThink, 0.0, 1.0));
    return e;
}
// glow around the character, plus Tail's eyes glowing in the dark of the notch
static float4 bgLayer(thread Ctx& c, float2 xy, float minD) {
    float3 aura = uAccent*uGlow*uAura*exp(-max(minD, 0.0)*3.2);
    float4 o = float4(aura, max(aura.r, max(aura.g, aura.b)));
    if (KIND == 1) {
        float e = eyes(c, xy - (uFace + uGaze)), px = 1.0/uScale;
        float m = smoothstep(px, -px, e);
        float halo = exp(-max(e, 0.0)*16.0)*0.4*(0.3 + uGlow);
        float3 ec = mix3(uEyeCol, uAccent, 0.22);
        float3 col = ec*m + mix3(float3(1.0), uAccent, 0.75)*halo*(1.0 - m);
        float a = max(m, halo);
        o = float4(col + o.rgb*(1.0 - a), a + o.a*(1.0 - a));
    }
    return o;
}

// ---------------------------------------------------------------- shading
// The studio the characters are lit in: a big softbox up and to the left (the key), a tall
// strip light to the right, a dim overhead, a faint sky and a floor that falls away to black.
// A softbox is a rectangle of light seen in a reflection: `d` points at it, `size` is its half
// width and height (as tangents), `soft` blurs its edge (a rougher surface, a softer window).
static float softbox(float3 r, float3 d, float2 size, float soft) {
    float3 ax = normalize(cross(float3(0.0, 1.0, 0.0), d)), ay = cross(d, ax);
    float k = dot(r, d);
    float2 uv = abs(float2(dot(r, ax), dot(r, ay)))/max(k, 0.05);
    float2 e = 1.0 - smoothstep(size - soft, size + soft, uv);
    return e.x*e.y*step(0.0, k);
}
constant float3 kKeyLight = float3(-0.5025, 0.7035, 0.5025), kStripLight = float3(0.7999, 0.3000, 0.5199), kTopLight = float3(0.0, 0.9701, 0.2425);
static float3 envMap(thread Ctx& c, float3 r, float rough) {
    float soft = 0.17 + rough*0.9;
    float s1 = softbox(r, kKeyLight, float2(0.34, 0.24), soft);
    float s2 = softbox(r, kStripLight, float2(0.09, 0.36), soft)*0.5;
    float st = softbox(r, kTopLight, float2(0.5, 0.13), soft)*0.35;
    float sky = smoothstep(-0.2, 1.0, r.y)*0.10;
    float hor = smoothstep(-0.35, 0.1, r.y)*smoothstep(0.6, 0.0, r.y)*0.08;     // the horizon is a soft glow, never a line
    float3 col = float3(s1*0.95 + s2 + st + sky + hor);
    col += uAccent*uGlow*smoothstep(0.1, 1.0, dot(r, normalize(float3(0.0, -0.75, 0.6))))*0.45;
    return col;
}
static float3 film(float x) { return 0.5 + 0.5*cos(6.2832*(x + float3(0.0, 0.33, 0.67))); }

struct VOut { float4 position [[position]]; };

vertex VOut characterVertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o; o.position = float4(p*2.0 - 1.0, 0.0, 1.0); return o;
}

// One sample of the character at a point on the image plane (character units).
static float4 shade(thread Ctx& c, float2 xy) {
    c.mat = 0.0; c.rim = 1e9; c.edge = 1e9;
    float D = 9.0;
    float3 ro = float3(0.0, 0.0, D), rd = normalize(float3(xy, -D));
    float3 oc = ro - uBound.xyz; float bb = dot(oc, rd), disc = bb*bb - (dot(oc, oc) - uBound.w*uBound.w);
    if (disc < 0.0) return bgLayer(c, xy, 1e9);                // the ray misses the character entirely
    float sq = sqrt(disc), t = max(-bb - sq, 0.0), tEnd = -bb + sq, d = 1e9, minD = 1e9; bool hit = false;
    for (int i = 0; i < 120; i++) {
        float3 p = ro + rd*t; d = map(c, p); minD = min(minD, d);
        if (d < max(0.0007, 0.15/uScale)) { hit = true; break; }   // within a sliver of a pixel
        t += d; if (t > tEnd) break;
    }
    float4 bgl = bgLayer(c, xy, minD);
    // Supersampling handles the silhouette; this only softens the last half pixel.
    float pix = 1.0/uScale;
    float cov = hit ? 1.0 : 1.0 - smoothstep(0.0, pix*0.6, minD);
    if (!hit) c.edge = minD*uScale;
    if (cov < 0.01) return bgl;
    float3 p = ro + rd*t, V = -rd;
    if (p.y > uTopY) return bgl;                                 // tucked behind the notch
    map(c, p); float mat = c.mat;
    float3 n = nrm(c, p);
    float3 q = toObj(c, p), nO = rotV(c, n);
    if (KIND == 0) q = peekWarp(c, q);                           // the face rides the soft body
    float3 L = normalize(float3(-0.55, 0.8, 0.65));
    float ndl = dot(n, L), dif = max(ndl, 0.0), wrap = max((ndl + 0.6)/1.6, 0.0);
    float ndv = max(dot(n, V), 0.0), f1 = 1.0 - ndv, fres = f1*f1*f1, fres5 = fres*f1*f1;
    if (ndv < 0.45) c.edge = 0.0;                                // the bright rim, a pixel or two wide
    float3 R = reflect(rd, n), H = normalize(L + V);
    float nh = max(dot(n, H), 0.0);
    // (black glass and neon show no occlusion: their bodies are near black to begin with)
    float occ = (KIND <= 2 && !(KIND == 0 && (FINISH == 0 || FINISH == 11))) ? ao(c, p, n) : 1.0;
    float3 base = uBase*(1.0 - 0.6*uDark);
    float3 col;
    if (FINISH == 0) {          // obsidian: black glass, with a cool edge light so it reads on a black notch
        // A tinted obsidian (midnight, plum, forest) reads as coloured glass: its body is a touch
        // brighter and its reflections take a whisper of the hue. Black stays exactly black glass.
        float hi = max(base.r, max(base.g, base.b)), sat = smoothstep(0.004, 0.03, hi - min(base.r, min(base.g, base.b)));
        float3 tint = mix3(float3(1.0), base/max(hi, 1e-3), 0.5*sat);
        // The studio is close by, not at infinity: the reflection shifts with where on the body
        // the ray lands, so the flat front carries a slow gradient (lighter above) and reads as a volume.
        float3 Rl = normalize(R + (p - uPos)*0.45);
        col = base*(0.2 + 0.8*dif)*mix(1.0, 1.6, sat) + envMap(c, Rl, 0.0)*(mix(0.1, 1.0, fres) + 0.26)*tint + pow(nh, 160.0)*1.0;
    } else if (FINISH == 1) {   // soft-touch rubber
        col = base*(0.16 + 0.95*wrap)*occ + float3(pow(nh, 10.0)*0.10) + envMap(c, R, 0.35)*fres*0.25;
    } else if (FINISH == 2) {   // porcelain
        col = base*(0.22 + 0.80*wrap)*occ + envMap(c, R, 0.0)*(0.07 + 0.6*fres5)*0.9 + pow(nh, 200.0)*0.8;
        col += (float3(0.05, 0.03, 0.02) + base*base*0.06)*pow(1.0 - dif, 2.0);
    } else if (FINISH == 3) {   // matte clay
        float grain = fract(sin(dot(floor(q.xy*140.0), float2(12.9898, 78.233)))*43758.5)*0.05;
        col = base*(0.14 + 0.95*wrap)*occ*(0.97 + grain) + base*float3(0.25, 0.08, 0.04)*pow(1.0 - ndv, 2.0)*0.6 + float3(pow(nh, 8.0)*0.04);
    } else if (FINISH == 4) {   // smoked glass, lit from inside
        float3 inside = base*0.10 + uAccent*uGlow*pow(ndv, 2.2)*0.85 + envMap(c, refract(rd, n, 0.7), 0.2)*0.25*base;
        col = mix3(inside, envMap(c, R, 0.0), 0.06 + 0.9*fres5) + pow(nh, 240.0)*1.2;
    } else if (FINISH == 5) {   // chrome: a mirror in a dark studio
        // Contrast is what reads as metal: a bright sky with softboxes, a crisp
        // horizon (a lit line over a dark band), and a near-black floor. Nothing
        // lifts the whole body to grey. The state colour is a light reflected
        // low on the body, not paint.
        // A studio close by, not at infinity: the lookup shifts with where on the
        // body the ray lands, so even flat faces carry a gradient instead of one
        // flat reflected colour.
        float3 Rl = normalize(R + (p - uPos)*1.1);
        float y = Rl.y + 0.62;                      // horizon low, so the face (and its eyes) sits on bright metal
        float sky = smoothstep(0.0, 0.75, y);
        float3 e = float3(0.05 + 0.62*pow(sky, 1.4));
        e += float3(0.55)*smoothstep(0.015, 0.05, y)*smoothstep(0.16, 0.05, y);      // the lit horizon line
        e *= 1.0 - 0.7*smoothstep(-0.30, -0.02, y)*smoothstep(0.03, 0.0, y);        // dark band just under it
        e += float3(0.10)*smoothstep(-0.15, -0.8, y);                               // a graphite floor, not a hole
        float s1 = smoothstep(0.86, 0.975, dot(Rl, normalize(float3(-0.5, 0.7, 0.5))));
        float s2 = smoothstep(0.90, 0.985, dot(Rl, normalize(float3(0.8, 0.3, 0.52))));
        e += float3(1.25)*s1 + float3(0.7)*s2;                                      // two softboxes
        float pool = smoothstep(0.0, -0.35, y)*smoothstep(-1.3, -0.45, y);             // a soft pool of state-coloured light on the floor
        e += uAccent*(0.2 + 0.6*uGlow)*pool*0.3;
        col = e*mix3(float3(0.82), float3(1.0), fres)*mix3(float3(1.0), base, 0.2) + pow(nh, 300.0)*1.4;
        col *= mix(0.75, 1.0, occ);
    } else if (FINISH == 6) {   // anodised aluminium
        col = base*(0.25 + 0.55*wrap)*occ + base*envMap(c, R, 0.25)*0.9 + float3(pow(nh, 40.0)*0.25) + envMap(c, R, 0.2)*fres*0.25;
    } else if (FINISH == 7) {   // pearl
        float3 tf = film(ndv*1.35 + q.y*0.15 + 0.1);
        col = mix3(float3(0.92), tf, 0.28)*(0.25 + 0.75*wrap)*occ + envMap(c, R, 0.0)*(0.05 + 0.8*fres5)*tf + pow(nh, 180.0)*0.9;
    } else if (FINISH == 8) {   // velvet
        float sheen = pow(1.0 - ndv, 2.4);
        col = base*(0.10 + 0.55*wrap)*occ + mix3(base, float3(1.0), 0.35)*sheen*0.9*(0.4 + 0.6*wrap);
    } else if (FINISH == 9) {   // gold: polished metal in a warm studio close by
        // A bright sky, a soft lit horizon, two softboxes and a warm floor bounce, and no dark
        // band, so it reads as metal (not mud) in the notch and on a light page alike. The tone
        // (gold, rose, white gold) colours its own reflections; grazing angles go warm white.
        float3 Rl = normalize(R + (p - uPos)*0.8);
        float y = Rl.y;
        float3 e = float3(mix(0.33, 0.86, smoothstep(-0.6, 0.8, y)));           // floor to sky in one sweep
        e += float3(0.16)*exp(-pow((y + 0.12)*3.0, 2.0));                        // the horizon, a broad soft glow
        e += float3(0.17)*smoothstep(-0.5, -1.0, y);                             // light off the floor, under the chin
        e += float3(1.0)*softbox(Rl, kKeyLight, float2(0.36, 0.26), 0.2) + float3(0.5)*softbox(Rl, kStripLight, float2(0.1, 0.4), 0.14);
        float3 metal = base*mix3(base, float3(1.0), 0.25);
        col = e*mix3(metal, mix3(base, float3(1.0, 0.97, 0.9), 0.5), fres*0.8) + pow(nh, 240.0)*float3(1.0, 0.97, 0.9)*1.3;
        col *= mix(0.86, 1.0, occ);
    } else if (FINISH == 10) {  // holo: chrome with a thin film that shifts colour with angle
        float sk = smoothstep(-0.05, 0.9, R.y);
        // pastel, like a holographic sticker: bright silver under a soft rainbow
        float3 tf = mix3(film(ndv*1.5 + q.y*0.35 + q.x*0.2 + uTime*0.04), float3(1.0), 0.3);
        float3 e = envMap(c, R, 0.0)*0.85 + float3(0.32 + sk*0.38);
        col = e*mix3(float3(0.92), tf, 0.62)*(0.9 + 0.25*fres) + pow(nh, 260.0)*1.2;
        col *= mix(0.8, 1.0, occ);
    } else if (FINISH == 11) {  // neon: dark body, its edge glowing in the state colour
        col = base*(0.2 + 0.6*wrap)*occ + uAccent*(pow(f1, 2.4)*1.7 + 0.05) + float3(pow(nh, 140.0)*0.35);
        col += uAccent*uGlow*pow(f1, 6.0)*0.6;
    } else if (FINISH == 12) {  // gummy: dense, saturated jelly
        // The thick middle goes deep, light passing through glows on the side away from the key
        // light and leaves underneath, the core holds a little scattered light, and the skin is
        // wet: a soft window and a crisp highlight. No white in the colour, so it never turns pastel.
        float3 jelly = base*base;
        float3 bodyc = mix3(base, jelly*0.7, pow(ndv, 0.8))*(0.4 + 0.6*wrap)*mix(0.7, 1.0, occ);
        float through = pow(clamp(0.5 - 0.5*dot(n, L), 0.0, 1.0), 2.0)*(0.35 + 0.65*f1);
        float under = smoothstep(0.25, -0.85, n.y)*(0.45 + 0.55*ndv);
        float3 glow = base*mix3(float3(1.0), base, 0.3)*(through*0.8 + under*0.55);
        float3 core = base*pow(ndv, 3.0)*0.18;
        float pane = pow(max(dot(R, normalize(float3(-0.45, 0.72, 0.53))), 0.0), 28.0);
        col = bodyc + glow + core + envMap(c, R, 0.02)*(0.03 + 0.45*fres5)*mix3(float3(1.0), base, 0.3)
            + float3(pane*0.32) + float3(pow(nh, 180.0)*1.3);
    } else if (FINISH == 14) {  // balloon: satin, like bubble letters
        // Soft, deeply saturated colour, broad gentle highlights, shadows that sink into the
        // creases and a soft lift at the edges. Matte-ish, not glossy.
        float3 sat = base*mix3(float3(1.0), base, 0.35);
        float3 bodyc = sat*(0.34 + 0.8*pow(wrap, 1.2))*mix(0.6, 1.0, occ);
        float broad = pow(max(dot(n, normalize(float3(-0.35, 0.75, 0.55))), 0.0), 6.0);
        float3 soft = mix3(base, float3(1.0), 0.55)*broad*0.4;
        float3 lift = mix3(base, float3(1.0), 0.35)*pow(f1, 2.6)*0.18;
        float window = softbox(R, kKeyLight, float2(0.3, 0.2), 0.34);          // the key light's window, blurred by the skin
        col = bodyc + soft + lift + mix3(base, float3(1.0), 0.75)*window*0.2 + float3(1.0)*pow(nh, 60.0)*0.1;
    } else {                    // frosted: milky glass with a soft inner glow
        col = base*(0.16 + 0.42*wrap)*occ + envMap(c, R, 0.45)*(0.12 + 0.55*fres)
            + uAccent*uGlow*pow(ndv, 2.0)*0.22 + float3(pow(nh, 30.0)*0.12);
    }
    // Every solid finish gets a crisp, cool edge light in proportion to how dark
    // it is, so the silhouette reads on a black notch without lifting the body.
    if (KIND != 3) {
        float lum = dot(uBase, float3(0.3, 0.59, 0.11));
        col += float3(0.62, 0.66, 0.74)*pow(f1, 6.0)*0.75*(1.0 - lum);
    }
    float alpha = 1.0;
    if (KIND != 3 && FINISH == 12) alpha = 0.8 + 0.2*ndv;             // gummy: the thin edges let a little through
    if (KIND != 3 && FINISH == 13) alpha = 0.72 + 0.26*fres;          // frosted, more so
    if (KIND == 3 && FINISH == 5 && mat < 0.5) {
        // Mercury: a liquid-metal bubble. Keeps the chrome shading, solid.
        alpha = 1.0;
    } else if (KIND == 3) {
        if (mat < 0.5) {
            // soap film: almost clear. Reflections carry it; colour only where the film
            // is thick (drained to the bottom) and at grazing angles, and it is faint.
            float r0 = max(uP(0), 0.05), hy = clamp(q.y/r0, -1.0, 1.0);
            float th = mix(1.2, 0.55, hy*0.5 + 0.5) + 0.18*sin(q.x*4.1 + uTime*0.6 + sin(q.y*3.0 - uTime*0.4)*1.5) + 0.1*sin(q.z*5.3 - uTime*0.8);
            th *= 1.0 - 0.75*uP(6);
            // Films: soap (clear), pearl (milky, stronger colour), smoke (tinted, mirror-bright).
            float iridK = FINISH == 7 ? 0.75 : (FINISH == 0 ? 0.15 : 0.35);
            float3 irid = mix3(float3(0.8), film(th*(1.1 + 0.5*f1)), iridK);
            float refl = (FINISH == 0 ? 0.08 : 0.06) + (FINISH == 0 ? 0.85 : 0.75)*fres5;
            col = envMap(c, R, 0.0)*refl*1.7*irid + pow(nh, 260.0)*1.6 + irid*0.025*fres;
            if (FINISH == 7) col += float3(0.9, 0.9, 0.95)*0.08*(0.4 + 0.6*fres);      // milky body
            col += float3(0.75, 0.8, 0.9)*pow(f1, 5.0)*0.35;                             // the film's bright edge
            if (FINISH == 0) col = col*float3(0.82, 0.84, 0.9) + float3(0.04, 0.045, 0.055)*(1.0 - fres);
            // the back of the film reflects too: a second, fainter set of highlights
            float3 bo = p - uPos; float chord = -2.0*dot(bo, rd);
            if (chord > 0.0) {
                float3 ne = normalize(bo + rd*chord);
                float3 backC = envMap(c, reflect(rd, -ne), 0.0)*(0.025 + 0.4*pow(1.0 - abs(dot(ne, rd)), 5.0))*irid;
                if (uP(5) > 0.001) backC *= step(uP(5), acos(clamp(dot(ne, normalize(uV(c, 0))), -1.0, 1.0)));
                col += backC*1.2;
            }
            col *= 1.0 - 0.85*smoothstep(0.16, 0.07, th);      // black film right before it pops
            alpha = clamp(dot(col, float3(0.4)) + 0.03 + 0.32*pow(f1, 2.5), 0.0, 1.0);
            if (FINISH == 0) alpha = max(alpha, 0.42);                    // smoke has body
            if (FINISH == 7) alpha = max(alpha, 0.16 + 0.3*fres);
        } else if (mat > 3.5) {                                 // the bursting rim: a bright, wet edge
            col = envMap(c, R, 0.0)*0.8 + float3(0.55) + pow(nh, 60.0)*0.8; alpha = 0.95;
        } else if (mat > 2.5) {                                 // the soap drop
            col = envMap(c, R, 0.0)*(0.08 + 0.8*fres5) + pow(nh, 200.0)*1.4 + float3(0.9, 0.95, 1.0)*0.04 + uBase*0.05;
            alpha = clamp(0.2 + 0.7*fres + dot(col, float3(0.3)), 0.0, 1.0);
        } else {                                                // droplets and tiny bubbles
            col = envMap(c, R, 0.0)*0.8 + float3(0.32) + pow(nh, 80.0)*0.9; alpha = 0.9;
        }
    }
    // state light: rim + bounce from below
    float rimK = uRimK*(FINISH == 5 ? 0.8 : 1.0)*(KIND == 3 ? 0.28 : 1.0);
    col += uAccent*fres*rimK;
    // (a mirror has no diffuse bounce: chrome takes the state colour as a reflection instead)
    if (FINISH != 5) col += uAccent*pow(max(dot(n, normalize(float3(0.0, -0.7, 0.7))), 0.0), 2.5)*rimK*0.18;
    if (KIND == 3) alpha = clamp(max(alpha, dot(col, float3(0.38))), 0.0, 1.0);
    if (FINISH == 4) col += uAccent*uGlow*pow(ndv, 1.6)*0.25;
    float flatEye = 0.0;
    // painted-on eyes (Roost hangs upside down, so its face is flipped)
    if ((mat < 0.5 || (KIND == 3 && mat > 2.5 && mat < 3.5)) && KIND != 1) {
        float fr = smoothstep(0.12, 0.42, nO.z)*step(0.0, q.z);
        float2 fc = q.xy - (uFace + uGaze);
        if (KIND == 2) fc = -fc;
        float e = eyes(c, fc), aa = pix*0.7;
        float eye = smoothstep(aa, -aa, e)*fr, halo = smoothstep(0.09, 0.0, e)*fr;
        flatEye = eye;
        float3 ec = uEyeCol;
        float bright = step(0.5, dot(ec, float3(0.33)));
        ec *= 1.0 + uGlow*0.25*bright;
        col = mix3(col, ec, eye);
        alpha = max(alpha, eye);
        col += mix3(ec, uAccent, 0.4)*halo*0.08*uGlow*(1.0 - eye)*bright;
    }
    // flat (offscreen film tools only): the silhouette's coverage, eyes cut out
    if (U.d.y > 0.5) return float4(float3(1.0 - flatEye)*cov, cov);
    // contact shadow where the body slides out from under the notch
    col *= mix(0.3, 1.0, smoothstep(0.0, 0.26, uTopY - p.y));
    col = pow(max(col, float3(0.0)), float3(0.94));
    float a = cov*alpha;
    return float4(col*cov, a) + bgl*(1.0 - a);
}

// Adaptive anti-aliasing: one ray per pixel, and seven more (the standard 8×
// pattern) on the outline and wherever the result changes across the pixel
// quad (the eyes, a specular edge). The outline is found from the ray itself,
// not only from the quad: an edge running between two quads changes nothing
// inside either, and left at one ray its sub-pixel rim light stair-steps.
// Interior and empty pixels stay at one ray, so the notch pill, which is on
// screen all day, pays for edges only.
constant float2 kSamples[8] = {
    float2( 1, -3)/16.0, float2(-1,  3)/16.0, float2( 5,  1)/16.0, float2(-3, -5)/16.0,
    float2(-5,  5)/16.0, float2(-7, -1)/16.0, float2( 3,  7)/16.0, float2( 7, -7)/16.0,
};

fragment float4 characterFragment(VOut in [[stage_in]],
                                  constant Uniforms& uniforms [[buffer(0)]],
                                  constant float4* points [[buffer(1)]]) {
    Ctx c; c.u = &uniforms; c.T = points; c.mat = 0.0; c.rim = 1e9; c.edge = 1e9;
    float2 px = in.position.xy;
    float2 toUnits = float2(1.0, -1.0)/uScale;
    float4 s0 = shade(c, (px + kSamples[0] - U.resCenter.zw)*toUnits);
    float change = fwidth(s0.a) + fwidth(dot(s0.rgb, float3(0.33)));
    if (change < 0.04 && c.edge > 1.5) return s0;
    float4 acc = s0;
    for (int i = 1; i < 8; i++) acc += shade(c, (px + kSamples[i] - U.resCenter.zw)*toUnits);
    return acc*0.125;
}
"""#
}
