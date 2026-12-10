import SwiftUI

/// Opening night: a guided tour through the permissions Myna needs, shown
/// once on first launch.
struct PermissionsView: View {
    @Binding var onboarded: Bool
    @EnvironmentObject private var pilot: ConversationPilot
    @EnvironmentObject private var brain: MynaBrain
    @State private var micAndSpeechGranted = false
    @State private var calendarGranted = false
    @State private var remindersGranted = false
    @State private var requesting = false

    var body: some View {
        ZStack {
            Omi.surface0.ignoresSafeArea()

            VStack(spacing: Omi.Space.xl) {
                Spacer()

                VStack(alignment: .leading, spacing: 10) {
                    Text("Welcome to Myna")
                        .font(Omi.Font.title1)
                        .foregroundStyle(Omi.textPrimary)
                    Text("A second brain that listens for you: notes, lists, reminders and plans, all on this iPhone.")
                        .font(Omi.Font.title3.weight(.medium))
                        .foregroundStyle(Omi.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Omi.Space.lg)

                VStack(spacing: Omi.Space.xs) {
                    permissionRow(
                        icon: "mic.fill",
                        tint: MynaTheme.cyan,
                        title: "Microphone & Speech",
                        detail: "Hear the room and transcribe it on-device.",
                        granted: micAndSpeechGranted
                    )
                    permissionRow(
                        icon: "calendar",
                        tint: MynaTheme.magenta,
                        title: "Calendar",
                        detail: "Schedule the meetings you agree to out loud.",
                        granted: calendarGranted
                    )
                    permissionRow(
                        icon: "bell.badge.fill",
                        tint: MynaTheme.gold,
                        title: "Reminders & Alerts",
                        detail: "Nudge you at the right moment, and sync your lists.",
                        granted: remindersGranted
                    )
                    permissionRow(
                        icon: "lock.shield.fill",
                        tint: MynaTheme.mint,
                        title: "No Cloud. Ever.",
                        detail: "Audio, transcripts and notes never leave the device.",
                        granted: true
                    )
                }
                .padding(.horizontal, Omi.Space.md)

                Spacer()

                Button(action: begin) {
                    HStack {
                        if requesting { ProgressView().tint(Omi.onAccent) }
                        Text(micAndSpeechGranted ? "Enter Myna" : "Get started")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(OmiButtonStyle(variant: .primary))
                .disabled(requesting)
                .padding(.horizontal, Omi.Space.md)
                .padding(.bottom, Omi.Space.xl)
            }
        }
    }

    private func permissionRow(icon: String, tint: Color, title: String, detail: String, granted: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Omi.textPrimary)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: Omi.Radius.md, style: .continuous).fill(Omi.surface2))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Omi.Font.callout)
                    .foregroundStyle(Omi.textPrimary)
                Text(detail)
                    .font(Omi.Font.footnote)
                    .foregroundStyle(Omi.textTertiary)
            }
            Spacer()
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(granted ? Omi.success : Omi.textDisabled)
        }
        .padding(14)
        .omiCard(radius: Omi.Radius.xl)
    }

    private func begin() {
        requesting = true
        Task { @MainActor in
            micAndSpeechGranted = await SpeechListener.requestPermissions()
            calendarGranted = await pilot.scheduler.requestAccess()
            let alerts = await brain.reminders.requestNotificationAccess()
            let reminders = await brain.reminders.requestRemindersAccess()
            remindersGranted = alerts || reminders
            requesting = false
            // Calendar is optional; the microphone is the heart of the app.
            if micAndSpeechGranted {
                onboarded = true
            }
        }
    }
}
