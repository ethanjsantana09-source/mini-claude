import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Pixel art as text. Canvas is 16 wide x 20 tall: rows 0-3 are headroom for the question mark,
// rows 4-19 the 16x16 character area. The mascot itself sits on rows 6-13 of that area;
// rows above/beside it are for props, and the last rows leave room for the bob.
public let spriteWidth = 16
public let spriteHeight = 20
let askRows = 4

struct Layer {
    var at: Int  // first character row (0-15) this layer covers
    var rows: [String]
}

// MARK: palette
// Fixed letters, plus A/a = the pose's accent pair. Lowercase r/y/u = confetti (never outlined).
// `w` is the white sticker edge added automatically around every silhouette.
typealias RGB = (UInt8, UInt8, UInt8)
let palette: [Character: RGB] = [
    "K": (0x00, 0x00, 0x00), "B": (0xd9, 0x77, 0x57), "S": (0xa8, 0x55, 0x3b), "O": (0xf0, 0xa8, 0x8c),
    "W": (0xff, 0xff, 0xff), "w": (0xff, 0xff, 0xff), "D": (0x8a, 0x5a, 0x3b),
    "Y": (0xfa, 0xcc, 0x15), "U": (0x60, 0xa5, 0xfa), "R": (0xe5, 0x48, 0x4d), "G": (0x4a, 0xde, 0x80),
    "g": (0xd7, 0xf5, 0xef), "r": (0xe5, 0x48, 0x4d), "y": (0xfa, 0xcc, 0x15), "u": (0x60, 0xa5, 0xfa),
]
let noOutline: Set<Character> = ["r", "y", "u"]

let accents: [Pose: (RGB, RGB)] = [
    .idle: ((0x9c, 0xa3, 0xaf), (0x4b, 0x55, 0x63)),
    .sleeping: ((0x93, 0xc5, 0xfd), (0x3b, 0x82, 0xf6)),
    .thinking: ((0x9c, 0xa3, 0xaf), (0x4b, 0x55, 0x63)),
    .celebrate: ((0xfa, 0xcc, 0x15), (0xb8, 0x86, 0x0b)),
    .oops: ((0x93, 0xc5, 0xfd), (0x3b, 0x82, 0xf6)),
    .researching: ((0x3b, 0x82, 0xf6), (0x1e, 0x40, 0xaf)),
    .reading: ((0xa0, 0x62, 0x2d), (0x6b, 0x3e, 0x1a)),
    .testing: ((0x22, 0xc5, 0x5e), (0x15, 0x80, 0x3d)),
    .shipping: ((0xd6, 0xa1, 0x5a), (0x9a, 0x6a, 0x2c)),
    .building: ((0xfa, 0xcc, 0x15), (0xb8, 0x86, 0x0b)),
    .terminal: ((0x37, 0x41, 0x51), (0x1f, 0x29, 0x37)),
    .designing: ((0xec, 0x48, 0x99), (0x9d, 0x17, 0x4d)),
    .writing: ((0x8b, 0x5c, 0xf6), (0x5b, 0x21, 0xb6)),
    .gaming: ((0x3b, 0x3f, 0x4a), (0x1c, 0x1f, 0x26)),
    .app: ((0x2b, 0xb3, 0xa3), (0x17, 0x69, 0x5f)),
    .coding: ((0x2b, 0xb3, 0xa3), (0x17, 0x69, 0x5f)),
    .delegating: ((0x9c, 0xa3, 0xaf), (0x4b, 0x55, 0x63)),
    .walking: ((0x9c, 0xa3, 0xaf), (0x4b, 0x55, 0x63)),
    .jumping: ((0xfa, 0xcc, 0x15), (0xb8, 0x86, 0x0b)),
]
let askColors: [Ask: RGB] = [
    .permission: (0xfa, 0xcc, 0x15), .question: (0x60, 0xa5, 0xfa), .reminder: (0xb0, 0xb7, 0xc3),
]

