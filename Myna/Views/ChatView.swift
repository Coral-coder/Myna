import SwiftData
import SwiftUI

/// Ask Myna anything about your life. It answers from your conversations,
/// lists, calendar and reminders, all on-device. Laid out like Omi's chat:
/// your words in a bubble, Myna's as plain text.
struct ChatView: View {
    @EnvironmentObject private var brain: MynaBrain
    @AppStorage("myna.userName") private var userName = ""
    @Query private var notes: [ConversationNote]

    @State private var messages: [Message] = []
    @State private var draft = ""
    @State private var sending = false
    @FocusState private var inputFocused: Bool

    struct Message: Identifiable, Equatable {
        enum Role { case me, myna }
        let id = UUID()
        let role: Role
        var text: String
    }

    private let suggestions = [
        "What did I say I'd do today?",
        "Summarize my last conversation",
        "What have I been thinking about lately?",
        "What's on my calendar this week?",
    ]

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    if messages.isEmpty {
                        emptyState
                            .padding(.top, 28)
                            .padding(.horizontal, 18)
                    } else {
                        LazyVStack(spacing: 14) {
                            ForEach(messages) { bubble($0) }
                            if sending { thinking.id("thinking") }
                        }
                        .padding(.horizontal, Omi.Space.md)
                        .padding(.top, 16)
                        .padding(.bottom, 8)
                    }
                }
                .onChange(of: messages) { _, _ in scrollToEnd(proxy) }
                .onChange(of: sending) { _, _ in scrollToEnd(proxy) }
            }
            inputBar
        }
    }

    private var header: some View {
        OmiPageTitle(title: "Ask Myna") {
            if !messages.isEmpty {
                OmiCircleButton(systemImage: "square.and.pencil", label: "New chat") {
                    withAnimation { messages.removeAll() }
                }
            }
        }
        .padding(.leading, Omi.Space.md)
        .padding(.trailing, Omi.Space.sm)
    }

    /// Omi's chat opening: a greeting in large type, today's conversation
    /// count when there is one, the question in a quieter line, then starters.
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(greeting + ".")
                .font(.system(size: 28, weight: .semibold))
                .tracking(-0.7)
                .foregroundStyle(Omi.textPrimary)
            if todayCount > 0 {
                Text(todayCount == 1 ? "1 conversation today." : "\(todayCount) conversations today.")
                    .font(.system(size: 28, weight: .semibold))
                    .tracking(-0.7)
                    .foregroundStyle(Omi.textPrimary)
            }
            Text("What do you want to know?")
                .font(.system(size: 20, weight: .medium))
                .tracking(-0.2)
                .foregroundStyle(Omi.textSecondary)
            Text("Answers come from your conversations, lists, calendar and reminders, on this iPhone.")
                .font(Omi.Font.footnote)
                .foregroundStyle(Omi.textTertiary)
                .padding(.top, 2)
            VStack(spacing: 8) {
                ForEach(suggestions, id: \.self) { s in
                    Button { send(s) } label: {
                        HStack(spacing: 12) {
                            Text(s)
                                .font(Omi.Font.subhead)
                                .foregroundStyle(Omi.textPrimary)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Omi.textTertiary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .omiCard(radius: Omi.Radius.md)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: .now)
        let base = hour < 12 ? "Good morning" : (hour < 18 ? "Good afternoon" : "Good evening")
        let name = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? base : "\(base), \(name)"
    }

    private var todayCount: Int {
        notes.filter { Calendar.current.isDateInToday($0.createdAt) }.count
    }

    /// Omi's messages: yours in a `messageSurface` bubble at the trailing
    /// edge, 40 pt in from the leading one; Myna's as plain text.
    @ViewBuilder
    private func bubble(_ m: Message) -> some View {
        if m.role == .me {
            Text(m.text)
                .font(Omi.Font.callout)
                .foregroundStyle(Omi.textPrimary)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: Omi.Radius.lg, style: .continuous).fill(Omi.messageSurface))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 40)
                .id(m.id)
        } else {
            Text(m.text)
                .font(Omi.Font.callout)
                .foregroundStyle(Omi.textPrimary)
                .lineSpacing(3)
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(m.id)
        }
    }

    private var thinking: some View {
        HStack(spacing: 5) {
            ForEach(0..<3) { i in
                Circle()
                    .fill(Omi.textTertiary)
                    .frame(width: 6, height: 6)
                    .scaleEffect(sending ? 1 : 0.6)
                    .animation(.easeInOut(duration: 0.6).repeatForever().delay(Double(i) * 0.15), value: sending)
            }
            Spacer()
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 8)
    }

    /// Omi's composer: a `surface2` pill field and a 38 pt send circle, white
    /// when there is something to send.
    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask anything", text: $draft, axis: .vertical)
                .font(Omi.Font.callout)
                .foregroundStyle(Omi.textPrimary)
                .lineLimit(1...5)
                .focused($inputFocused)
                .onSubmit { send(draft) }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Omi.surface2))
            Button { send(draft) } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(canSend ? Omi.onAccent : Omi.textDisabled)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(canSend ? Omi.accent : Omi.surface3))
                    .frame(width: 44, height: 44)
            }
            .disabled(!canSend)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, Omi.Space.md)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !sending
    }

    private func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sending else { return }
        inputFocused = false
        draft = ""
        messages.append(Message(role: .me, text: trimmed))
        sending = true
        Task {
            let reply = await brain.handleTyped(trimmed)
            await MainActor.run {
                sending = false
                messages.append(Message(role: .myna, text: reply.isEmpty ? "…" : reply))
            }
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) {
            if sending {
                proxy.scrollTo("thinking", anchor: .bottom)
            } else if let last = messages.last {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }
}
