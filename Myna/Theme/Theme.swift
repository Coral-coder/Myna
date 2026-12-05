import SwiftUI

/// Myna's visual language, modelled on the Omi app's design tokens
/// (BasedHardware/omi, `app/lib/ui/omi_tokens.dart`, MIT): a pure black page,
/// iOS dark greys stepping up for cards and controls, a neutral white accent,
/// iOS status colours, and an iOS-style type ramp. Dark appearance only.
enum Omi {
    // MARK: Surfaces (page -> card -> control -> pressed)

    /// The page.
    static let surface0 = Color(hex: 0x000000)
    /// Cards and sheets.
    static let surface1 = Color(hex: 0x1C1C1E)
    /// Controls on cards, row tiles.
    static let surface2 = Color(hex: 0x2C2C2E)
    /// Selected or pressed fill.
    static let surface3 = Color(hex: 0x3A3A3C)
    static let messageSurface = Color(hex: 0x1C1C1E)
    static let conversationCard = Color(hex: 0x1F1F25)
    static let border = Color(hex: 0x3C3C43)

    // MARK: Ink

    static let textPrimary = Color.white
    static let textSecondary = Color(hex: 0xAEAEB2)
    static let textTertiary = Color(hex: 0x8E8E93)
    static let textDisabled = Color(hex: 0x636366)
    /// Words on the conversation page: primary ink at 80 %.
    static let words = Color.white.opacity(0.8)
    /// Hairlines on the conversation page: primary ink at 14 %.
    static let hairline = Color.white.opacity(0.14)

    // MARK: Accent and status

    /// Primary actions are neutral: white on black.
    static let accent = Color.white
    static let onAccent = Color.black
    static let success = Color(hex: 0x30D158)
    static let warning = Color(hex: 0xFF9F0A)
    static let danger = Color(hex: 0xFF453A)
    /// Omi's legacy secondary accent (`AppStyles.accent`, Material blue).
    static let link = Color(hex: 0x2196F3)

    // MARK: Radii

    enum Radius {
        /// Chips, tags, small inline fills.
        static let sm: CGFloat = 8
        /// Buttons, text fields, list cards, row tiles.
        static let md: CGFloat = 12
        /// Grouped settings cards, dialogs, large cards.
        static let lg: CGFloat = 16
        /// Home rows, sheet tops, search fields.
        static let xl: CGFloat = 24
    }

    // MARK: Spacing

    enum Space {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 20
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    // MARK: Type ramp (iOS text styles)

    enum Font {
        /// 11: badges, dense timestamps.
        static let caption = SwiftUI.Font.system(size: 11)
        /// 13: secondary lines, footers, hints.
        static let footnote = SwiftUI.Font.system(size: 13)
        /// 15: descriptions, row subtitles, compact labels.
        static let subhead = SwiftUI.Font.system(size: 15)
        /// 16: button labels, row titles on Home.
        static let callout = SwiftUI.Font.system(size: 16)
        /// 17: reading text.
        static let body = SwiftUI.Font.system(size: 17)
        /// 17 semibold: bar titles, emphasised row titles, section headings in prose.
        static let headline = SwiftUI.Font.system(size: 17, weight: .semibold)
        /// 20 semibold: section headers.
        static let title3 = SwiftUI.Font.system(size: 20, weight: .semibold)
        /// 24 bold: tab-root page headings (Omi's Home / Tasks switcher words).
        static let title2 = SwiftUI.Font.system(size: 24, weight: .bold)
        /// 28 bold: hero headings and the conversation title.
        static let title1 = SwiftUI.Font.system(size: 28, weight: .bold)
    }

    /// Smallest comfortable touch target.
    static let minTapTarget: CGFloat = 44
    /// The painted circle of a header button.
    static let iconCircle: CGFloat = 36
    /// Height of the floating footer bar and capture button.
    static let footerHeight: CGFloat = 56
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

/// The older token names, kept so every screen that still uses them picks up
/// the Omi look without its own rewrite. Each now resolves to an Omi role.
enum MynaTheme {
    /// The page.
    static let void = Omi.surface0
    static let nebula = Omi.surface1
    static let indigo = Omi.surface2
    static let panelFill = Omi.surface1
    /// Primary interactive ink: Omi's neutral accent.
    static let cyan = Omi.accent
    /// Secondary interactive ink.
    static let magenta = Omi.link
    /// Attention.
    static let gold = Omi.warning
    /// Positive / live.
    static let mint = Omi.success

    /// A flat fill in the accent. Kept as a gradient so existing
    /// `foregroundStyle` and `fill` call sites still type-check.
    static let auroraGradient = LinearGradient(
        colors: [Omi.accent, Omi.accent],
        startPoint: .top,
        endPoint: .bottom
    )

    /// Omi uses the system face throughout; size and weight carry hierarchy.
    static func display(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight)
    }

    /// Monospaced, for data and readouts.
    static func mono(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// An Omi card: a flat `surface1` fill with continuous corners. No border,
/// no glow. `glow` is accepted for older call sites and ignored.
struct GlassCard: ViewModifier {
    var cornerRadius: CGFloat = Omi.Radius.lg
    var glow: Color = Omi.accent

    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Omi.surface1)
        )
    }
}

