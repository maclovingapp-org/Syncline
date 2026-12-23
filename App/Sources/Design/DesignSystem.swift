import AppKit
import SwiftUI
import SynclineCore

// Syncline's look: rock strata. Chalk, sandstone, ochre, ironstone and slate, taken from the app icon.
// Every colour, size and duration the views use comes from here; views never use literals.
// docs/design-system.md has the roles, the contrast table and the rules.

// MARK: - Colour

extension NSColor {
    /// A colour with light, dark and Increase Contrast variants.
    static func syncline(light: UInt32, dark: UInt32, lightHigh: UInt32? = nil, darkHigh: UInt32? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua?: NSColor(hex: dark)
            case .accessibilityHighContrastDarkAqua?: NSColor(hex: darkHigh ?? dark)
            case .accessibilityHighContrastAqua?: NSColor(hex: lightHigh ?? light)
            default: NSColor(hex: light)
            }
        }
    }

    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

/// Colours by role. Measured contrast is in docs/design-system.md.
enum Palette {
    // Surfaces
    static let ground = Color(nsColor: .syncline(light: 0xF4EFE6, dark: 0x192026))
    static let sidebar = Color(nsColor: .syncline(light: 0xEAE3D6, dark: 0x20282F))
    static let panel = Color(nsColor: .syncline(light: 0xFBF8F2, dark: 0x252E36))
    static let field = Color(nsColor: .syncline(light: 0xFFFFFF, dark: 0x141A1F))
    static let selectedRow = Color(nsColor: .syncline(light: 0xE2D9C8, dark: 0x33404A, lightHigh: 0xD6CAB4, darkHigh: 0x3E4D59))
    static let hoverRow = Color(nsColor: .syncline(light: 0xEDE6D9, dark: 0x2A343C))
    static let scrim = Color(nsColor: .syncline(light: 0x1E252B, dark: 0x000000)).opacity(0.28)

    // Ink
    static let ink = Color(nsColor: .syncline(light: 0x1E252B, dark: 0xEFE8DA, lightHigh: 0x000000, darkHigh: 0xFFFFFF))
    static let ink2 = Color(nsColor: .syncline(light: 0x465058, dark: 0xC9C1B3, lightHigh: 0x1E252B, darkHigh: 0xEFE8DA))
    static let ink3 = Color(nsColor: .syncline(light: 0x525B63, dark: 0xB6AFA2, lightHigh: 0x2E363D, darkHigh: 0xDCD5C8))

    // Lines and controls
    static let hairline = Color(nsColor: .syncline(light: 0xD8CEBC, dark: 0x343F48, lightHigh: 0x7D7464, darkHigh: 0x8A96A0))
    /// Control outlines (fields, switches off, secondary buttons): 3:1 on every surface.
    static let edge = Color(nsColor: .syncline(light: 0x7D7464, dark: 0x8A96A0, lightHigh: 0x4F483D, darkHigh: 0xB9C3CB))
    static let focus = Color(nsColor: .syncline(light: 0x8A5A1C, dark: 0xE0A552, lightHigh: 0x6A420F, darkHigh: 0xF2C27F))
    /// Filled controls: the primary button, switches on, the selected segment.
    static let primary = Color(nsColor: .syncline(light: 0x33414C, dark: 0xE3C9A0, lightHigh: 0x1E252B, darkHigh: 0xF3DDB8))
    static let onPrimary = Color(nsColor: .syncline(light: 0xF6F1E7, dark: 0x192026))
    static let switchOff = Color(nsColor: .syncline(light: 0x7D7465, dark: 0x8B969F))
    static let danger = Color(nsColor: .syncline(light: 0x9E4E37, dark: 0xC97558))
    static let onDanger = Color(nsColor: .syncline(light: 0xF6F1E7, dark: 0x161C21))

    // Status dots (always with a word beside them)
    static let ok = Color(nsColor: .syncline(light: 0x4F6B3A, dark: 0xA6C48A))
    static let warning = Color(nsColor: .syncline(light: 0x8A5A1C, dark: 0xE0A552))
    static let problem = danger
}

/// The strata colours. Each change in the preview and each layer in the strata view has one.
struct Band {
    let fill: Color
    let text: Color
    /// A 1 pt edge so pale bands still read against the ground (3:1).
    let edge: Color

