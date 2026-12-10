import SwiftData
import SwiftUI
import UIKit

/// The shell, laid out like the Omi app: a black page, an app bar with the
/// capture device's pill on the left and round header buttons on the right,
/// the current tab under it, and a floating footer with the tab capsule and
/// the capture button. Inbox, Neural Core and Settings open as pages from the
/// header buttons, the way Omi opens Activity and Settings.
struct RootView: View {
    enum Tab: String, CaseIterable {
        case home = "Home"
        case ask = "Ask"
        case memories = "Memories"
        case lists = "Lists"

        var icon: String {
            switch self {
            case .home: return "house.fill"
            case .ask: return "bubble.left.and.bubble.right.fill"
            case .memories: return "brain"
            case .lists: return "checklist"
            }
        }
    }

    /// Pages pushed from the header.
    enum Route: Hashable {
        case inbox
        case models
        case settings
    }

    @State private var tab: Tab = .home
    @State private var path = NavigationPath()
    @State private var keyboardVisible = false
    @EnvironmentObject private var pilot: ConversationPilot
    @AppStorage("myna.onboarded") private var onboarded = false
    @Query private var suggestions: [Suggestion]

    private var pendingCount: Int { suggestions.filter { $0.status == .pending }.count }

    /// Room the floating footer takes at the bottom of the tab content.
    private var footerClearance: CGFloat { keyboardVisible ? 0 : Omi.footerHeight + 20 }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottom) {
                Omi.surface0.ignoresSafeArea()

                VStack(spacing: 0) {
                    appBar
                    Group {
                        switch tab {
                        case .home: NotesListView(openRoute: push)
                        case .ask: ChatView()
                        case .memories: MemoriesView()
                        case .lists: ListsView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaPadding(.bottom, footerClearance)
                }

                if !keyboardVisible {
                    footerBackdrop
                    footer
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                destination(route)
            }
        }
        .toggleStyle(OmiSwitchStyle())
        .tint(Omi.accent)
        .overlay(alignment: .top) { bannerView }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        .fullScreenCover(isPresented: .constant(!onboarded)) {
            PermissionsView(onboarded: $onboarded)
        }
        .onChange(of: onboarded) { _, isOnboarded in
            if isOnboarded { AppServices.shared.becameActive() }
        }
    }

    private func push(_ route: Route) {
        path.append(route)
    }

    // MARK: - App bar

    private var appBar: some View {
        HStack(spacing: 0) {
            Button { push(.settings) } label: { DevicePill() }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Backstage, where the Bee Bracelet is set up")
            Spacer(minLength: 8)
            OmiCircleButton(systemImage: "tray", label: "Inbox", badge: pendingCount) { push(.inbox) }
            OmiCircleButton(systemImage: "cpu", label: "Neural Core") { push(.models) }
            OmiCircleButton(systemImage: "gearshape.fill", label: "Backstage settings") { push(.settings) }
        }
        .padding(.leading, Omi.Space.md)
        .padding(.trailing, Omi.Space.sm)
        .padding(.top, 4)
    }

    private func destination(_ route: Route) -> some View {
        Group {
            switch route {
            case .inbox: SuggestionsView()
            case .models: ModelHubView()
            case .settings: SettingsView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Omi.surface0.ignoresSafeArea())
        .navigationTitle(title(for: route))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Omi.surface0, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }

    private func title(for route: Route) -> String {
        switch route {
        case .inbox: return "Inbox"
        case .models: return "Neural Core"
        case .settings: return "Backstage"
        }
    }

    // MARK: - Footer

    /// Solid page colour from the screen edge up through the footer, fading
    /// out above it, so list content never shows around the controls
    /// (Omi `HomeChatBarBackdrop`).
    private var footerBackdrop: some View {
        LinearGradient(
            stops: [
                .init(color: Omi.surface0.opacity(0), location: 0),
                .init(color: Omi.surface0, location: 0.25),
                .init(color: Omi.surface0, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: Omi.footerHeight + 28)
        .frame(maxWidth: .infinity)
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
    }

    private var footer: some View {
        HStack(spacing: Omi.Space.sm) {
            tabCapsule
            CaptureButton()
        }
        .padding(.horizontal, Omi.Space.md)
        .padding(.bottom, 4)
    }

    private var tabCapsule: some View {
        HStack(spacing: 0) {
            ForEach(Tab.allCases, id: \.self) { item in
                tabButton(item)
            }
        }
        .frame(height: Omi.footerHeight)
        .footerGlass(in: Capsule())
    }

    private func tabButton(_ item: Tab) -> some View {
        let selected = tab == item
        return Button {
            if !selected {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(.easeInOut(duration: 0.25)) { tab = item }
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: item.icon)
                    .font(.system(size: 17, weight: .semibold))
                Text(item.rawValue)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(selected ? Omi.textPrimary : Omi.textTertiary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if selected {
                    Capsule().fill(FooterGlass.pressed).padding(5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Banner

    @ViewBuilder
    private var bannerView: some View {
        if let banner = pilot.banner {
            Text(banner)
                .font(Omi.Font.subhead.weight(.medium))
                .foregroundStyle(Omi.textPrimary)
                .lineLimit(2)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: Omi.Radius.md, style: .continuous).fill(Omi.surface2))
                .padding(.horizontal, Omi.Space.md)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task {
                    try? await Task.sleep(for: .seconds(4))
                    withAnimation { pilot.banner = nil }
                }
        }
    }
}

/// The frosted footer surface from Omi's `footer_glass.dart`: a dark fill at
/// about 88 % over the page, a faint white rim, and a soft shadow under it.
enum FooterGlass {
    static let fill = Color(hex: 0x2C2C2E, opacity: Double(0xE0) / 255)
    static let pressed = Color(hex: 0x3A3A3C, opacity: Double(0xF0) / 255)
    static let rim = Color.white.opacity(Double(0x24) / 255)
    static let shadow = Color.black.opacity(Double(0x59) / 255)
}

extension View {
    func footerGlass<S: InsettableShape>(in shape: S) -> some View {
        background(shape.fill(FooterGlass.fill))
            .overlay(shape.strokeBorder(FooterGlass.rim, lineWidth: 1))
            .shadow(color: FooterGlass.shadow, radius: Omi.footerHeight * 0.25, y: Omi.footerHeight * 0.11)
    }
}

/// Which device is capturing, as a pill at the top left (Omi's device battery
/// pill): the Bee Bracelet with its battery when it is connected, otherwise
/// the iPhone microphone while it listens.
private struct DevicePill: View {
    @EnvironmentObject private var bee: BeeManager
    @EnvironmentObject private var pilot: ConversationPilot

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Image(systemName: glyph)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Omi.textPrimary)
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Omi.textPrimary)
                .lineLimit(1)
            if bee.pairing == .streaming, let battery = bee.batteryLevel {
                if bee.isCharging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Omi.textSecondary)
                }
                Text("\(battery)%")
                    .font(.system(size: 12))
                    .foregroundStyle(Omi.textSecondary)
            }
        }
        .padding(.horizontal, Omi.Space.sm)
        .frame(height: 36)
        .background(Capsule().fill(Omi.surface1))
        .frame(minHeight: Omi.minTapTarget)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var glyph: String {
        bee.pairing == .streaming ? "wave.3.right" : "iphone"
    }

    private var label: String {
        switch bee.pairing {
        case .streaming: return "Bee"
        case .scanning, .connecting, .provisioning: return "Bee connecting"
        default: return pilot.phase == .listening ? "iPhone mic" : "No device"
        }
    }

    private var dotColor: Color {
        switch bee.pairing {
        case .streaming: return Omi.success
        case .scanning, .connecting, .provisioning: return Omi.warning
        default: return pilot.phase == .listening ? Omi.success : Omi.textTertiary
        }
    }
}

/// The round capture control beside the tab capsule. White with a mic when
/// idle (Omi's primary ink); while Myna listens it turns to the glass surface
/// with a stop glyph and a ring that follows the microphone level.
private struct CaptureButton: View {
    @EnvironmentObject private var pilot: ConversationPilot
    @EnvironmentObject private var listener: SpeechListener

    var body: some View {
        Button(action: toggle) {
            ZStack {
                if pilot.phase == .listening {
                    Circle()
                        .stroke(Omi.success.opacity(0.35 + 0.5 * listener.audioLevel), lineWidth: 2)
                        .scaleEffect(1 + 0.12 * listener.audioLevel)
                        .animation(.easeOut(duration: 0.15), value: listener.audioLevel)
                }
                glyph
            }
            .frame(width: Omi.footerHeight, height: Omi.footerHeight)
            .background { surface }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pilot.phase == .listening ? "Stop listening" : "Start listening")
    }

    @ViewBuilder
    private var glyph: some View {
        switch pilot.phase {
        case .idle:
            Image(systemName: "mic.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Omi.onAccent)
        case .listening:
            Image(systemName: "stop.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Omi.textPrimary)
        case .composing:
            ProgressView().tint(Omi.textPrimary)
        }
    }

    @ViewBuilder
    private var surface: some View {
        if pilot.phase == .idle {
            Circle()
                .fill(Omi.accent)
                .shadow(color: FooterGlass.shadow, radius: Omi.footerHeight * 0.25, y: Omi.footerHeight * 0.11)
        } else {
            Color.clear.footerGlass(in: Circle())
        }
    }

    private func toggle() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        switch pilot.phase {
        case .idle, .composing:
            pilot.startListening()
        case .listening:
            pilot.stopListening()
        }
    }
}

#if DEBUG
#Preview {
    let services = AppServices.shared
    RootView()
        .environmentObject(services.modelManager)
        .environmentObject(services.listener)
        .environmentObject(services.pilot)
        .environmentObject(services.brain)
        .environmentObject(services.contextHub)
        .environmentObject(services.bee)
        .environmentObject(services.beeCloud)
        .environmentObject(services.whisper)
        .environmentObject(services.neuralVoice)
        .modelContainer(services.container)
}
#endif
