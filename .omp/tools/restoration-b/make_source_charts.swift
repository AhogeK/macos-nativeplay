import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let width = 1920
let height = 1080
let output = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : URL(fileURLWithPath: "overlays")

try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func makeContext() -> CGContext {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                     bytesPerRow: 0, space: space,
                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func writePNG(_ image: CGImage, _ name: String) {
    let url = output.appendingPathComponent(name)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else {
        fputs("overlay: destination failed for \(name)\n", stderr)
        exit(1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        fputs("overlay: write failed for \(name)\n", stderr)
        exit(1)
    }
    print("overlay: \(url.path)")
}

func draw(_ text: String, size: CGFloat, x: CGFloat, y: CGFloat, color: NSColor) {
    let font = NSFont(name: "Helvetica", size: size) ?? NSFont.systemFont(ofSize: size)
    (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [
        .font: font, .foregroundColor: color,
    ])
}


func hud(name: String, score: String, target: String, lap: String, x: CGFloat, width panelWidth: CGFloat) {
    let ctx = makeContext()
    ctx.setFillColor(NSColor(calibratedRed: 0.04, green: 0.07, blue: 0.10, alpha: 0.78).cgColor)
    ctx.fill(CGRect(x: x, y: 620, width: panelWidth, height: 250))
    ctx.setFillColor(NSColor.white.cgColor)
    for row in 0..<14 {
        ctx.fill(CGRect(x: x + 30, y: 640 + CGFloat(row) * 12, width: 220, height: 2))
    }
    let graphics = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.current = graphics
    draw(score, size: 52, x: x + 30, y: 780, color: .white)
    draw(target, size: 38, x: x + 30, y: 710, color: NSColor(calibratedWhite: 0.92, alpha: 1))
    draw(lap, size: 30, x: x + 30, y: 660, color: NSColor(calibratedWhite: 0.82, alpha: 1))
    NSGraphicsContext.current = nil
    writePNG(ctx.makeImage()!, name)
}

func ui(name: String, left: String, right: String, leftColor: NSColor, rightColor: NSColor, x: CGFloat) {
    let ctx = makeContext()
    ctx.setFillColor(leftColor.cgColor)
    ctx.fill(CGRect(x: x, y: 560, width: 480, height: 340))
    ctx.setFillColor(rightColor.cgColor)
    ctx.fill(CGRect(x: x + 520, y: 560, width: 480, height: 340))
    let graphics = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.current = graphics
    draw(left, size: 42, x: x + 40, y: 720, color: .white)
    draw(right, size: 42, x: x + 560, y: 720, color: .white)
    draw("SELECT", size: 30, x: x + 40, y: 640, color: NSColor(calibratedWhite: 0.9, alpha: 1))
    NSGraphicsContext.current = nil
    writePNG(ctx.makeImage()!, name)
}

hud(name: "hud_train_overlay.png", score: "SCORE 012345", target: "TARGET 87",
    lap: "LAP 03/12", x: 90, width: 700)
hud(name: "hud_val_overlay.png", score: "SCORE 987654", target: "TARGET 31",
    lap: "LAP 11/12", x: 1120, width: 660)
ui(name: "ui_train_overlay.png", left: "RED MENU", right: "BLUE MENU",
   leftColor: NSColor(calibratedRed: 0.82, green: 0.10, blue: 0.12, alpha: 0.82),
   rightColor: NSColor(calibratedRed: 0.10, green: 0.28, blue: 0.85, alpha: 0.82), x: 120)
ui(name: "ui_val_overlay.png", left: "AMBER MENU", right: "GREEN MENU",
   leftColor: NSColor(calibratedRed: 0.90, green: 0.55, blue: 0.05, alpha: 0.82),
   rightColor: NSColor(calibratedRed: 0.06, green: 0.70, blue: 0.35, alpha: 0.82), x: 260)