    static let copy = Band(fill: Color(nsColor: .syncline(light: 0xD9A976, dark: 0xC99A68)),
                           text: Color(nsColor: .syncline(light: 0x1E252B, dark: 0x161C21)),
                           edge: Color(nsColor: .syncline(light: 0x9C7140, dark: 0xC99A68)))
    static let replace = Band(fill: Color(nsColor: .syncline(light: 0xC3842F, dark: 0xC3842F)),
                              text: Color(nsColor: .syncline(light: 0x1E252B, dark: 0x161C21)),
                              edge: Color(nsColor: .syncline(light: 0x8F5F1E, dark: 0xC3842F)))
    static let delete = Band(fill: Color(nsColor: .syncline(light: 0x4E5C67, dark: 0x7C8D99)),
                             text: Color(nsColor: .syncline(light: 0xF6F1E7, dark: 0x11161A)),
                             edge: Color(nsColor: .syncline(light: 0x4E5C67, dark: 0x7C8D99)))
    static let move = Band(fill: Color(nsColor: .syncline(light: 0xAFBAC2, dark: 0x5E6E7A)),
                           text: Color(nsColor: .syncline(light: 0x1E252B, dark: 0xF6F1E7)),
                           edge: Color(nsColor: .syncline(light: 0x6C7983, dark: 0x8D9BA6)))
    static let conflict = Band(fill: Color(nsColor: .syncline(light: 0x9E4E37, dark: 0xC97558)),
                               text: Color(nsColor: .syncline(light: 0xF6F1E7, dark: 0x161C21)),
                               edge: Color(nsColor: .syncline(light: 0x9E4E37, dark: 0xC97558)))
    static let same = Band(fill: Color(nsColor: .syncline(light: 0xDDD5C6, dark: 0x3A454E)),
                           text: Color(nsColor: .syncline(light: 0x1E252B, dark: 0xEFE8DA)),
                           edge: Color(nsColor: .syncline(light: 0x9A9080, dark: 0x56636E)))

    static func of(_ operation: PlanOperation) -> Band {
        switch operation {
        case .copy: copy
        case .replace: replace
        case .delete: delete
        case .move: move
        case .conflict: conflict
        }
    }
}

// MARK: - Type

/// Work Sans (bundled, SIL OFL 1.1). Sizes scale with the app's Text Size setting through Dynamic Type.
enum TypeScale {
    enum Weight: String {
        case regular = "WorkSans-Regular"
        case medium = "WorkSansRoman-Medium"
        case semibold = "WorkSansRoman-SemiBold"
        case bold = "WorkSansRoman-Bold"
    }

    static func font(_ size: CGFloat, _ weight: Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(weight.rawValue, size: size, relativeTo: style)
    }

    static let display = font(28, .semibold, relativeTo: .largeTitle)
    static let title = font(20, .semibold, relativeTo: .title)
    static let heading = font(15, .semibold, relativeTo: .title3)
    static let body = font(13, .regular, relativeTo: .body)
    static let bodyMedium = font(13, .medium, relativeTo: .body)
    static let label = font(12, .medium, relativeTo: .callout)
    static let small = font(12, .regular, relativeTo: .callout)
    static let caption = font(11, .regular, relativeTo: .caption)
    static let captionMedium = font(11, .medium, relativeTo: .caption)
    static let number = font(13, .medium, relativeTo: .body).monospacedDigit()
    static let bigNumber = font(22, .medium, relativeTo: .title).monospacedDigit()

    static func nsFont(_ size: CGFloat, _ weight: Weight = .regular) -> NSFont {
        NSFont(name: weight.rawValue, size: size) ?? .systemFont(ofSize: size)
    }
}

// MARK: - Space, shape, motion

enum Space {
    static let hair: CGFloat = 1
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32

    static let sidebarWidth: CGFloat = 248
    static let rowHeight: CGFloat = 34
    static let controlHeight: CGFloat = 28
    static let bandEdge: CGFloat = 6
}

enum Radius {
    /// Bands, chips and rows: strata are flat, so corners stay small.
    static let small: CGFloat = 3
    static let control: CGFloat = 5
    static let panel: CGFloat = 8
}

enum Motion {
    static func standard(_ reduce: Bool) -> Animation? { reduce ? nil : .easeOut(duration: 0.18) }
    static func settle(_ reduce: Bool) -> Animation? { reduce ? nil : .spring(duration: 0.32, bounce: 0.08) }
}

// MARK: - Window ground

struct GroundBackground: ViewModifier {
    func body(content: Content) -> some View {
        content.background(Palette.ground)
    }
}

extension View {
    func groundBackground() -> some View { modifier(GroundBackground()) }

    /// A thin rule, as between strata.
    func hairlineBelow() -> some View {
        overlay(alignment: .bottom) { Rectangle().fill(Palette.hairline).frame(height: Space.hair) }
    }

    func hairlineAbove() -> some View {
        overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: Space.hair) }
    }

    func panelBackground() -> some View {
        background(Palette.panel, in: RoundedRectangle(cornerRadius: Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: Radius.panel).strokeBorder(Palette.hairline))
    }
}
