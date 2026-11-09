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

func renderPNG(_ side: Int) -> Data? {
  guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
  ) else { return nil }

  let s = CGFloat(side)
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

  // macOS icon plates: the tile fills the canvas with ~22% corner radius.
  let tile = NSBezierPath(
    roundedRect: NSRect(x: 0, y: 0, width: s, height: s),
    xRadius: s * 0.2237, yRadius: s * 0.2237)
  NSGradient(
    starting: NSColor(srgbRed: 0.16, green: 0.20, blue: 0.27, alpha: 1),
    ending: NSColor(srgbRed: 0.06, green: 0.08, blue: 0.12, alpha: 1)
  )?.draw(in: tile, angle: -90)

  // A bold "T" lifted slightly above centre, with an amber shelf under it —
  // the meeting record sitting under the tracker's initial.
  let letter = NSAttributedString(string: "T", attributes: [
    .font: NSFont.systemFont(ofSize: s * 0.56, weight: .bold),
    .foregroundColor: NSColor(srgbRed: 0.97, green: 0.98, blue: 0.99, alpha: 1),
  ])
  let textSize = letter.size()
  letter.draw(
    at: NSPoint(x: (s - textSize.width) / 2, y: s * 0.36 - textSize.height / 2))

  let barWidth = s * 0.30, barHeight = s * 0.055
  let shelf = NSBezierPath(
    roundedRect: NSRect(
      x: (s - barWidth) / 2, y: s * 0.185, width: barWidth, height: barHeight),
    xRadius: barHeight / 2, yRadius: barHeight / 2)
  NSColor(srgbRed: 0.95, green: 0.62, blue: 0.22, alpha: 1).setFill()
  shelf.fill()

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
