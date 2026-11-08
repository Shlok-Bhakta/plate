// The "Ring Plate" app icon (DESIGN 7, concept A) drawn as vectors for Settings → About, so it's crisp at
// any size and follows light and dark mode. Coordinates are DESIGN's 1024-pt canvas, scaled.
import SwiftUI

struct PlateIcon: View {
    var size: CGFloat = 64
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let s = size / 1024
        let dark = scheme == .dark
        ZStack {
            LinearGradient(stops: dark
                           ? [.init(color: Color(light: 0x3A2416, dark: 0x3A2416), location: 0),
                              .init(color: Color(light: 0x120B07, dark: 0x120B07), location: 1)]
                           : [.init(color: Color(light: 0xFF9A52, dark: 0xFF9A52), location: 0),
                              .init(color: Color(light: 0xF26A1F, dark: 0xF26A1F), location: 0.55),
                              .init(color: Color(light: 0xD9480F, dark: 0xD9480F), location: 1)],
                           startPoint: UnitPoint(x: 0.41, y: 0), endPoint: UnitPoint(x: 0.59, y: 1))
            Circle().fill(Color(light: 0xFFFFFF, dark: 0x2C2C2E)).frame(width: 660 * s, height: 660 * s)
            Circle().fill(Color(light: 0xFFF1E6, dark: 0x1C1C1E).opacity(0.85)).frame(width: 428 * s, height: 428 * s)
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(Color(light: 0xF26A1F, dark: 0xFF8A3D), style: StrokeStyle(lineWidth: 72 * s, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 544 * s, height: 544 * s)
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.225, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .strokeBorder(Color.primary.opacity(dark ? 0.12 : 0.06), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }
}
