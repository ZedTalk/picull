import SwiftUI

/// House colors (see the house style). Brand blue and orange are for style accents only.
/// Functional colors (rating colors, the purple burst bar) are defined where they're used.
extension Color {
    private static func hex(_ v: UInt32) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
              blue: Double(v & 0xFF) / 255, opacity: 1)
    }
    /// Brand blue (B1): fills such as buttons and banners.
    static let brandBlue = hex(0x1F3A5F)
    /// Brand orange (O5): accent fills.
    static let brandOrange = hex(0x9C4A26)
    /// Blue for lines and text on dark backgrounds.
    static let brandBlueOnDark = hex(0x8FA8CC)
    /// Orange for thin accents and text on dark backgrounds.
    static let brandOrangeOnDark = hex(0xD0784C)
    /// Text on blue or orange fills.
    static let cream = hex(0xF4EFE8)

    /// Neutral greys for everything around the photos. Deliberately untinted (equal R, G, B),
    /// so nothing next to a photo shifts how its colors look.
    static let photoBackdrop = Color(white: 0.11)
    static let barBackground = Color(white: 0.14)
    static let stripBackground = Color(white: 0.09)
}
