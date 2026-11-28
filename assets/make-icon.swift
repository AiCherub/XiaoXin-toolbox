// Draws the ThinkBook Toolbox app icon (1024x1024 PNG) with CoreGraphics.
//   swift assets/make-icon.swift assets/AppIcon-1024.png
// Original artwork: a graphite squircle, a laptop outline and three control sliders.
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png"
let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [r / 255, g / 255, b / 255, a])!
}
func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

// Background squircle (macOS icon grid: 824pt body inside 1024 canvas)
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = rounded(body, 185)

// soft drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0, 0, 0, 0.35))
ctx.addPath(bodyPath); ctx.setFillColor(rgb(30, 33, 40)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [rgb(58, 64, 78), rgb(24, 27, 34)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
// subtle top sheen
let sheen = CGGradient(colorsSpace: cs, colors: [rgb(255, 255, 255, 0.10), rgb(255, 255, 255, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 600), options: [])
ctx.restoreGState()

// Laptop (shifted down so the whole drawing sits optically centred)
ctx.translateBy(x: 0, y: -30)

// Laptop: screen
let screen = CGRect(x: 232, y: 392, width: 560, height: 372)
ctx.addPath(rounded(screen, 40))
ctx.setFillColor(rgb(236, 239, 244)); ctx.fillPath()
let panel = screen.insetBy(dx: 26, dy: 26)
ctx.addPath(rounded(panel, 18))
let panelGrad = CGGradient(colorsSpace: cs, colors: [rgb(28, 32, 42), rgb(16, 18, 24)] as CFArray, locations: [0, 1])!
ctx.saveGState(); ctx.clip()
ctx.drawLinearGradient(panelGrad, start: CGPoint(x: 512, y: panel.maxY), end: CGPoint(x: 512, y: panel.minY), options: [])
ctx.restoreGState()

// Laptop: base / keyboard deck
let base = CGMutablePath()
base.move(to: CGPoint(x: 168, y: 362))
base.addLine(to: CGPoint(x: 856, y: 362))
base.addQuadCurve(to: CGPoint(x: 820, y: 318), control: CGPoint(x: 852, y: 322))
base.addLine(to: CGPoint(x: 204, y: 318))
base.addQuadCurve(to: CGPoint(x: 168, y: 362), control: CGPoint(x: 172, y: 322))
base.closeSubpath()
ctx.addPath(base); ctx.setFillColor(rgb(214, 219, 227)); ctx.fillPath()
ctx.addPath(rounded(CGRect(x: 160, y: 362, width: 704, height: 22), 11))
ctx.setFillColor(rgb(236, 239, 244)); ctx.fillPath()
ctx.addPath(rounded(CGRect(x: 452, y: 362, width: 120, height: 12), 6))
ctx.setFillColor(rgb(190, 196, 206)); ctx.fillPath()

// Sliders on the screen: battery green, power orange, backlight blue
let accents = [rgb(64, 214, 140), rgb(255, 159, 67), rgb(94, 168, 255)]
let knobX: [CGFloat] = [0.72, 0.38, 0.58]
let trackL = panel.minX + 52, trackR = panel.maxX - 52
for i in 0..<3 {
    let y = panel.maxY - 72 - CGFloat(i) * 88
    // track
    ctx.addPath(rounded(CGRect(x: trackL, y: y - 9, width: trackR - trackL, height: 18), 9))
    ctx.setFillColor(rgb(255, 255, 255, 0.16)); ctx.fillPath()
    // filled part
    let kx = trackL + (trackR - trackL) * knobX[i]
    ctx.addPath(rounded(CGRect(x: trackL, y: y - 9, width: kx - trackL, height: 18), 9))
    ctx.setFillColor(accents[i]); ctx.fillPath()
    // knob
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 8, color: rgb(0, 0, 0, 0.5))
    ctx.addEllipse(in: CGRect(x: kx - 26, y: y - 26, width: 52, height: 52))
    ctx.setFillColor(rgb(250, 251, 253)); ctx.fillPath()
    ctx.restoreGState()
}

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
