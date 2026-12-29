// swift scripts/make-icon.swift <output.png>
import AppKit
import CoreText

// Use pixels directly so the source for iconutil is 1024² on 1× and 2× desktops.
let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "icon.png")
let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
                        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

func color(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
  NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
          blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
  NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}

func fill(_ path: NSBezierPath, _ colors: [Int], angle: CGFloat = -90) {
  NSGradient(colors: colors.map { color($0) })!.draw(in: path, angle: angle)
}

func shadow(_ path: NSBezierPath, drop: CGFloat, blur: CGFloat, alpha: CGFloat) {
  context.saveGState()
  context.setShadow(offset: CGSize(width: 0, height: -drop), blur: blur,
                    color: color(0x122D54, alpha).cgColor)
  color(0xFFFFFF).setFill()
  path.fill()
  context.restoreGState()
}

// Continuous corners with an inset matching the silhouette of a Mac app icon.
let tile = NSBezierPath()
tile.move(to: NSPoint(x: 350, y: 100))
tile.line(to: NSPoint(x: 674, y: 100))
tile.curve(to: NSPoint(x: 924, y: 350), controlPoint1: NSPoint(x: 854, y: 100), controlPoint2: NSPoint(x: 924, y: 170))
tile.line(to: NSPoint(x: 924, y: 674))
tile.curve(to: NSPoint(x: 674, y: 924), controlPoint1: NSPoint(x: 924, y: 854), controlPoint2: NSPoint(x: 854, y: 924))
tile.line(to: NSPoint(x: 350, y: 924))
tile.curve(to: NSPoint(x: 100, y: 674), controlPoint1: NSPoint(x: 170, y: 924), controlPoint2: NSPoint(x: 100, y: 854))
tile.line(to: NSPoint(x: 100, y: 350))
tile.curve(to: NSPoint(x: 350, y: 100), controlPoint1: NSPoint(x: 100, y: 170), controlPoint2: NSPoint(x: 170, y: 100))
tile.close()
shadow(tile, drop: 12, blur: 20, alpha: 0.2)
fill(tile, [0xFFFFFF, 0xEDF4FC, 0xD4E2F2], angle: -72)
color(0xFFFFFF, 0.8).setStroke()
tile.lineWidth = 4
tile.stroke()

// Satin stand and a single, gently raised screen.
let foot = rounded(363, 220, 298, 40, 20)
shadow(foot, drop: 10, blur: 14, alpha: 0.32)
fill(rounded(449, 240, 126, 140, 12), [0x748398, 0xB8C6D7, 0xE0E9F2])
fill(foot, [0xFFFFFF, 0xB3C2D5, 0x8799AF])
let bezel = rounded(184, 340, 656, 458, 61)
shadow(bezel, drop: 17, blur: 26, alpha: 0.31)
fill(bezel, [0xFFFFFF, 0xC2D1E3, 0x95A8BE])
let screen = rounded(198, 356, 628, 428, 48)
fill(screen, [0x6FD6FF, 0x1987ED, 0x1559D0], angle: -58)

// Broad curved reflection, clipped to the glass.
context.saveGState()
screen.addClip()
let reflection = NSBezierPath()
reflection.move(to: NSPoint(x: 182, y: 435))
reflection.curve(to: NSPoint(x: 840, y: 746), controlPoint1: NSPoint(x: 510, y: 396),
                 controlPoint2: NSPoint(x: 578, y: 732))
reflection.line(to: NSPoint(x: 840, y: 800))
reflection.line(to: NSPoint(x: 182, y: 800))
reflection.close()
NSGradient(starting: color(0xFFFFFF, 0.16), ending: color(0xFFFFFF, 0))!.draw(in: reflection, angle: 90)
context.restoreGState()

// Center on the actual glyph outlines, independent of the system font's line spacing.
let mark = NSAttributedString(string: "2×", attributes: [
  .font: NSFont.systemFont(ofSize: 246, weight: .bold),
  NSAttributedString.Key(kCTForegroundColorAttributeName as String): NSColor.white.cgColor
])
let line = CTLineCreateWithAttributedString(mark)
let ink = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
context.textMatrix = .identity
context.textPosition = CGPoint(x: (screen.bounds.midX - ink.midX).rounded(),
                               y: (screen.bounds.midY - ink.midY).rounded())
context.setShadow(offset: CGSize(width: 0, height: -5), blur: 9, color: color(0x103F94, 0.25).cgColor)
CTLineDraw(line, context)
NSGraphicsContext.restoreGraphicsState()

guard let raster = context.makeImage(),
      let png = NSBitmapImageRep(cgImage: raster).representation(using: .png, properties: [:]) else {
  FileHandle.standardError.write(Data("图标渲染失败\n".utf8))
  exit(1)
}
try png.write(to: output, options: .atomic)
print("已生成 \(output.path)")
