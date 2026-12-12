import AppKit
import CoreText
import SwiftUI

/// Kilter, the house typeface. The app carries its own copy (Contents/Resources/Fonts),
/// so it shows even where Kilter isn't installed. If it's missing, text falls back to
/// the system font. Kilter has no arrow or ⌘ glyphs; macOS fills those in.
enum Kilter {
    static let family = "Kilter"

    /// Makes the bundled copy available to this app. Harmless if Kilter is also installed.
    static func register() {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return }
        let fonts = files.filter { ["otf", "ttf"].contains($0.pathExtension.lowercased()) }
        CTFontManagerRegisterFontURLs(fonts as CFArray, .process, true, nil)
    }

    /// macOS text style sizes.
    static func size(_ style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: return 26
        case .title: return 22
        case .title2: return 17
        case .title3: return 15
        case .headline, .body: return 13
        case .callout: return 12
        case .subheadline: return 11
        default: return 10
        }
    }
}

extension Font {
    /// Kilter at a macOS text style's size, scaling with it.
    static func kilter(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        .custom(Kilter.family, size: Kilter.size(style), relativeTo: style).weight(weight)
    }

    static func kilter(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom(Kilter.family, size: size).weight(weight)
    }
}
