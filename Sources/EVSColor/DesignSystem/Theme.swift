import SwiftUI

/// Design tokens for the whole interface. The palette, spacing, radii and motion curve
/// follow the dark theme of Uber's open-source Base design system; the type is the
/// system font. The interface is monochrome on purpose: nothing coloured sits next to
/// the picture being graded.
enum Theme {
    enum Palette {
        /// Around the picture: darker than the panels, and neutral.
        static let canvas = Color(hex: 0x0B0B0B)
        /// Panels: top bar, inspector, transport, media strip, dialogs.
        static let background = Color(hex: 0x161616)
        /// Menus and toasts, which float above the panels.
        static let raised = Color(hex: 0x1F1F1F)
        /// Controls resting on a panel.
        static let surface = Color(hex: 0x292929)
        static let surfaceRaised = Color(hex: 0x383838)
        static let surfaceBright = Color(hex: 0x484848)
        static let surfacePressed = Color(hex: 0x5D5D5D)

        static let textPrimary = Color(hex: 0xDEDEDE)
        static let textSecondary = Color(hex: 0xC4C4C4)
        static let textTertiary = Color(hex: 0xABABAB)
        static let textQuiet = Color(hex: 0x8C8C8C)
        static let textDisabled = Color(hex: 0x5D5D5D)

        /// Structure: dividers between panels and sections.
        static let hairline = Color(hex: 0x292929)
        /// The edge of a raised surface on a dark background.
        static let ring = Color.white.opacity(0.08)
        static let ringStrong = Color.white.opacity(0.13)
        static let hover = Color.white.opacity(0.10)
        static let pressed = Color.white.opacity(0.15)

        /// What marks something as active: the primary button, slider fills, selection.
        static let active = Color(hex: 0xDEDEDE)
        static let activeHover = Color(hex: 0xC4C4C4)
        static let activePressed = Color(hex: 0xABABAB)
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

    /// Spacing in steps of four points.
    enum Space {
        static let x1: CGFloat = 4
        static let x2: CGFloat = 8
        static let x3: CGFloat = 12
        static let x4: CGFloat = 16
        static let x5: CGFloat = 20
        static let x6: CGFloat = 24
        static let x8: CGFloat = 32
    }

    enum Radius {
        static let small: CGFloat = 4
        static let inner: CGFloat = 6
        static let control: CGFloat = 8
        static let menu: CGFloat = 10
        static let panel: CGFloat = 12
        static let dialog: CGFloat = 16
    }

    enum Size {
        static let row: CGFloat = 24
        static let control: CGFloat = 28
        static let topBar: CGFloat = 48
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
    func raisedSurface(radius: CGFloat = Theme.Radius.panel, fill: Color = Theme.Palette.raised) -> some View {
        background(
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
