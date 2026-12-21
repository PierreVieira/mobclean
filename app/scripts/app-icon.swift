// Draws the app icon's PNGs and lists them in the asset catalog. Run it with app-icon.sh.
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
            .fill(AppLogo.gradient)
            .frame(width: size, height: size)
            .overlay { AppLogo(size: size) }
            .compositingGroup()
            .shadow(color: .black.opacity(0.3), radius: 10 * unit, y: 10 * unit)
            .frame(width: pixels, height: pixels)
    }
}

@main
enum Generate {
    /// The argument is the folder of the app's icon set.
    static func main() throws {
        try generate(into: URL(fileURLWithPath: CommandLine.arguments[1]))
    }
}

@MainActor
func generate(into iconSet: URL) throws {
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
