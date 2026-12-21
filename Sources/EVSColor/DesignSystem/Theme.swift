import SwiftUI

/// Design tokens for the whole interface. The palette, spacing, radii and motion curve
/// follow the dark theme of Uber's open-source Base design system; the type is the
/// system font. The interface is monochrome on purpose: nothing coloured sits next to
/// the picture being graded.
enum Theme {
    enum Palette {
        /// Around the picture: darker than the panels, and neutral.
        static let canvas = Color(hex: 0x0B0B0B)
        /// Panels: top bar, inspector, transport, media strip, dialogs. Panels carry
        /// grain (`panelBackground`), which lifts them about four levels, so on screen
        /// they read as #141414.
        static let background = Color(hex: 0x101010)
        /// Menus and toasts, which float above the panels. Also under grain.
        static let raised = Color(hex: 0x1C1C1C)
        /// Controls resting on a panel.
        static let surface = Color(hex: 0x2E2E2E)
        static let surfaceRaised = Color(hex: 0x3E3E3E)
        static let surfaceBright = Color(hex: 0x505050)
        static let surfacePressed = Color(hex: 0x666666)

        static let textPrimary = Color(hex: 0xF2F2F2)
        static let textSecondary = Color(hex: 0xD2D2D2)
        static let textTertiary = Color(hex: 0xB6B6B6)
        static let textQuiet = Color(hex: 0x9A9A9A)
        static let textDisabled = Color(hex: 0x626262)

        /// Structure: dividers between panels and sections.
        static let hairline = Color(hex: 0x303030)
        /// The edge of a raised surface on a dark background.
        static let ring = Color.white.opacity(0.10)
        static let ringStrong = Color.white.opacity(0.16)
        static let hover = Color.white.opacity(0.10)
        static let pressed = Color.white.opacity(0.16)

        /// What marks something as active: the primary button, slider fills, selection.
        static let active = Color(hex: 0xF5F5F5)
        static let activeHover = Color(hex: 0xDADADA)
        static let activePressed = Color(hex: 0xC0C0C0)
        static let onActive = Color.black

        /// Destructive actions and errors only.
        static let negative = Color(hex: 0xDE5B5D)
        static let scrim = Color.black.opacity(0.6)
    }

    enum Typography {
        static let heading = Font.system(size: 20, weight: .bold)
        static let title = Font.system(size: 14, weight: .semibold)
        static let button = Font.system(size: 13, weight: .medium)
        static let label = Font.system(size: 12, weight: .medium)
        static let labelStrong = Font.system(size: 12, weight: .semibold)
        static let body = Font.system(size: 12, weight: .regular)
        static let small = Font.system(size: 11, weight: .regular)
        static let smallStrong = Font.system(size: 11, weight: .medium)
        /// Numbers that change in place use fixed-width digits so nothing beside them shifts.
        static let value = Font.system(size: 12, weight: .regular).monospacedDigit()
        static let smallValue = Font.system(size: 11, weight: .regular).monospacedDigit()
    }

    /// Spacing in steps of four points. Every gap and padding in the interface is one of
    /// these. Two rules place things against a panel's edge: text and pictures sit `x4`
    /// in, and anything with a fill of its own (a button, a row's highlight) sits `x2` in.
    enum Space {
        static let x1: CGFloat = 4
        static let x2: CGFloat = 8
        static let x3: CGFloat = 12
        static let x4: CGFloat = 16
        static let x5: CGFloat = 20
        static let x6: CGFloat = 24
        static let x8: CGFloat = 32
    }

    /// Three corner radii, kept low. Where one rounded shape sits close inside another,
    /// the outer radius is exactly the inner radius plus the gap between them:
    /// `inner` + 2 = `control` (the pill in a segmented control), and
    /// `inner` + 4 = `surface` (rows in a menu, buttons in a row or a notice, a
    /// thumbnail in its selection ring). Nothing else is rounder than `surface`.
    enum Radius {
        /// Things that sit inside something else: small buttons, menu rows, thumbnails.
        static let inner: CGFloat = 4
        /// Controls on a panel: buttons, fields, the segmented track.
        static let control: CGFloat = 6
        /// Things that hold controls: menus, list rows, notices, dialogs.
        static let surface: CGFloat = 8
    }

    enum Size {
        static let row: CGFloat = 24
        static let control: CGFloat = 28
        /// The top bar and the transport: a control with `Space.x2` above and below.
        static let bar: CGFloat = 44
        static let inspectorWidth: CGFloat = 340
        static let rowLabel: CGFloat = 84
        static let rowValue: CGFloat = 40
    }

    enum Motion {
        /// Base's ease-out curve.
        static func easeOut(_ duration: Double) -> Animation {
            .timingCurve(0.2, 0.8, 0.4, 1, duration: duration)
        }

        /// Colour, opacity and press feedback.
        static let quick = easeOut(0.15)
        /// Menus, dialogs and toasts arriving.
        static let enter = easeOut(0.25)
        /// Leaving is shorter than arriving, so it never holds up the next action.
        static let exit = Animation.easeOut(duration: 0.15)
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity)
    }
}

extension View {
    /// A surface that floats above the panels. On a dark theme a shadow alone disappears,
    /// so a faint white ring draws the edge and the shadow adds depth.
    func raisedSurface(radius: CGFloat = Theme.Radius.surface, fill: Color = Theme.Palette.raised) -> some View {
        background(
            GrainLayer()
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        )
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(fill)
                .shadow(color: Color.black.opacity(0.5), radius: 18, x: 0, y: 10)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.Palette.ringStrong, lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    /// A one-point divider drawn along one edge.
    func hairline(_ edge: Edge) -> some View {
        overlay(alignment: Alignment(edge)) {
            Rectangle()
                .fill(Theme.Palette.hairline)
                .frame(width: edge == .leading || edge == .trailing ? 1 : nil,
                       height: edge == .top || edge == .bottom ? 1 : nil)
                .allowsHitTesting(false)
        }
    }
}

private extension Alignment {
    init(_ edge: Edge) {
        switch edge {
        case .top: self = .top
        case .bottom: self = .bottom
        case .leading: self = .leading
        case .trailing: self = .trailing
        }
    }
}
