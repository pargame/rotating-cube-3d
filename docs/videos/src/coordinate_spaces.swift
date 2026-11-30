// 기준 좌표계의 상대성 사슬(Local → World → View → Clip → NDC → Screen) 시각화 영상 렌더러.
// 사용법:
//   render            : 전체 프레임을 RGBA raw로 stdout에 출력 (ffmpeg 파이프용)
//   png <초> <경로>    : 지정 시각의 단일 프레임을 PNG로 저장 (미리보기용)

import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

let W = 1920, H = 1080
let Wd = Double(W), Hd = Double(H)
let FPS = 30.0
let DURATION = 30.0

struct V3 {
    var x, y, z: Double
    init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    static func + (a: V3, b: V3) -> V3 { V3(a.x + b.x, a.y + b.y, a.z + b.z) }
    static func - (a: V3, b: V3) -> V3 { V3(a.x - b.x, a.y - b.y, a.z - b.z) }
    static func * (a: V3, s: Double) -> V3 { V3(a.x * s, a.y * s, a.z * s) }
    var length: Double { (x * x + y * y + z * z).squareRoot() }
    var normalized: V3 { self * (1.0 / length) }
}
func dot(_ a: V3, _ b: V3) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
func cross(_ a: V3, _ b: V3) -> V3 { V3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
func lerpV(_ a: V3, _ b: V3, _ t: Double) -> V3 { a + (b - a) * t }
func clamp01(_ x: Double) -> Double { max(0, min(1, x)) }
func ease(_ t: Double, _ a: Double, _ b: Double) -> Double {
    let x = clamp01((t - a) / (b - a))
    return x * x * x * (x * (x * 6 - 15) + 10)
}
func rad(_ d: Double) -> Double { d * .pi / 180 }
func rotateY(_ v: V3, _ a: Double) -> V3 {
    let c = cos(a), s = sin(a)
    return V3(v.x * c + v.z * s, v.y, -v.x * s + v.z * c)
}

struct Quat {
    var w, x, y, z: Double
    static let identity = Quat(w: 1, x: 0, y: 0, z: 0)
    // 행(row)이 r, u, b인 회전 행렬로부터 생성
    static func fromRows(_ r: V3, _ u: V3, _ b: V3) -> Quat {
        let m00 = r.x, m01 = r.y, m02 = r.z
        let m10 = u.x, m11 = u.y, m12 = u.z
        let m20 = b.x, m21 = b.y, m22 = b.z
        let tr = m00 + m11 + m22
        var q: Quat
        if tr > 0 {
            let s = (tr + 1).squareRoot() * 2
            q = Quat(w: 0.25 * s, x: (m21 - m12) / s, y: (m02 - m20) / s, z: (m10 - m01) / s)
        } else if m00 > m11 && m00 > m22 {
            let s = (1 + m00 - m11 - m22).squareRoot() * 2
            q = Quat(w: (m21 - m12) / s, x: 0.25 * s, y: (m01 + m10) / s, z: (m02 + m20) / s)
        } else if m11 > m22 {
            let s = (1 + m11 - m00 - m22).squareRoot() * 2
            q = Quat(w: (m02 - m20) / s, x: (m01 + m10) / s, y: 0.25 * s, z: (m12 + m21) / s)
        } else {
            let s = (1 + m22 - m00 - m11).squareRoot() * 2
            q = Quat(w: (m10 - m01) / s, x: (m02 + m20) / s, y: (m12 + m21) / s, z: 0.25 * s)
        }
        if q.w < 0 { q = Quat(w: -q.w, x: -q.x, y: -q.y, z: -q.z) }
        return q
    }
    func rotate(_ v: V3) -> V3 {
        let qv = V3(x, y, z)
        let t = cross(qv, v) * 2
        return v + t * w + cross(qv, t)
    }
    static func slerp(_ a: Quat, _ b: Quat, _ t: Double) -> Quat {
        var d = a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z
        var bb = b
        if d < 0 { d = -d; bb = Quat(w: -b.w, x: -b.x, y: -b.y, z: -b.z) }
        if d > 0.9995 {
            let q = Quat(w: lerp(a.w, bb.w, t), x: lerp(a.x, bb.x, t), y: lerp(a.y, bb.y, t), z: lerp(a.z, bb.z, t))
            let n = (q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z).squareRoot()
            return Quat(w: q.w / n, x: q.x / n, y: q.y / n, z: q.z / n)
        }
        let th = acos(d)
        let sa = sin((1 - t) * th) / sin(th), sb = sin(t * th) / sin(th)
        return Quat(w: a.w * sa + bb.w * sb, x: a.x * sa + bb.x * sb, y: a.y * sa + bb.y * sb, z: a.z * sa + bb.z * sb)
    }
}

// 관찰자(카메라)와 투영 설정
let camEye = V3(4.5, 3.0, 4.5)
let camTarget = V3(0.0, 0.7, -1.0)
let camF = (camTarget - camEye).normalized
let camR = cross(camF, V3(0, 1, 0)).normalized
let camU = cross(camR, camF)
let viewQuat = Quat.fromRows(camR, camU, camF * -1)
let fovV = rad(45)
let aspect = 16.0 / 9.0
let th = tan(fovV / 2)
let tw = th * aspect
let zNear = 4.0
let zFar = 14.0
let boxL = 6.0
let hwN = zNear * tw
let hhN = zNear * th

func toView(_ p: V3) -> V3 {
    let d = p - camEye
    return V3(dot(camR, d), dot(camU, d), -dot(camF, d))
}
// Metal 규약: xy ∈ [-1, 1], z ∈ [0, 1]
func ndc(_ v: V3) -> V3 {
    let w = -v.z
    return V3(v.x / (w * tw), v.y / (w * th), zFar * (w - zNear) / (w * (zFar - zNear)))
}
func boxOf(_ v: V3) -> V3 {
    let n = ndc(v)
    return V3(n.x * hwN, n.y * hhN, -(zNear + n.z * boxL))
}
let frustumPlanes: [(V3) -> Double] = [
    { -$0.z - zNear }, { $0.z + zFar },
    { -$0.z * tw - $0.x }, { -$0.z * tw + $0.x },
    { -$0.z * th - $0.y }, { -$0.z * th + $0.y },
]
func clipPoly(_ poly: [V3]) -> [V3] {
    var out = poly
    for pl in frustumPlanes {
        if out.isEmpty { break }
        var res: [V3] = []
        for i in 0..<out.count {
            let a = out[i], b = out[(i + 1) % out.count]
            let da = pl(a), db = pl(b)
            if da >= 0 { res.append(a) }
            if (da >= 0) != (db >= 0) { res.append(lerpV(a, b, da / (da - db))) }
        }
        out = res
    }
    return out
}
func insideFrustum(_ v: V3) -> Bool { frustumPlanes.allSatisfy { $0(v) >= -1e-9 } }

// 개체 정의
typealias RGB = (Double, Double, Double)
struct Obj {
    let label: String
    let scale: Double
    let rotY: Double
    let pos: V3
    let colors: [RGB]
    let hero: Bool
}
let heroPos = V3(0, 0.8, -1.5)
let heroScale = 1.6
let heroRot = rad(-30)
let heroColors: [RGB] = [(232, 97, 90), (90, 140, 232), (242, 190, 90), (120, 120, 140), (100, 200, 150), (170, 110, 220)]
func mono(_ c: RGB) -> [RGB] { Array(repeating: c, count: 6) }
let objects: [Obj] = [
    Obj(label: "hero", scale: heroScale, rotY: heroRot, pos: heroPos, colors: heroColors, hero: true),
    Obj(label: "B", scale: 1.0, rotY: rad(20), pos: V3(-4.0, 0.5, -3.5), colors: mono((70, 180, 190)), hero: false),
    Obj(label: "C", scale: 1.0, rotY: rad(-15), pos: V3(6.0, 0.5, -3.5), colors: mono((150, 150, 175)), hero: false),
    Obj(label: "D", scale: 1.0, rotY: rad(10), pos: V3(7.0, 0.5, 8.0), colors: mono((150, 150, 175)), hero: false),
    Obj(label: "F", scale: 1.2, rotY: rad(-25), pos: V3(-3.5, 0.6, 3.0), colors: mono((230, 160, 70)), hero: false),
]
let localVerts: [V3] = (0..<8).map { i in
    V3((i & 1) != 0 ? 0.5 : -0.5, (i & 2) != 0 ? 0.5 : -0.5, (i & 4) != 0 ? 0.5 : -0.5)
}
let faces: [[Int]] = [[1, 3, 7, 5], [0, 4, 6, 2], [2, 6, 7, 3], [0, 1, 5, 4], [4, 5, 7, 6], [0, 2, 3, 1]]
let faceNormals: [V3] = [V3(1, 0, 0), V3(-1, 0, 0), V3(0, 1, 0), V3(0, -1, 0), V3(0, 0, 1), V3(0, 0, -1)]
let lightDir = V3(0.45, 0.85, 0.55).normalized

func modelParams(_ o: Obj, _ t: Double) -> (Double, Double, V3) {
    if !o.hero { return (o.scale, o.rotY, o.pos) }
    let k = ease(t, 6.3, 8.6)
    return (lerp(1.0, heroScale, k), lerp(0, heroRot, k), lerpV(V3(0, 0, 0), heroPos, k))
}
func modelApply(_ p: V3, _ s: Double, _ ry: Double, _ pos: V3) -> V3 { rotateY(p * s, ry) + pos }

// 연출 카메라(장면 전체를 바라보는 시점) 키프레임
struct Key { let t: Double; let tgt: V3; let dist: Double; let az: Double; let el: Double }
let keys: [Key] = [
    Key(t: 0.0, tgt: V3(0, 0.15, 0), dist: 5.4, az: 25, el: 20),
    Key(t: 4.8, tgt: V3(0, 0.15, 0), dist: 5.4, az: 45, el: 24),
    Key(t: 5.0, tgt: V3(0, 0.15, 0), dist: 5.4, az: 45, el: 24),
    Key(t: 7.6, tgt: V3(1.6, 0.3, 2.6), dist: 24, az: 22, el: 30),
    Key(t: 10.2, tgt: V3(1.6, 0.3, 2.6), dist: 24, az: 28, el: 30),
    Key(t: 14.5, tgt: V3(0.5, 1.3, -6.0), dist: 33, az: 55, el: 26),
    Key(t: 20.0, tgt: V3(0.5, 1.3, -6.0), dist: 33, az: 45, el: 24),
    Key(t: 23.3, tgt: V3(0, 0, -6.5), dist: 16, az: 34, el: 18),
    Key(t: 25.0, tgt: V3(0, 0, -6.5), dist: 16, az: 30, el: 17),
    Key(t: 27.4, tgt: V3(0, -0.15, -4), dist: 8.6, az: 0, el: 0),
    Key(t: 30.0, tgt: V3(0, -0.15, -4), dist: 8.6, az: 0, el: 0),
]
struct Director {
    let eye: V3, r: V3, u: V3, f: V3, focal: Double
    init(_ t: Double) {
        var a = keys[0], b = keys[0], k = 0.0
        for i in 0..<(keys.count - 1) where t >= keys[i].t {
            a = keys[i]; b = keys[i + 1]; k = ease(t, keys[i].t, keys[i + 1].t)
        }
        let tgt = lerpV(a.tgt, b.tgt, k)
        let dist = lerp(a.dist, b.dist, k)
        let az = rad(lerp(a.az, b.az, k)), el = rad(lerp(a.el, b.el, k))
        eye = tgt + V3(sin(az) * cos(el), sin(el), cos(az) * cos(el)) * dist
        f = (tgt - eye).normalized
        r = cross(f, V3(0, 1, 0)).normalized
        u = cross(r, f)
        focal = (Hd / 2) / tan(rad(40) / 2)
    }
    // CG 좌표(좌하단 원점)와 깊이를 반환
    func project(_ p: V3) -> (CGPoint, Double)? {
        let d = p - eye
        let zc = dot(d, f)
        if zc < 0.05 { return nil }
        return (CGPoint(x: Wd / 2 + dot(d, r) / zc * focal, y: Hd / 2 + dot(d, u) / zc * focal), zc)
    }
}

// 그리기 유틸리티
func rgba(_ c: RGB, _ a: Double) -> CGColor { CGColor(srgbRed: c.0 / 255, green: c.1 / 255, blue: c.2 / 255, alpha: a) }
func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { (lerp(a.0, b.0, t), lerp(a.1, b.1, t), lerp(a.2, b.2, t)) }
func scaleRGB(_ c: RGB, _ s: Double) -> RGB { (c.0 * s, c.1 * s, c.2 * s) }

var fontCache: [String: CTFont] = [:]
func font(_ name: String, _ size: Double) -> CTFont {
    let key = "\(name)#\(size)"
    if let f = fontCache[key] { return f }
    let f = CTFontCreateWithName(name as CFString, size, nil)
    fontCache[key] = f
    return f
}
func makeLine(_ s: String, _ fname: String, _ size: Double, _ color: CGColor) -> (CTLine, Double) {
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font(fname, size),
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
    let w = CTLineGetTypographicBounds(line, nil, nil, nil)
    return (line, w)
}
let fontBold = "AppleSDGothicNeo-Bold"
let fontMed = "AppleSDGothicNeo-Medium"
let fontMono = "Menlo-Regular"

// anchor: 0 = 왼쪽, 0.5 = 가운데. y는 CG 좌표 기준선
func drawText(_ ctx: CGContext, _ s: String, _ x: Double, _ y: Double, _ size: Double, _ color: CGColor,
              font fname: String = fontBold, anchor: Double = 0.5) {
    let (line, w) = makeLine(s, fname, size, color)
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: x - w * anchor, y: y)
    CTLineDraw(line, ctx)
}
func textWidth(_ s: String, _ size: Double, _ fname: String) -> Double { makeLine(s, fname, size, rgba((0, 0, 0), 1)).1 }