extension View {
    func glassCard(cornerRadius: CGFloat = Omi.Radius.lg, glow: Color = Omi.accent) -> some View {
        modifier(GlassCard(cornerRadius: cornerRadius, glow: glow))
    }

    /// Headings in primary ink (was a gradient).
    func auroraText() -> some View {
        foregroundStyle(Omi.textPrimary)
    }

    /// An Omi card with the given radius: `surface1`, continuous corners.
    func omiCard(radius: CGFloat = Omi.Radius.lg) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Omi.surface1))
    }
}

/// A card's heading: a quiet glyph and a 17 pt semibold title in primary ink,
/// like the headings in Omi's settings groups and summaries. `tint` is kept
/// for older call sites.
struct SectionHeading: View {
    let icon: String
    let title: String
    var tint: Color = Omi.accent

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Omi.textSecondary)
                .frame(width: 20)
            Text(title)
                .font(Omi.Font.headline)
                .foregroundStyle(Omi.textPrimary)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One fact on a card or the conversation page (Omi `ConversationDetailChip`):
/// a capsule with a hairline edge, a glyph and one line of text. A status
/// tint colours the glyph only.
struct GlowChip: View {
    let text: String
    var icon: String?
    var tint: Color = Omi.accent

    var body: some View {
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tint == Omi.accent ? Omi.words : tint)
            }
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Omi.words)
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .overlay(Capsule().strokeBorder(Omi.hairline, lineWidth: 1))
    }
}

/// Omi's switch: the thumb in the accent and the track at half of it when on;
/// a grey thumb on `surface3` when off. Applied app-wide so every toggle
/// matches, whatever tint its call site sets.
struct OmiSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 12) {
            configuration.label
            Spacer(minLength: 0)
            OmiSwitch(isOn: configuration.isOn)
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.15)) { configuration.isOn.toggle() }
                }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAction { configuration.isOn.toggle() }
    }
}

private struct OmiSwitch: View {
    let isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isEnabled ? (isOn ? Omi.accent.opacity(0.5) : Omi.surface3) : Omi.surface2)
                .frame(width: 51, height: 31)
            Circle()
                .fill(isEnabled ? (isOn ? Omi.accent : Omi.textSecondary) : Omi.textDisabled)
                .frame(width: 27, height: 27)
                .padding(2)
        }
        .frame(width: 51, height: 31)
        .frame(minHeight: Omi.minTapTarget)
        .contentShape(Rectangle())
    }
}

/// A 36 pt filled circle inside a 44 pt touch target (Omi `HeaderCircleButton`),
/// with an optional count badge.
struct OmiCircleButton: View {
    let systemImage: String
    let label: String
    var badge: Int = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Omi.textSecondary)
                    .frame(width: Omi.iconCircle, height: Omi.iconCircle)
                    .background(Circle().fill(Omi.surface1))
                    .frame(width: Omi.minTapTarget, height: Omi.minTapTarget)
                if badge > 0 {
                    Text(badge > 9 ? "9+" : "\(badge)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Omi.onAccent)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(Capsule().fill(Omi.accent))
                        .overlay(Capsule().strokeBorder(Omi.surface0, lineWidth: 2))
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(badge > 0 ? "\(label), \(badge)" : label)
    }
}

/// Omi's primary and secondary buttons: 48 pt (36 pt compact), 12 pt corners
/// or a pill. Primary is white with black text; secondary is `surface2`.
struct OmiButtonStyle: ButtonStyle {
    enum Variant { case primary, secondary }
    var variant: Variant = .primary
    var compact = false
    var pill = false

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = variant == .primary ? Omi.accent : Omi.surface2
        let ink: Color = variant == .primary ? Omi.onAccent : Omi.textPrimary
        return configuration.label
            .font(compact ? Omi.Font.subhead.weight(.semibold) : Omi.Font.callout.weight(.semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, compact ? 14 : 20)
            .frame(minHeight: compact ? 36 : 48)
            .background(
                RoundedRectangle(cornerRadius: pill ? 999 : Omi.Radius.md, style: .continuous)
                    .fill(fill)
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .frame(minHeight: Omi.minTapTarget)
            .contentShape(Rectangle())
    }
}

/// A tab root's heading: one large word in primary ink, like Omi's
/// Home / Tasks switcher, with the page's own actions at the trailing end.
struct OmiPageTitle<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center) {
            Text(title)
                .font(Omi.Font.title2)
                .foregroundStyle(Omi.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing()
        }
        .frame(minHeight: Omi.minTapTarget)
    }
}

extension OmiPageTitle where Trailing == EmptyView {
    init(title: String) {
        self.init(title: title, trailing: { EmptyView() })
    }
}

/// The breathing live dot Omi shows beside a conversation in progress.
struct OmiLiveDot: View {
    var live = true
    var size: CGFloat = 8
    var color: Color = Omi.success

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !live)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let phase = live ? t.truncatingRemainder(dividingBy: 1.6) / 1.6 : 0
            ZStack {
                if live {
                    Circle()
                        .stroke(color.opacity((1 - phase) * 0.6), lineWidth: 1.5)
                        .frame(width: size * (1 + 1.5 * phase), height: size * (1 + 1.5 * phase))
                }
                Circle()
                    .fill(live ? color : Omi.textTertiary)
                    .frame(width: size, height: size)
            }
            .frame(width: size * 3, height: size * 3)
        }
        .accessibilityHidden(true)
    }
}
