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
                if small { SmallLogo(size: size) } else { AppLogo(size: size) }
            }
            .compositingGroup()
            .shadow(color: .black.opacity(small ? 0 : 0.3), radius: 10 * unit, y: 10 * unit)
            .frame(width: pixels, height: pixels)
    }
}

/// The logo for a few pixels: the letter, bigger and thicker, and a single solid bubble.
struct SmallLogo: View {
    /// The side of the square the logo sits in.
    let size: CGFloat

    var body: some View {
        Canvas { context, _ in
            var context = context
            // AppLogo's coordinates, with the drawing (centred on 35, 30) in the middle of its 104 box.
            context.scaleBy(x: size / 104, y: size / 104)
            context.translateBy(x: 52, y: 52)
            context.scaleBy(x: 1.35, y: 1.35)
            context.translateBy(x: -35, y: -30)

            var letter = Path()
            for x: CGFloat in [12, 30] {
                letter.move(to: CGPoint(x: x, y: 50))
                letter.addLine(to: CGPoint(x: x, y: 27))
                letter.addCurve(to: CGPoint(x: x + 9, y: 17), control1: CGPoint(x: x, y: 21), control2: CGPoint(x: x + 4, y: 17))
                letter.addCurve(to: CGPoint(x: x + 18, y: 27), control1: CGPoint(x: x + 14, y: 17), control2: CGPoint(x: x + 18, y: 21))
                letter.addLine(to: CGPoint(x: x + 18, y: 50))
            }
            context.stroke(letter, with: .color(.white), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            context.fill(Path(ellipseIn: CGRect(x: 49, y: 5, width: 13, height: 13)), with: .color(.white))
        }
        .frame(width: size, height: size)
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
