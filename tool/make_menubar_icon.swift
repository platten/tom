#!/usr/bin/env swift
// Renders the TOM menu-bar mark — the Duet colon as a monochrome template —
// into a macOS imageset directory:
//
//   swift tool/make_menubar_icon.swift app/macos/Runner/Assets.xcassets/MenuBarMark.imageset
//
// Writes menubar-mark.png (1x, 18px) and menubar-mark@2x.png (2x, 36px),
// which is exactly what that imageset's Contents.json references. The mark
// is the app icon's colon — the two stacked glass spheres — flattened to two
// filled circles in pure alpha, so the menu bar tints it like any template:
// light in dark mode, dark in light, no redraw. Regenerate after changing the
// drawing below; the catalog picks the files up without manifest edits.
//
// Geometry keeps the app icon's colon proportions (see make_icon.swift): the
// pair holds the same center-to-center-to-diameter ratio (≈1.35 against the
// icon's 1.33) with ~10% margins top and bottom, so the menu-bar mark and
// the Dock icon read as the same mark at any size.
import AppKit

let args = CommandLine.arguments
guard args.count == 2 else {
  FileHandle.standardError.write(
    Data("usage: make_menubar_icon.swift <MenuBarMark.imageset directory>\n".utf8))
  exit(1)
}
let outDir = URL(fileURLWithPath: args[1], isDirectory: true)

// One canvas at two scales: 18pt is the standard status-item size; @2x keeps
// it crisp on Retina.
let canvases: [(name: String, side: Int)] = [
  ("menubar-mark.png", 18),
  ("menubar-mark@2x.png", 36),
]

func renderPNG(_ side: Int) -> Data? {
  guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
  ) else { return nil }

  let s = CGFloat(side)
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

  // The Duet colon, monochrome: two filled circles, template black. The
  // system recolors the whole shape from the alpha channel — the color here
  // is only what a non-template consumer would see.
  NSColor.black.setFill()
  let radius = 0.17 * s
  for centerY in [0.27 * s, 0.73 * s] {
    NSBezierPath(
      ovalIn: NSRect(x: s / 2 - radius, y: centerY - radius,
                     width: 2 * radius, height: 2 * radius)).fill()
  }

  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])
}

for (name, side) in canvases {
  guard let data = renderPNG(side) else {
    FileHandle.standardError.write(Data("render failed at \(side)px\n".utf8))
    exit(1)
  }
  let url = outDir.appendingPathComponent(name)
  do {
    try data.write(to: url)
  } catch {
    FileHandle.standardError.write(
      Data("write failed for \(url.path): \(error)\n".utf8))
    exit(1)
  }
  print("wrote \(name) (\(side)px)")
}