// MARK: body
// Wide terracotta block, four legs with a wider gap in the middle. Side nubs and eyes are separate layers.
let body = Layer(at: 6, rows: [
    "...BBBBBBBBB....",
    "...BBBBBBBBB....",
    "...BBBBBBBBB....",
    "...BBBBBBBBB....",
    "...BBBBBBBBB....",
])
let standardLegs = Layer(at: 12, rows: ["...B.B...B.B....", "...B.B...B.B...."])

enum Face { case normal, blink, up, down, happy, closed, worried }
let faces: [Face: Layer] = [
    .normal: Layer(at: 8, rows: ["....K.....K....."]),
    .blink: Layer(at: 8, rows: ["....S.....S....."]),
    .up: Layer(at: 7, rows: ["....K.....K....."]),
    .down: Layer(at: 8, rows: ["....K.....K....."]),
    .happy: Layer(at: 7, rows: ["....K.....K.....", "...K.K...K.K...."]),
    .closed: Layer(at: 8, rows: ["...KK.....KK...."]),
    .worried: Layer(at: 8, rows: ["....K.....K.....", "................", "......KKK......."]),
]

let armsDown = Layer(at: 8, rows: ["..B.........B...", "..B.........B..."])
let armLeft = Layer(at: 8, rows: ["..B.............", "..B............."])
let armsUp = Layer(at: 4, rows: ["..B.........B...", "..B.........B...", "..B.........B..."])

struct PoseArt {
    var face: Face
    var layers: [Layer]
    var alt: [Layer]? = nil  // replaces `layers` on odd frames, for prop animation
    var bobs = true
    var legs: Layer? = standardLegs
    var framePeriod = 0.5
}

