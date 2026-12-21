import SwiftUI

/// The logo of the site (static/icon.svg in mobclean-site), the letter and its bubbles on the brand
/// gradient: change both together, then run scripts/app-icon.sh, which also compiles this file.
struct AppLogo: View {
    static let gradient = LinearGradient(stops: [.init(color: hex(0x67e8f9), location: 0), .init(color: hex(0x0ea5e9), location: 0.55),
                                                 .init(color: hex(0x0369a1), location: 1)],
                                         startPoint: UnitPoint(x: 0.3, y: 0), endPoint: UnitPoint(x: 0.7, y: 1))

    /// The side of the square the logo sits in.
    let size: CGFloat

    var body: some View {
        Canvas { context, _ in draw(context) }
            .frame(width: size, height: size)
    }

    /// The letter and the bubbles, in the SVG's own coordinates.
    private func draw(_ context: GraphicsContext) {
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

    private static func hex(_ value: Int) -> Color {
        Color(red: Double(value >> 16) / 255, green: Double(value >> 8 & 0xff) / 255, blue: Double(value & 0xff) / 255)
    }
}

/// The logo for a few pixels, in the foreground colour: the letter, thicker, and a single solid bubble.
struct SmallLogo: Shape {
    /// What it draws takes, in AppLogo's coordinates.
    static let drawing = CGRect(x: 8, y: 5, width: 54, height: 50)

    func path(in rect: CGRect) -> Path {
        var letter = Path()
        for x: CGFloat in [12, 30] {
            letter.move(to: CGPoint(x: x, y: 50))
            letter.addLine(to: CGPoint(x: x, y: 27))
            letter.addCurve(to: CGPoint(x: x + 9, y: 17), control1: CGPoint(x: x, y: 21), control2: CGPoint(x: x + 4, y: 17))
            letter.addCurve(to: CGPoint(x: x + 18, y: 27), control1: CGPoint(x: x + 14, y: 17), control2: CGPoint(x: x + 18, y: 21))
            letter.addLine(to: CGPoint(x: x + 18, y: 50))
        }
        let logo = letter.strokedPath(StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            .union(Path(ellipseIn: CGRect(x: 49, y: 5, width: 13, height: 13)))
        let scale = min(rect.width / Self.drawing.width, rect.height / Self.drawing.height)
        return logo.applying(CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -Self.drawing.midX, y: -Self.drawing.midY))
    }
}