func roundRect(_ ctx: CGContext, _ rect: CGRect, _ r: Double, fill: CGColor?, stroke: CGColor? = nil, lw: Double = 2) {
    let p = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    if let fill { ctx.addPath(p); ctx.setFillColor(fill); ctx.fillPath() }
    if let stroke { ctx.addPath(p); ctx.setStrokeColor(stroke); ctx.setLineWidth(lw); ctx.strokePath() }
}

struct Poly { var pts: [CGPoint]; var depth: Double; var fill: CGColor; var stroke: CGColor; var lw: Double }
func fillPoly(_ ctx: CGContext, _ p: Poly) {
    guard p.pts.count >= 3 else { return }
    ctx.beginPath(); ctx.addLines(between: p.pts); ctx.closePath()
    ctx.setFillColor(p.fill); ctx.fillPath()
    ctx.beginPath(); ctx.addLines(between: p.pts); ctx.closePath()
    ctx.setStrokeColor(p.stroke); ctx.setLineWidth(p.lw); ctx.setLineJoin(.round); ctx.strokePath()
}

let subtitles: [(Double, Double, String)] = [
    (0.3, 2.6, "작은 큐브 하나에서 시작합니다."),
    (2.6, 5.0, "개체 고유 공간(Local) — 큐브의 중심점이 원점이며,\n외부 환경과 무관하게 형태만 정의됩니다."),
    (5.0, 7.5, "세계 공간(World) — 모델 행렬 M이 크기·회전·이동을 적용해\n큐브를 세계의 절대 원점 기준으로 배치합니다."),
    (7.5, 10.0, "모든 개체가 하나의 공유 공간에 놓이며\n서로의 위치 관계가 확립됩니다."),
    (10.0, 12.5, "관찰자 공간(View) — 카메라를 옮기는 대신\n뷰 행렬 V로 세계 전체를 관찰자 기준으로 재정렬합니다."),
    (12.5, 15.0, "카메라가 원점에 오고, 시선이 −Z를 향하도록\n세계가 통째로 회전합니다."),
    (15.0, 17.5, "동차 절단 공간(Clip) — 투영 행렬 P가 정한\n시야 절두체가 보이는 범위입니다."),
    (17.5, 20.0, "절두체 밖 개체와 카메라 뒤(w ≤ 0) 개체는 컬링되고,\n경계에 걸친 기하는 잘려 나갑니다."),
    (20.0, 22.5, "원근 나눗셈(/w) — 절두체가 정규화 직육면체(NDC)로 압축됩니다."),
    (22.5, 25.0, "멀리 있는 것일수록 더 크게 줄어들어 원근감이 생깁니다."),
    (25.0, 27.5, "화면 공간(Screen) — 뷰포트 변환이 xy는 화소 좌표로,\nz는 깊이 값으로 대응시킵니다."),
    (27.5, 29.7, "연속 좌표가 화소 격자에 대응되어\n모니터에 최종 화면으로 표출됩니다."),
]
let stageNames = ["Local", "World", "View", "Clip", "NDC", "Screen"]
let stageColors: [RGB] = [(232, 97, 90), (242, 190, 90), (100, 200, 150), (90, 190, 232), (150, 130, 240), (230, 120, 200)]
let formulas = [
    "p_local",
    "p_world = M · p_local",
    "p_view  = V · p_world",
    "p_clip  = P · p_view",
    "p_ndc   = p_clip.xyz / p_clip.w",
    "p_screen = Viewport(p_ndc)",
]