let art: [Pose: PoseArt] = [
    // display-only: the runner mini landing on a button it just pressed
    .jumping: PoseArt(face: .happy, layers: [armsUp], bobs: false),
    // display-only: used while the widget roams between corners; nubs and legs swing alternately
    .walking: PoseArt(face: .normal,
        layers: [Layer(at: 7, rows: ["............B...", "............B...", "..B.............", "..B............."]),
                 Layer(at: 12, rows: ["...B.B...B.B....", "...B.....B......"])],
        alt: [Layer(at: 7, rows: ["..B.............", "..B.............", "............B...", "............B..."]),
              Layer(at: 12, rows: ["...B.B...B.B....", ".....B.....B...."])],
        legs: nil, framePeriod: 0.15),
    .idle: PoseArt(face: .normal, layers: [armsDown]),
    .sleeping: PoseArt(face: .closed, layers: [armsDown, Layer(at: 1, rows: [
        "...........AAAA.", ".............A..", "............A...", "...........AAAA."])],
        alt: [armsDown, Layer(at: 2, rows: ["............AAA.", ".............A..", "............AAA."])],
        bobs: false),
    .thinking: PoseArt(face: .up, layers: [armsDown, Layer(at: 4, rows: ["...........K.K.."])],
        alt: [armsDown, Layer(at: 4, rows: ["...........K.K.K"])]),
    .celebrate: PoseArt(face: .happy, layers: [armsUp, Layer(at: 1, rows: [
        "..r.........u...", "y.............r.", "....u.......y..."])],
        alt: [armsUp, Layer(at: 1, rows: ["u..........y....", "...r..........u.", ".y...........r.."])]),
    .oops: PoseArt(face: .worried, layers: [armsDown, Layer(at: 3, rows: ["..U.............", ".UUU............", ".UUU............"])]),
    .researching: PoseArt(face: .normal, layers: [armLeft, Layer(at: 3, rows: [
        "............KKK.",
        "...........KggWK",
        "...........KgggK",
        "...........KgggK",
        "............KKK.",
        "............a...",
        "............B...",
    ])]),
    .reading: PoseArt(face: .normal, layers: [Layer(at: 9, rows: [
        "..KKKKKKKKKKKK..",
        ".BKWWWWKKWWWWKB.",
        ".BKWAAWKKWAAWKB.",
        "..KAAAAKKAAAAK..",
    ])], bobs: false),
    .testing: PoseArt(face: .normal, layers: [armLeft, Layer(at: 1, rows: [
        "............W...",
        "..............W.",
        "............KKK.",
        "............KWK.",
        "............KWK.",
        "............KAK.",
        "............KAK.",
        "............KAK.",
        ".............K..",
    ])], alt: [armLeft, Layer(at: 1, rows: [
        ".............W..",
        "............W...",
        "............KKK.",
        "............KWK.",
        "............KAK.",
        "............KAK.",
        "............KAK.",
        "............KAK.",
        ".............K..",
    ])]),
    .shipping: PoseArt(face: .happy, layers: [Layer(at: 9, rows: [
        "...KKKKKKKKKK...",
        "..BKAAAaaAAAKB..",
        "..BKAAAaaAAAKB..",
        "...KAAAaaAAAK...",
        "...KKKKKKKKKK...",
    ])]),
    .building: PoseArt(face: .normal, layers: [armsDown, Layer(at: 3, rows: [
        ".....KKKKK......",
        "....KAAAAAK.....",
        "...KAAaAAAAK....",
        ".KKKKKKKKKKKKK..",
    ])]),
    .terminal: PoseArt(face: .normal, layers: [Layer(at: 9, rows: [
        "....KKKKKKKK....",
        "...BKaGaaaaKB...",
        "...BKaaGaaaKB...",
        "....KaGaGGaK....",
        "....KKKKKKKK....",
    ])], alt: [Layer(at: 9, rows: [
        "....KKKKKKKK....",
        "...BKaGaaaaKB...",
        "...BKaaGaaaKB...",
        "....KaGaaaaK....",
        "....KKKKKKKK....",
    ])]),
    .designing: PoseArt(face: .normal, layers: [Layer(at: 1, rows: [
        ".............A..",
        "............AAA.",
        "............AAA.",
        "............KaK.",
        ".............D..",
        ".............D..",
        ".............D..",
        "DYD..........D..",
        "DUDB........BD..",
        ".DR.............",
    ])]),
    .writing: PoseArt(face: .normal, layers: [Layer(at: 2, rows: [
        "..............AA",
        ".............AAa",
        "............AAa.",
        "............Aa..",
        "............a...",
        "...........a....",
        "................",
        "...KKKKKKKKKK...",
        "..BKWWWWWWWWKB..",
        "...KWaaaaWWWK...",
        "...KKKKKKKKKK...",
    ])]),
    .gaming: PoseArt(face: .happy, layers: [Layer(at: 9, rows: [
        ".KKKKKKKKKKKKK..",
        ".KAWAAAAAAARAK..",
        ".KWWWAAAAAUAYK..",
        ".KAWAKKKKKAGAK..",
        "..KKK.....KKK...",
    ])], alt: [Layer(at: 9, rows: [
        ".KKKKKKKKKKKKK..",
        ".KAWAAAAAAAAAK..",
        ".KWWWAAAAAUAYK..",
        ".KAWAKKKKKAGAK..",
        "..KKK.....KKK...",
    ])]),
    .app: PoseArt(face: .normal, layers: [Layer(at: 4, rows: [
        "...........KKKKK",
        "...........KgggK",
        "...........KAAgK",
        "...........KgAgK",
        "...........KgggK",
        "...........KKKKK",
        ".............K..",
        "..BaaaaaB....K..",
        "DDDDDDDDDDDDDDDD",
    ])], alt: [Layer(at: 4, rows: [
        "...........KKKKK",
        "...........KgggK",
        "...........KAAgK",
        "...........KAAgK",
        "...........KgggK",
        "...........KKKKK",
        ".............K..",
        "...BaaaaaB...K..",
        "DDDDDDDDDDDDDDDD",
    ])], bobs: false),
    .coding: PoseArt(face: .normal, layers: [Layer(at: 9, rows: [
        "....KKKKKKKK....",
        "....KgAAgggK....",
        "....KggggggK....",
        "..BKKKKKKKKKKB..",
        "...KaaaaaaaaK...",
    ])], alt: [Layer(at: 9, rows: [
        "....KKKKKKKK....",
        "....KgAAAAgK....",
        "....KggggggK....",
        "..BKKKKKKKKKKB..",
        "...KaaaaaaaaK...",
    ])]),
    // holds a tiny white silhouette of itself
    .delegating: PoseArt(face: .happy, layers: [armsDown, Layer(at: 9, rows: [
        ".....WWWWW......",
        "....WWKWKWW.....",
        ".....WWWWW......",
        ".....W.W.W......",
    ])]),
]

