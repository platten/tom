#!/usr/bin/env swift
// Renders the TOM app icon into an macOS iconset directory:
//
//   swift tool/make_icon.swift app/macos/Runner/Assets.xcassets/AppIcon.appiconset
//
// Writes app_icon_{16,32,64,128,256,512,1024}.png, which is exactly what that
// asset catalog's Contents.json references (each size doubles as the next one's
// @2x). Regenerate after changing the drawing below; Xcode picks the files up
// from the catalog without any manifest edits.
import AppKit

let args = CommandLine.arguments
guard args.count == 2 else {
  FileHandle.standardError.write(
    Data("usage: make_icon.swift <AppIcon.appiconset directory>\n".utf8))
  exit(1)
}
let outDir = URL(fileURLWithPath: args[1], isDirectory: true)
let sizes = [16, 32, 64, 128, 256, 512, 1024]

func color(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> NSColor {
  NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255,
          blue: CGFloat(b) / 255, alpha: a)
}

func renderPNG(_ side: Int) -> Data? {
  guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
  ) else { return nil }

  let s = CGFloat(side)
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let ctx = NSGraphicsContext.current!.cgContext

  // The Duet colon: a frost glass sphere above an amber glass sphere on a
  // navy liquid-glass plate — the two people of the 1:1.
  let plate = NSBezierPath(
    roundedRect: NSRect(x: 0, y: 0, width: s, height: s),
    xRadius: s * 0.2237, yRadius: s * 0.2237)

  // Plate: vertical gradient, light top to dark bottom.
  NSGradient(colorsAndLocations:
    (color(52, 65, 85), 0.0),
    (color(27, 36, 52), 0.55),
    (color(12, 17, 29), 1.0),
  )?.draw(in: plate, angle: -90)

  // Top sheen: white at 16% on the top edge, nothing by mid-height.
  ctx.saveGState()
  plate.addClip()
  NSGradient(colors: [color(255, 255, 255, 0.16), color(255, 255, 255, 0)])?
    .draw(in: NSRect(x: 0, y: s / 2, width: s, height: s / 2), angle: -90)
  ctx.restoreGState()

  // Inner edge light: 2 units at the 512 reference, scaled with the canvas.
  let inset = 2.0 / 512.0 * s
  let edge = NSBezierPath(
    roundedRect: NSRect(x: inset, y: inset,
                        width: s - 2 * inset, height: s - 2 * inset),
    xRadius: s * 0.2237 - inset, yRadius: s * 0.2237 - inset)
  color(255, 255, 255, 0.10).setStroke()
  edge.lineWidth = inset
  edge.stroke()

  // One glass sphere at a centre (AppKit y, from the bottom): glow, contact
  // shadow, ball, rim light, specular — in that order.
  func sphere(centerY: CGFloat, stops: [(NSColor, CGFloat)], glow: NSColor,
              glowPeak: CGFloat, glowMid: CGFloat, rim: NSColor,
              rimAlpha: CGFloat, specularAlpha: CGFloat) {
    let cx = s / 2
    let cy = centerY
    let r = 0.12 * s

    // Glow: nothing at 1.47× the radius, three-stop falloff matching the
    // approved mockup (a two-stop linear reads too hot).
    let glowPath = NSBezierPath(
      ovalIn: NSRect(x: cx - 1.47 * r, y: cy - 1.47 * r,
                     width: 2.94 * r, height: 2.94 * r))
    NSGradient(colors: [glow.withAlphaComponent(glowPeak),
                        glow.withAlphaComponent(glowMid),
                        glow.withAlphaComponent(0)],
               atLocations: [0, 0.6, 1],
               colorSpace: NSColorSpace.sRGB)!
      .draw(in: glowPath, relativeCenterPosition: NSPoint(x: 0.5, y: 0.5))

    // Contact shadow: squashed ellipse just under the ball.
    let shadow = NSBezierPath(
      ovalIn: NSRect(x: cx - 0.045 * s,
                     y: cy - r - 0.016 * s - 0.008 * s,
                     width: 0.09 * s, height: 0.016 * s))
    NSGradient(colors: [color(0, 0, 0, 0.40), color(0, 0, 0, 0)])!
      .draw(in: shadow, relativeCenterPosition: NSPoint(x: 0.5, y: 0.5))

    // Ball: radial gradient, light focused at the top-left (36% x, 30% y).
    let ball = NSBezierPath(
      ovalIn: NSRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
    ctx.saveGState()
    ball.addClip()
    NSGradient(colors: stops.map { $0.0 },
               atLocations: stops.map { $0.1 },
               colorSpace: NSColorSpace.sRGB)!
      .draw(fromCenter: NSPoint(x: cx - 0.28 * r, y: cy + 0.40 * r),
            radius: 0, toCenter: NSPoint(x: cx, y: cy), radius: r,
            options: [.drawsAfterEndingLocation])
    ctx.restoreGState()

    // Rim light: soft reflected light near the ball's bottom.
    let rimRect = NSRect(x: cx - 0.029 * s,
                         y: cy - 0.078 * s - 0.0097 * s,
                         width: 0.058 * s, height: 0.0195 * s)
    NSGradient(colors: [rim.withAlphaComponent(rimAlpha),
                        rim.withAlphaComponent(0)])!
      .draw(in: NSBezierPath(ovalIn: rimRect),
            relativeCenterPosition: NSPoint(x: 0.5, y: 0.5))

    // Specular: small highlight at the top-left of the ball.
    let specRect = NSRect(x: cx - 0.039 * s - 0.043 * s,
                          y: cy + 0.047 * s - 0.027 * s,
                          width: 0.086 * s, height: 0.055 * s)
    NSGradient(colors: [NSColor(white: 1, alpha: specularAlpha),
                        NSColor(white: 1, alpha: 0)])!
      .draw(in: NSBezierPath(ovalIn: specRect),
            relativeCenterPosition: NSPoint(x: 0.5, y: 0.5))
  }

  // Frost sphere on top (34% from the top edge), amber below.
  sphere(centerY: 0.66 * s,
         stops: [(color(255, 255, 255), 0.0), (color(234, 240, 248), 0.40),
                 (color(196, 206, 221), 0.75), (color(140, 153, 174), 1.0)],
         glow: color(220, 233, 255), glowPeak: 0.45, glowMid: 0.15,
         rim: color(255, 255, 255),
         rimAlpha: 0.25, specularAlpha: 0.90)
  sphere(centerY: 0.34 * s,
         stops: [(color(255, 233, 200), 0.0), (color(255, 196, 104), 0.35),
                 (color(238, 148, 48), 0.70), (color(166, 92, 16), 1.0)],
         glow: color(255, 181, 77), glowPeak: 0.50, glowMid: 0.18,
         rim: color(255, 217, 160),
         rimAlpha: 0.20, specularAlpha: 0.85)

  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])
}

for side in sizes {
  guard let data = renderPNG(side) else {
    FileHandle.standardError.write(Data("render failed at \(side)px\n".utf8))
    exit(1)
  }
  let url = outDir.appendingPathComponent("app_icon_\(side).png")
  do {
    try data.write(to: url)
  } catch {
    FileHandle.standardError.write(
      Data("write failed for \(url.path): \(error)\n".utf8))
    exit(1)
  }
  print("wrote \(url.lastPathComponent) (\(side)px)")
}