let lowW = 96, lowH = 54

func renderFrame(_ ctx: CGContext, _ t: Double) {
    let dir = Director(t)
    let s3 = ease(t, 10.5, 14.0)
    let q3 = Quat.slerp(.identity, viewQuat, s3)
    let morph = ease(t, 20.5, 23.5)
    let flat = ease(t, 25.0, 26.6)

    func fromView(_ v: V3) -> V3 {
        var p = v
        if morph > 0 && v.z < -0.01 { p = lerpV(v, boxOf(v), morph) }
        if flat > 0 { p.z = lerp(p.z, -zNear, flat) }
        return p
    }
    func fromWorld(_ p: V3) -> V3 {
        if s3 < 1 { return q3.rotate(p - camEye * s3) }
        return fromView(toView(p))
    }
    // 원근 압축을 적용하지 않는 강체 변환(카메라 아이콘용)
    func rigid(_ p: V3) -> V3 { s3 < 1 ? q3.rotate(p - camEye * s3) : toView(p) }
    func proj(_ p: V3) -> CGPoint? { dir.project(p)?.0 }

    // 배경
    let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                        colors: [rgba((18, 22, 36), 1), rgba((7, 9, 16), 1)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: Hd), end: CGPoint(x: 0, y: 0), options: [])

    func line3(_ a: V3, _ b: V3, _ c: CGColor, _ lw: Double, dash: Bool = false) {
        guard let pa = proj(a), let pb = proj(b) else { return }
        ctx.setStrokeColor(c); ctx.setLineWidth(lw); ctx.setLineCap(.round)
        if dash { ctx.setLineDash(phase: 0, lengths: [10, 8]) } else { ctx.setLineDash(phase: 0, lengths: []) }
        ctx.beginPath(); ctx.move(to: pa); ctx.addLine(to: pb); ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
    }
    func label3(_ s: String, _ p: V3, _ c: RGB, _ a: Double, size: Double = 26, dy: Double = 0) {
        guard a > 0.001, let pp = proj(p) else { return }
        let w = textWidth(s, size, fontBold)
        roundRect(ctx, CGRect(x: pp.x - w / 2 - 12, y: pp.y + dy - size * 0.45, width: w + 24, height: size * 1.5), 8,
                  fill: rgba((10, 12, 20), 0.72 * a))
        drawText(ctx, s, pp.x, pp.y + dy - size * 0.05, size, rgba(c, a))
    }

    // 지면 격자
    let gridA = ease(t, 5.0, 6.5) * (1 - ease(t, 15.5, 16.8))
    if gridA > 0 {
        for i in -8...8 {
            let d = Double(i)
            let c = rgba((120, 140, 190), (i == 0 ? 0.55 : 0.28) * gridA)
            line3(fromWorld(V3(-8, 0, d)), fromWorld(V3(8, 0, d)), c, 1.5)
            line3(fromWorld(V3(d, 0, -8)), fromWorld(V3(d, 0, 8)), c, 1.5)
        }
    }

    // 절두체 꼭짓점 (관찰자 공간)
    let frA = ease(t, 15.0, 16.0) * (1 - ease(t, 26.0, 27.0))
    let nC = [V3(-hwN, -hhN, -zNear), V3(hwN, -hhN, -zNear), V3(hwN, hhN, -zNear), V3(-hwN, hhN, -zNear)]
    let fC = nC.map { $0 * (zFar / zNear) }
    let nD = nC.map(fromView), fD = fC.map(fromView)
    if frA > 0 {
        var quads: [[V3]] = [nD, fD]
        for i in 0..<4 {
            let j = (i + 1) % 4
            quads.append([nD[i], nD[j], fD[j], fD[i]])
        }
        for q in quads {
            let pts = q.compactMap(proj)
            if pts.count == 4 {
                ctx.beginPath(); ctx.addLines(between: pts); ctx.closePath()
                ctx.setFillColor(rgba((90, 190, 232), 0.05 * frA)); ctx.fillPath()
            }
        }
    }

    // 모니터 베젤(화면 공간 단계)
    let monA = ease(t, 26.2, 27.2)
    if monA > 0 {
        let z = -zNear - 0.02, m = 0.28
        let outer = [V3(-hwN - m, -hhN - m, z), V3(hwN + m, -hhN - m, z), V3(hwN + m, hhN + m, z), V3(-hwN - m, hhN + m, z)]
        let stand = [V3(-0.35, -hhN - m, z - 0.01), V3(0.35, -hhN - m, z - 0.01), V3(0.6, -hhN - 1.1, z - 0.01), V3(-0.6, -hhN - 1.1, z - 0.01)]
        let base = [V3(-1.4, -hhN - 1.1, z - 0.01), V3(1.4, -hhN - 1.1, z - 0.01), V3(1.4, -hhN - 1.25, z - 0.01), V3(-1.4, -hhN - 1.25, z - 0.01)]
        for (q, c) in [(stand, (40.0, 44.0, 56.0)), (base, (40.0, 44.0, 56.0)), (outer, (30.0, 33.0, 44.0))] {
            let pts = q.compactMap(proj)
            if pts.count == 4 {
                fillPoly(ctx, Poly(pts: pts, depth: 0, fill: rgba(c, monA), stroke: rgba((70, 76, 96), monA), lw: 2))
            }
        }
        let scr = nC.compactMap(proj)
        if scr.count == 4 {
            fillPoly(ctx, Poly(pts: scr, depth: 0, fill: rgba((8, 10, 18), monA), stroke: rgba((8, 10, 18), monA), lw: 1))
        }
    }

    // 개체 면
    let fadeOthers = ease(t, 8.0, 9.3)
    let cullK = ease(t, 16.5, 17.5)
    let ghostFade = ease(t, 17.5, 19.0)
    var ghosts: [Poly] = []
    var solids: [Poly] = []
    var lowPolys: [([V3], Double, RGB)] = []
    var objLabels: [(String, V3, RGB, Double)] = []
    let red: RGB = (240, 80, 80)

    for o in objects {
        let oa = o.hero ? 1.0 : fadeOthers
        if oa <= 0 { continue }
        let (s, ry, pos) = modelParams(o, t)
        let wv = localVerts.map { modelApply($0, s, ry, pos) }
        let vv = wv.map(toView)
        let fullyIn = vv.allSatisfy(insideFrustum)
        let clipStage = t >= 16.5 && !fullyIn
        for (fi, f) in faces.enumerated() {
            let n = rotateY(faceNormals[fi], ry)
            let shade = 0.42 + 0.58 * max(0, dot(n, lightDir))
            let base = scaleRGB(o.colors[fi], shade)
            let edge = scaleRGB(o.colors[fi], 0.35)
            if clipStage {
                let ga = (1 - ghostFade) * oa
                if ga > 0.003 {
                    let pts = f.map { fromWorld(wv[$0]) }
                    let pr = pts.compactMap { dir.project($0) }
                    if pr.count == 4 {
                        let col = mix(base, red, 0.6 * cullK)
                        ghosts.append(Poly(pts: pr.map { $0.0 }, depth: pr.map { $0.1 }.reduce(0, +) / 4,
                                           fill: rgba(col, ga * (1 - 0.45 * cullK)), stroke: rgba(mix(edge, red, cullK), ga), lw: 2))
                    }
                }
                let cp = clipPoly(f.map { vv[$0] })
                if cp.count >= 3 {
                    let pr = cp.map(fromView).compactMap { dir.project($0) }
                    if pr.count == cp.count {
                        solids.append(Poly(pts: pr.map { $0.0 }, depth: pr.map { $0.1 }.reduce(0, +) / Double(pr.count),
                                           fill: rgba(base, oa), stroke: rgba(edge, oa), lw: 2))
                        if t >= 25 { lowPolys.append((cp.map(ndc), cp.map { ndc($0).z }.reduce(0, +) / Double(cp.count), base)) }
                    }
                }
            } else {
                let pr = f.map { fromWorld(wv[$0]) }.compactMap { dir.project($0) }
                if pr.count == 4 {
                    var depth = pr.map { $0.1 }.reduce(0, +) / 4
                    let nz = f.map { ndc(vv[$0]).z }.reduce(0, +) / 4
                    if t >= 25 { depth = nz }
                    solids.append(Poly(pts: pr.map { $0.0 }, depth: depth, fill: rgba(base, oa), stroke: rgba(edge, oa), lw: 2))
                    if t >= 25 && fullyIn { lowPolys.append((f.map { ndc(vv[$0]) }, nz, base)) }
                }
            }
        }
        if !fullyIn && t >= 16.5 {
            let center = fromWorld(pos + V3(0, 1.0, 0))
            let la = cullK * (1 - ease(t, 19.6, 20.2))
            switch o.label {
            case "C": objLabels.append(("절두체 밖 → 컬링", center, red, la))
            case "D": objLabels.append(("카메라 뒤 w ≤ 0 → 컬링", center, red, la))
            case "F": objLabels.append(("경계에서 절단(Clipping)", fromWorld(pos + V3(0, 1.2, 0)), (240, 170, 90), la))
            default: break
            }
        }
    }
    for p in ghosts.sorted(by: { $0.depth > $1.depth }) { fillPoly(ctx, p) }
    for p in solids.sorted(by: { $0.depth > $1.depth }) { fillPoly(ctx, p) }

    // 화소 격자(이산화) 표현
    let pixA = ease(t, 27.6, 28.6)
    let scrPts = nC.compactMap(proj)
    if pixA > 0 && scrPts.count == 4 {
        let xs = scrPts.map { $0.x }, ys = scrPts.map { $0.y }
        let rect = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        let low = CGContext(data: nil, width: lowW, height: lowH, bitsPerComponent: 8, bytesPerRow: lowW * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        low.setShouldAntialias(false)
        low.setFillColor(rgba((8, 10, 18), 1)); low.fill(CGRect(x: 0, y: 0, width: lowW, height: lowH))
        for (pts, _, c) in lowPolys.sorted(by: { $0.1 > $1.1 }) {
            let pp = pts.map { CGPoint(x: ($0.x + 1) / 2 * Double(lowW), y: ($0.y + 1) / 2 * Double(lowH)) }
            low.beginPath(); low.addLines(between: pp); low.closePath()
            low.setFillColor(rgba(c, 1)); low.fillPath()
        }
        if let img = low.makeImage() {
            ctx.saveGState()
            ctx.setAlpha(pixA)
            ctx.interpolationQuality = .none
            ctx.draw(img, in: rect)
            ctx.restoreGState()
        }
        ctx.setStrokeColor(rgba((255, 255, 255), 0.12 * pixA)); ctx.setLineWidth(1)
        for i in 0...lowW {
            let x = rect.minX + rect.width * Double(i) / Double(lowW)
            ctx.beginPath(); ctx.move(to: CGPoint(x: x, y: rect.minY)); ctx.addLine(to: CGPoint(x: x, y: rect.maxY)); ctx.strokePath()
        }
        for j in 0...lowH {
            let y = rect.minY + rect.height * Double(j) / Double(lowH)
            ctx.beginPath(); ctx.move(to: CGPoint(x: rect.minX, y: y)); ctx.addLine(to: CGPoint(x: rect.maxX, y: y)); ctx.strokePath()
        }
    }

    // 절두체 / NDC 상자 모서리
    if frA > 0 {
        let c = rgba((120, 210, 245), 0.85 * frA)
        for i in 0..<4 {
            line3(nD[i], nD[(i + 1) % 4], c, 2.5)
            line3(fD[i], fD[(i + 1) % 4], c, 2.5)
            line3(nD[i], fD[i], c, 2.5)
        }
        let apexA = frA * (1 - ease(t, 20.0, 20.6))
        if apexA > 0 {
            for i in 0..<4 { line3(V3(0, 0, 0), nD[i], rgba((120, 210, 245), 0.6 * apexA), 2, dash: true) }
        }
        let nfA = frA * (1 - ease(t, 20.0, 20.6))
        label3("near", (nD[0] + nD[1]) * 0.5, (120, 210, 245), nfA, size: 24, dy: -34)
        label3("far", (fD[2] + fD[3]) * 0.5, (120, 210, 245), nfA, size: 24, dy: 24)
        let ndcA = morph * (1 - flat)
        label3("NDC  x, y ∈ [−1, 1] · z ∈ [0, 1]", V3(0, hhN, -zNear - boxL / 2), (180, 160, 250), ndcA, size: 26, dy: 34)
    }

    // 좌표축
    func axes(_ o: V3, _ x: V3, _ y: V3, _ z: V3, _ a: Double, _ lw: Double, _ names: [String]) {
        guard a > 0 else { return }
        let cols: [RGB] = [(240, 90, 90), (110, 220, 120), (90, 150, 250)]
        for (i, e) in [x, y, z].enumerated() {
            line3(o, e, rgba(cols[i], a), lw)
            if let p = proj(e) { drawText(ctx, names[i], p.x + 14, p.y + 4, 24, rgba(cols[i], a), font: fontMono, anchor: 0) }
        }
    }
    let localA = 1 - ease(t, 8.6, 9.6)
    if localA > 0, let hero = objects.first {
        let (s, ry, pos) = modelParams(hero, t)
        let L = 1.0
        axes(fromWorld(modelApply(V3(0, 0, 0), s, ry, pos)),
             fromWorld(modelApply(V3(L, 0, 0), s, ry, pos)),
             fromWorld(modelApply(V3(0, L, 0), s, ry, pos)),
             fromWorld(modelApply(V3(0, 0, L), s, ry, pos)), localA, 3, ["x", "y", "z"])
        if let o = proj(fromWorld(pos)) {
            let la = 1 - ease(t, 5.0, 5.6)
            if la > 0 {
                ctx.setFillColor(rgba((255, 255, 255), la))
                ctx.fillEllipse(in: CGRect(x: o.x - 6, y: o.y - 6, width: 12, height: 12))
                drawText(ctx, "원점 (0, 0, 0)", o.x - 18, o.y - 34, 26, rgba((255, 255, 255), la * ease(t, 2.6, 3.2)), anchor: 1)
            }
        }
    }
    let worldA = ease(t, 5.0, 6.5) * (1 - ease(t, 13.5, 14.5))
    axes(fromWorld(V3(0, 0, 0)), fromWorld(V3(2.2, 0, 0)), fromWorld(V3(0, 2.2, 0)), fromWorld(V3(0, 0, 2.2)), worldA, 3.5, ["X", "Y", "Z"])
    label3("세계 원점", fromWorld(V3(0, 0, 0)), (230, 230, 240), worldA * ease(t, 6.0, 6.8), size: 24, dy: -40)

    // 관찰자(카메라) 아이콘
    let camA = fadeOthers * (1 - ease(t, 24.6, 25.4))
    if camA > 0 {
        let e = camEye
        let fr = camF * 1.6, rr = camR * 0.8, uu = camU * 0.48
        let cs = [e + fr + rr + uu, e + fr - rr + uu, e + fr - rr - uu, e + fr + rr - uu].map(rigid)
        let ed = rigid(e)
        let c = rgba((255, 230, 150), camA)
        for i in 0..<4 { line3(ed, cs[i], c, 2.5); line3(cs[i], cs[(i + 1) % 4], c, 2.5) }
        line3(cs[0], cs[1], rgba((255, 230, 150), camA), 5)
        let camLabel = t < 14 ? "관찰자(카메라)" : "관찰자 = 원점"
        label3(camLabel, rigid(e + camU * 1.1), (255, 230, 150), camA * (1 - ease(t, 19.5, 20.2)), size: 24)
    }
    let camAxA = ease(t, 13.5, 14.5) * (1 - ease(t, 17.5, 18.5))
    if camAxA > 0 {
        let e = camEye
        axes(fromWorld(e), fromWorld(e + camR * 1.6), fromWorld(e + camU * 1.6), fromWorld(e - camF * 1.6), camAxA, 3, ["x", "y", "z"])
        if let p = proj(fromWorld(e + camF * 2.6)) {
            drawText(ctx, "시선 −Z", p.x, p.y + 12, 24, rgba((90, 150, 250), camAxA))
        }
        line3(fromWorld(e), fromWorld(e + camF * 2.4), rgba((90, 150, 250), camAxA), 2, dash: true)
    }
    for (s, p, c, a) in objLabels { label3(s, p, c, a, size: 24) }

    // 화면 공간 좌표 표기
    if pixA > 0 && scrPts.count == 4 {
        let xs = scrPts.map { $0.x }, ys = scrPts.map { $0.y }
        drawText(ctx, "(0, 0)", xs.min()!, ys.max()! + 14, 26, rgba((230, 120, 200), pixA), font: fontMono, anchor: 0)
        drawText(ctx, "(1920, 1080)", xs.max()!, ys.min()! - 38, 26, rgba((230, 120, 200), pixA), font: fontMono, anchor: 1)
    }

    // 상단 단계 표시
    let stage = min(5, Int(t / 5))
    let pillSize = 26.0, pad = 22.0, gap = 44.0
    let widths = stageNames.map { textWidth($0, pillSize, fontBold) + pad * 2 }
    let total = widths.reduce(0, +) + gap * Double(stageNames.count - 1)
    var x = (Wd - total) / 2
    let pillY = Hd - 92
    for (i, name) in stageNames.enumerated() {
        let rect = CGRect(x: x, y: pillY, width: widths[i], height: 48)
        if i == stage {
            roundRect(ctx, rect, 24, fill: rgba(stageColors[i], 0.95))
            drawText(ctx, name, rect.midX, pillY + 15, pillSize, rgba((12, 14, 22), 1))
        } else if i < stage {
            roundRect(ctx, rect, 24, fill: rgba(stageColors[i], 0.22), stroke: rgba(stageColors[i], 0.5))
            drawText(ctx, name, rect.midX, pillY + 15, pillSize, rgba((230, 230, 240), 0.8))
        } else {
            roundRect(ctx, rect, 24, fill: nil, stroke: rgba((140, 150, 175), 0.45))
            drawText(ctx, name, rect.midX, pillY + 15, pillSize, rgba((150, 160, 185), 0.6))
        }
        if i < stageNames.count - 1 {
            drawText(ctx, "→", rect.maxX + gap / 2, pillY + 14, 26, rgba((150, 160, 185), 0.7))
        }
        x += widths[i] + gap
    }
    let local = t - Double(stage) * 5
    let fa = ease(local, 0.1, 0.6) * (stage == 5 ? 1 : 1 - ease(local, 4.6, 5.0))
    drawText(ctx, formulas[stage], Wd / 2, Hd - 150, 30, rgba(stageColors[stage], fa), font: fontMono)

    // 자막
    for (a, b, text) in subtitles where t >= a && t < b {
        let sa = ease(t, a, a + 0.25) * (1 - ease(t, b - 0.25, b))
        let lines = text.components(separatedBy: "\n")
        let size = 40.0, lh = 58.0
        let w = lines.map { textWidth($0, size, fontMed) }.max()! + 64
        let h = lh * Double(lines.count) + 26
        let bottom = 40.0
        roundRect(ctx, CGRect(x: (Wd - w) / 2, y: bottom, width: w, height: h), 14, fill: rgba((0, 0, 0), 0.62 * sa))
        for (i, l) in lines.enumerated() {
            let y = bottom + h - 13 - lh * Double(i + 1) + 16
            drawText(ctx, l, Wd / 2, y, size, rgba((255, 255, 255), sa), font: fontMed)
        }
    }

    // 시작/끝 페이드
    let fade = max(1 - ease(t, 0, 0.5), ease(t, 29.5, 30.0))
    if fade > 0 { ctx.setFillColor(rgba((0, 0, 0), fade)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H)) }
}

func makeContext() -> CGContext {
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)
    return ctx
}

let args = CommandLine.arguments
if args.count >= 4 && args[1] == "png" {
    let ctx = makeContext()
    renderFrame(ctx, Double(args[2])!)
    let url = URL(fileURLWithPath: args[3]) as CFURL
    let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
} else if args.count >= 2 && args[1] == "render" {
    let ctx = makeContext()
    let out = FileHandle.standardOutput
    let frames = Int(DURATION * FPS)
    for i in 0..<frames {
        renderFrame(ctx, Double(i) / FPS)
        out.write(Data(bytesNoCopy: ctx.data!, count: W * H * 4, deallocator: .none))
        if i % 90 == 0 { FileHandle.standardError.write("frame \(i)/\(frames)\n".data(using: .utf8)!) }
    }
} else {
    FileHandle.standardError.write("usage: render | png <seconds> <path>\n".data(using: .utf8)!)
    exit(1)
}