func askLayer(_ ask: Ask) -> [String] {
    var rows = [
        "......QQQQ......",
        ".....QQ..QQ.....",
        ".........QQ.....",
        "........QQ......",
        ".......QQ.......",
        "................",
        ".......QQ.......",
    ]
    if ask == .permission {  // tiny padlock beside the question mark
        rows[2] = ".........QQ.KKK."
        rows[3] = "........QQ..K.K."
        rows[4] = ".......QQ..QQQQQ"
        rows[5] = "...........QQKQQ"
        rows[6] = ".......QQ..QQQQQ"
    }
    return rows
}

// MARK: rendering

/// Bob periods in seconds; the permission question mark (and its mini) bounce fastest.
func bobPeriod(_ ask: Ask?) -> Double {
    switch ask {
    case .permission: return 0.25
    case .question: return 0.5
    case .reminder: return 1.0
    case nil: return 0.5
    }
}

/// Renders one frame as RGBA pixels (row-major, 16x24).
public func renderRGBA(_ d: Display, t: Double) -> [UInt8] {
    let a = art[d.pose]!
    let frame = Int(t / a.framePeriod) % 2
    let askUp = d.ask.map { Int(t / bobPeriod($0)) % 2 == 1 } ?? false
    let charDown = (a.bobs || d.ask == .permission) && Int(t / (d.ask == nil ? a.framePeriod : bobPeriod(d.ask))) % 2 == 1

    var grid = [[Character]](repeating: [Character](repeating: ".", count: spriteWidth), count: spriteHeight)
    func draw(_ rows: [String], at top: Int) {
        for (r, row) in rows.enumerated() {
            let y = top + r
            guard y >= 0, y < spriteHeight else { continue }
            for (x, ch) in row.enumerated() where ch != "." && x < spriteWidth { grid[y][x] = ch }
        }
    }
    let charTop = askRows + (charDown ? 1 : 0)
    let blinking = a.face == .normal && t.truncatingRemainder(dividingBy: 4) < 0.15
    draw(body.rows, at: charTop + body.at)
    if let legs = a.legs { draw(legs.rows, at: charTop + legs.at) }
    let face = faces[blinking ? .blink : a.face]!
    draw(face.rows, at: charTop + face.at)
    for l in (frame == 1 ? a.alt ?? a.layers : a.layers) { draw(l.rows, at: charTop + l.at) }
    if let ask = d.ask { draw(askLayer(ask), at: askUp ? 0 : 1) }

    // Sticker edge: transparent pixels touching a coloured pixel turn white, like the reference mascot.
    let src = grid
    for y in 0..<spriteHeight {
        for x in 0..<spriteWidth where src[y][x] == "." {
            let touches = [(0, 1), (0, -1), (1, 0), (-1, 0)].contains { dx, dy in
                let nx = x + dx, ny = y + dy
                guard nx >= 0, ny >= 0, nx < spriteWidth, ny < spriteHeight else { return false }
                let c = src[ny][nx]
                return c != "." && c != "w" && !noOutline.contains(c)
            }
            if touches { grid[y][x] = "w" }
        }
    }

    let (accent, accentDark) = accents[d.pose]!
    var out = [UInt8](repeating: 0, count: spriteWidth * spriteHeight * 4)
    for y in 0..<spriteHeight {
        for x in 0..<spriteWidth {
            let ch = grid[y][x]
            let rgb: RGB?
            switch ch {
            case ".": rgb = nil
            case "A": rgb = accent
            case "a": rgb = accentDark
            case "Q": rgb = d.ask.flatMap { askColors[$0] }
            default: rgb = palette[ch]
            }
            guard let c = rgb else { continue }
            let i = (y * spriteWidth + x) * 4
            out[i] = c.0; out[i + 1] = c.1; out[i + 2] = c.2; out[i + 3] = 255
        }
    }
    return out
}

