#!/usr/bin/env swift
// Draws the app icon's PNGs and lists them in the asset catalog. The drawing is the logo of the site
// (static/icon.svg in mobclean-site): change both together, then run app/scripts/app-icon.swift
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The logo on Apple's macOS icon grid: on a 1024 canvas, an 824 rounded square with its shadow.
struct AppIcon: View {
    /// The side of the PNG, in pixels.
    let pixels: CGFloat

    var body: some View {
        let unit = pixels / 1024
        let size = 824 * unit
        RoundedRectangle(cornerRadius: 185.4 * unit, style: .continuous)
            .fill(LinearGradient(stops: [.init(color: hex(0x67e8f9), location: 0), .init(color: hex(0x0ea5e9), location: 0.55),
                                         .init(color: hex(0x0369a1), location: 1)],
                                 startPoint: UnitPoint(x: 0.3, y: 0), endPoint: UnitPoint(x: 0.7, y: 1)))
            .frame(width: size, height: size)
            .overlay { Canvas { context, _ in drawLogo(context, size: size) } }
            .compositingGroup()
            .shadow(color: .black.opacity(0.3), radius: 10 * unit, y: 10 * unit)
            .frame(width: pixels, height: pixels)
    }

    /// The letter and the bubbles, in the SVG's own coordinates.
    private func drawLogo(_ context: GraphicsContext, size: CGFloat) {
        var context = context
        // The SVG's viewBox is 104 wide, and its drawing is translate(16 16) scale(1.125).
        context.scaleBy(x: size / 104, y: size / 104)
        context.translateBy(x: 16, y: 16)
        context.scaleBy(x: 1.125, y: 1.125)

        var letter = Path()
        for x: CGFloat in [12, 30] {
            letter.move(to: CGPoint(x: x, y: 50))
            letter.addLine(to: CGPoint(x: x, y: 27))
            letter.addCurve(to: CGPoint(x: x + 9, y: 17), control1: CGPoint(x: x, y: 21), control2: CGPoint(x: x + 4, y: 17))
            letter.addCurve(to: CGPoint(x: x + 18, y: 27), control1: CGPoint(x: x + 14, y: 17), control2: CGPoint(x: x + 18, y: 21))
            letter.addLine(to: CGPoint(x: x + 18, y: 50))
        }
        context.stroke(letter, with: .color(.white), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))

        func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }
        for (bubble, width) in [(circle(51, 13, 6), 2.5), (circle(57, 25, 3.5), 2.0)] {
            context.fill(bubble, with: .color(.white.opacity(0.25)))
            context.stroke(bubble, with: .color(.white), lineWidth: width)
        }
        context.fill(circle(44, 5.5, 2.5), with: .color(.white))
    }

    private func hex(_ value: Int) -> Color {
        Color(red: Double(value >> 16) / 255, green: Double(value >> 8 & 0xff) / 255, blue: Double(value & 0xff) / 255)
    }
}

@MainActor
func generate() throws {
    let iconSet = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Mobclean/Assets.xcassets/AppIcon.appiconset")
    var entries: [String] = []
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            let renderer = ImageRenderer(content: AppIcon(pixels: CGFloat(points * scale)))
            renderer.scale = 1
            let url = iconSet.appendingPathComponent(name)
            guard let image = renderer.cgImage,
                  let png = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(png, image, nil)
            guard CGImageDestinationFinalize(png) else { throw CocoaError(.fileWriteUnknown) }
            entries.append(#"    { "idiom" : "mac", "scale" : "\#(scale)x", "size" : "\#(points)x\#(points)", "filename" : "\#(name)" }"#)
        }
    }
    let contents = """
    {
      "images" : [
    \(entries.joined(separator: ",\n"))
      ],
      "info" : { "author" : "xcode", "version" : 1 }
    }

    """
    try contents.write(to: iconSet.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
}

try MainActor.assumeIsolated { try generate() }
