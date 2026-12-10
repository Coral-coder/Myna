import SwiftData
import SwiftUI

/// Home, laid out like Omi's: what is capturing now at the top, then every
/// conversation Myna has scribed, newest first, grouped under day headers.
/// Each row is a rounded card with a tile, the title, a short overview, and
/// the start time and length.
struct NotesListView: View {
    /// Opens a page from the shell (Neural Core for the model prompt).
    var openRoute: (RootView.Route) -> Void = { _ in }

    @Query(sort: \ConversationNote.createdAt, order: .reverse) private var notes: [ConversationNote]
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var pilot: ConversationPilot
    @EnvironmentObject private var listener: SpeechListener
    @EnvironmentObject private var bee: BeeManager
    @EnvironmentObject private var modelManager: ModelManager

    var body: some View {
        VStack(spacing: 0) {
            OmiPageTitle(title: "Home")
                .padding(.horizontal, Omi.Space.md)
                .padding(.bottom, Omi.Space.xxs)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if showsLiveCard {
                        LiveCaptureCard()
                    }

                    if !modelManager.hasAnyModelInstalled {
                        modelPrompt
                    }

                    if notes.isEmpty {
                        emptyState
                    } else {
                        ForEach(Array(groupedDays.enumerated()), id: \.element) { index, day in
                            DayHeader(label: dayLabel(day), isFirst: index == 0 && !showsLiveCard && modelManager.hasAnyModelInstalled)
                            ForEach(notesByDay[day] ?? []) { note in
                                NavigationLink(value: note.id) {
                                    ConversationRow(note: note)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        modelContext.delete(note)
                                        try? modelContext.save()
                                    } label: {
                                        Label("Delete Note", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, Omi.Space.xl)
            }
            .scrollIndicators(.hidden)
        }
        .navigationDestination(for: UUID.self) { id in
            if let note = notes.first(where: { $0.id == id }) {
                NoteDetailView(note: note)
            }
        }
    }

    private var showsLiveCard: Bool {
        pilot.phase != .idle || bee.pairing == .streaming || listener.usingExternalSource || pilot.queuedCount > 0
    }

    private var notesByDay: [Date: [ConversationNote]] {
        Dictionary(grouping: notes) { Calendar.current.startOfDay(for: $0.createdAt) }
    }

    private var groupedDays: [Date] {
        notesByDay.keys.sorted(by: >)
    }

    /// "Today", "Yesterday", "Wed, Sep 23", with the year when it is not this one.
    private func dayLabel(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        if calendar.isDate(day, equalTo: .now, toGranularity: .year) {
            return day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
        return day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
    }

    /// Shown only while no on-device model is installed: notes need one.
    private var modelPrompt: some View {
        Button { openRoute(.models) } label: {
            HStack(spacing: 12) {
                RowTile { Image(systemName: "arrow.down.circle").font(.system(size: 17, weight: .medium)) }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Install your AI scribe")
                        .font(Omi.Font.callout)
                        .foregroundStyle(Omi.textPrimary)
                        .lineLimit(1)
                    Text("Notes need an on-device model. Get one in Neural Core.")
                        .font(Omi.Font.subhead)
                        .foregroundStyle(Omi.textTertiary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Omi.textDisabled)
            }
            .padding(14)
            .frame(minHeight: Omi.minTapTarget)
            .omiCard(radius: Omi.Radius.xl)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .padding(.horizontal, Omi.Space.md)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No conversations yet")
                .font(Omi.Font.title3)
                .foregroundStyle(Omi.textPrimary)
            Text("Tap the microphone to start listening, or connect your Bee Bracelet in Backstage (the gear at the top). When a conversation winds down, its note appears here.")
                .font(Omi.Font.subhead)
                .foregroundStyle(Omi.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Omi.Space.lg)
        .padding(.top, 40)
    }
}

/// A day group header (Omi `DateListItem`): 17 pt semibold, 44 pt tall.
private struct DayHeader: View {
    let label: String
    let isFirst: Bool

    var body: some View {
        Text(label)
            .font(Omi.Font.headline)
            .foregroundStyle(Omi.textPrimary)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.leading, 20)
            .padding(.trailing, Omi.Space.md)
            .padding(.top, isFirst ? 0 : 6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The 36 pt rounded tile at a row's start (Omi `HomeRowTile`).
struct RowTile<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .foregroundStyle(Omi.textPrimary)
            .frame(width: 36, height: 36)
            .background(RoundedRectangle(cornerRadius: Omi.Radius.md, style: .continuous).fill(Omi.surface2))
    }
}

/// One conversation on Home (Omi `ConversationListItem` in a `HomeRowShell`):
/// an 8 pt gap above, 16 pt sides, a `surface1` card with 24 pt corners,
/// 14 pt padding, the tile, the title, the overview, and "9:00 AM · 25m".
private struct ConversationRow: View {
    let note: ConversationNote

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RowTile {
                Image(systemName: note.sourceRef.isEmpty ? "iphone" : "wave.3.right")
                    .font(.system(size: 15, weight: .medium))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(note.title.isEmpty ? "Untitled conversation" : note.title)
                    .font(Omi.Font.callout)
                    .foregroundStyle(Omi.textPrimary)
                    .lineLimit(1)
                if !snippet.isEmpty {
                    Text(snippet)
                        .font(Omi.Font.footnote)
                        .foregroundStyle(Omi.textSecondary)
                        .lineSpacing(2)
                        .lineLimit(2)
                        .padding(.top, 1)
                }
                metaRow
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .omiCard(radius: Omi.Radius.xl)
        .contentShape(RoundedRectangle(cornerRadius: Omi.Radius.xl, style: .continuous))
        .padding(.top, 8)
        .padding(.horizontal, Omi.Space.md)
        .accessibilityElement(children: .combine)
    }

    /// The overview, or the start of what was said when there is none.
    private var snippet: String {
        let overview = note.overview.trimmingCharacters(in: .whitespacesAndNewlines)
        if !overview.isEmpty { return overview }
        return String(note.transcript.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
    }

    private var metaRow: some View {
        HStack(spacing: 8) {
            Text("\(note.startedAt.formatted(date: .omitted, time: .shortened)) · \(note.durationMinutes)m")
                .font(Omi.Font.subhead)
                .foregroundStyle(Omi.textTertiary)
                .lineLimit(1)
            if !note.actionItems.isEmpty {
                Image(systemName: "checklist")
                    .font(.system(size: 13))
                    .foregroundStyle(Omi.textSecondary)
                    .accessibilityLabel("\(note.actionItems.count) tasks")
            }
            if !note.detectedEvents.isEmpty {
                Image(systemName: "calendar")
                    .font(.system(size: 13))
                    .foregroundStyle(Omi.textSecondary)
                    .accessibilityLabel("\(note.detectedEvents.count) events")
            }
        }
        .padding(.top, 2)
    }
}

/// What is capturing right now (Omi `LiveCaptureCard`, compact): the source,
/// a live dot and the status, the latest words, and Compose when there is
/// enough to make a note.
private struct LiveCaptureCard: View {
    @EnvironmentObject private var pilot: ConversationPilot
    @EnvironmentObject private var listener: SpeechListener
    @EnvironmentObject private var bee: BeeManager

    private var isLive: Bool { pilot.phase == .listening || listener.usingExternalSource }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                RowTile {
                    Image(systemName: bee.pairing == .streaming ? "wave.3.right" : "mic.fill")
                        .font(.system(size: 15, weight: .medium))
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 2) {
                        if isLive {
                            OmiLiveDot(size: 7)
                                .frame(width: 16, height: 16)
                        }
                        Text(status)
                            .font(Omi.Font.callout)
                            .foregroundStyle(Omi.textPrimary)
                            .lineLimit(1)
                    }
                    Text(detail)
                        .font(Omi.Font.subhead)
                        .foregroundStyle(Omi.textTertiary)
                        .lineLimit(2)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 0)
                if pilot.hasMeaningfulContent {
                    Button("Compose") { pilot.composeNow() }
                        .buttonStyle(OmiButtonStyle(variant: .secondary, compact: true, pill: true))
                        .accessibilityHint("Wraps up this conversation into a note now")
                }
            }

            if isLive {
                LevelMeter(level: listener.audioLevel)
            }
        }
        .padding(14)
        .omiCard(radius: Omi.Radius.xl)
        .padding(.top, 8)
        .padding(.horizontal, Omi.Space.md)
        .animation(.easeOut(duration: 0.25), value: listener.liveTranscript)
    }

    private var status: String {
        switch pilot.phase {
        case .listening: return "Listening"
        case .composing: return "Writing notes"
        case .idle:
            if bee.pairing == .streaming { return bee.audioActive ? "Bee is live" : "Bee connected" }
            return pilot.queuedCount > 0 ? "Waiting to compose" : "Standing by"
        }
    }

    private var detail: String {
        if !listener.liveTranscript.isEmpty { return listener.liveTranscript }
        if let last = pilot.liveTranscriptTail.last?.text, !last.isEmpty { return last }
        switch pilot.phase {
        case .composing:
            return "The on-device model is writing notes from what it just heard."
        case .listening:
            return "Say something and it appears here. Say \u{201C}Myna\u{201D} to ask for anything."
        case .idle:
            if pilot.queuedCount > 0 {
                return pilot.queuedCount == 1 ? "1 conversation waiting to compose" : "\(pilot.queuedCount) conversations waiting to compose"
            }
            return bee.pairing == .streaming ? "Listening through the bracelet." : "Tap the microphone to start."
        }
    }
}

/// A row of thin bars that follow the microphone level.
private struct LevelMeter: View {
    let level: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<36, id: \.self) { i in
                    let wobble = 0.4 + 0.6 * abs(sin(t * 3 + Double(i) * 0.5))
                    Capsule()
                        .fill(Omi.textPrimary.opacity(level > 0.02 ? 0.85 : 0.25))
                        .frame(width: 3, height: max(3, CGFloat(3 + 20 * level * wobble)))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
        }
        .frame(height: 24)
        .accessibilityHidden(true)
    }
}