public func renderImage(_ d: Display, t: Double) -> CGImage {
    let data = Data(renderRGBA(d, t: t)) as CFData
    return CGImage(
        width: spriteWidth, height: spriteHeight, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: spriteWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: data)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

func pngData(_ img: CGImage) -> Data {
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

/// A static HTML sheet of every pose and question-mark variant, each animating between its two frames.
public func previewHTML() -> String {
    func cell(_ d: Display, _ label: String) -> String {
        let f0 = pngData(renderImage(d, t: 0.1)).base64EncodedString()
        let f1 = pngData(renderImage(d, t: 0.6)).base64EncodedString()
        return """
        <figure><div class="sp"><img src="data:image/png;base64,\(f0)"><img class="b" src="data:image/png;base64,\(f1)"></div>
        <figcaption>\(label)</figcaption></figure>
        """
    }
    let poses = Pose.allCases.map { cell(Display(pose: $0, ask: nil), $0.rawValue) }.joined()
    let asks = Ask.allCases.map { cell(Display(pose: .terminal, ask: $0), "? " + $0.rawValue) }.joined()
    let sizes = [1, 2, 3].map { s in
        "<figure><img style=\"width:\(16 * s)px\" src=\"data:image/png;base64,\(pngData(renderImage(Display(pose: .gaming, ask: .question), t: 0.1)).base64EncodedString())\"><figcaption>\(s)x</figcaption></figure>"
    }.joined()
    return """
    <!doctype html><meta charset="utf-8"><title>Mini Claude poses</title>
    <style>
    body{font:13px -apple-system,system-ui,sans-serif;margin:24px;background:#2b3039;color:#e8e2d6}
    body.dark{background:#f4f1ea;color:#2b1d14}
    h2{font-size:14px;margin:24px 0 8px}
    .row{display:flex;flex-wrap:wrap;gap:12px;align-items:flex-end}
    figure{margin:0;text-align:center}
    .sp{position:relative;width:96px;height:120px}
    .sp img,figure>img{position:absolute;left:0;top:0;width:96px;image-rendering:pixelated}
    figure>img{position:static}
    .sp .b{animation:f 1s steps(1) infinite}
    @keyframes f{0%{opacity:0}50%{opacity:1}}
    figcaption{margin-top:4px;opacity:.75}
    button{font:inherit;margin-left:8px}
    </style>
    <h1 style="font-size:18px">Mini Claude: pose sheet <button onclick="document.body.classList.toggle('dark')">toggle light</button></h1>
    <h2>Poses (6x)</h2><div class="row">\(poses)</div>
    <h2>Question mark states</h2><div class="row">\(asks)</div>
    <h2>Real widget sizes</h2><div class="row">\(sizes)</div>
    """
}

/// Every pose (frame 0, then frame 1) plus the three question-mark states, as one PNG.
public func sheetPNG(scale: Int = 6) -> Data {
    let cells = Pose.allCases.map { Display(pose: $0, ask: nil) } + Ask.allCases.map { Display(pose: .terminal, ask: $0) }
    let cw = spriteWidth * scale + 8, ch = spriteHeight * scale + 8
    let ctx = CGContext(data: nil, width: cw * cells.count, height: ch * 2, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.17, green: 0.19, blue: 0.23, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: cw * cells.count, height: ch * 2))
    ctx.interpolationQuality = .none
    for (i, d) in cells.enumerated() {
        for (row, t) in [0.1, 0.6].enumerated() {
            ctx.draw(renderImage(d, t: t), in: CGRect(x: i * cw + 4, y: (1 - row) * ch + 4,
                                                      width: spriteWidth * scale, height: spriteHeight * scale))
        }
    }
    return pngData(ctx.makeImage()!)
}
