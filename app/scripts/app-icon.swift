// Draws the app icon's PNGs, one per pixel size; the asset catalog's Contents.json names them.
// Run it with app-icon.sh. PNGs, not an Icon Composer .icon: that one can't have other art when small.
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The logo on Apple's macOS icon grid: on a 1024 canvas, an 824 rounded square with its shadow.
/// Up to 32 pixels the logo is simplified, and there is no shadow.
struct AppIcon: View {
    /// The side of the PNG, in pixels.
    let pixels: CGFloat

    var body: some View {
        let unit = pixels / 1024
        let size = 824 * unit
        let small = pixels <= 32
        RoundedRectangle(cornerRadius: 185.4 * unit, style: .continuous)
            .fill(AppLogo.gradient)
            .frame(width: size, height: size)
            .overlay {
                if small {
                    // Bigger than in the full logo, whose box is 104 wide. A Canvas, as a frame would
                    // round its position to whole pixels.
                    Canvas { context, _ in
                        let drawing = SmallLogo.drawing, scale = 1.35 * size / 104
                        let rect = CGRect(x: (size - drawing.width * scale) / 2, y: (size - drawing.height * scale) / 2,
                                          width: drawing.width * scale, height: drawing.height * scale)
                        context.fill(SmallLogo().path(in: rect), with: .color(.white))
                    }
                } else {
                    AppLogo(size: size)
                }
            }
            .compositingGroup()
            .shadow(color: .black.opacity(small ? 0 : 0.3), radius: 10 * unit, y: 10 * unit)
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
    for pixels in [16, 32, 64, 128, 256, 512, 1024] {
        let url = iconSet.appendingPathComponent("icon_\(pixels).png")
        let renderer = ImageRenderer(content: AppIcon(pixels: CGFloat(pixels)))
        renderer.scale = 1
        guard let image = renderer.cgImage else { throw Failure(message: "couldn't draw \(url.lastPathComponent)") }
        guard let png = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure(message: "couldn't create \(url.path)") }
        CGImageDestinationAddImage(png, image, nil)
        guard CGImageDestinationFinalize(png) else { throw Failure(message: "couldn't write \(url.path)") }
    }
}

struct Failure: Error {
    let message: String
}
