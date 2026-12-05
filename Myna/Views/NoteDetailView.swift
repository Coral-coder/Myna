import EventKit
import SwiftData
import SwiftUI

/// A single note, laid out like Omi's conversation page: a large title, fact
/// chips under it, then Summary and Transcript tabs. One-tap export to Apple
/// Notes and calendar scheduling for any meetings Myna overheard being planned.
struct NoteDetailView: View {
    @Bindable var note: ConversationNote
    @EnvironmentObject private var pilot: ConversationPilot
    @Environment(\.modelContext) private var modelContext
    @State private var scheduleError: String?
    @State private var tab: DetailTab = .summary

    enum DetailTab: String, CaseIterable {
        case summary = "Summary"
        case transcript = "Transcript"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                tabs
                    .padding(.top, Omi.Space.sm)
                switch tab {
                case .summary: summary
                case .transcript: transcriptTab
                }
            }
            .padding(.horizontal, Omi.Space.md)
            .padding(.bottom, Omi.Space.xxl)
        }
        .scrollIndicators(.hidden)
        .background(Omi.surface0.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // "Save to Notes" lives in the share sheet: choose Notes there.
                ShareLink(item: note.exportText, subject: Text(note.title)) {
                    Label("Send to Apple Notes", systemImage: "square.and.arrow.up")
                        .foregroundStyle(Omi.textPrimary)
                }
            }
        }
        .alert("Couldn't schedule", isPresented: .init(
            get: { scheduleError != nil },
            set: { if !$0 { scheduleError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(scheduleError ?? "")
        }
        .toolbarBackground(Omi.surface0, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(note.title.isEmpty ? "Untitled conversation" : note.title)
                .font(Omi.Font.title1)
                .tracking(-0.4)
                .foregroundStyle(Omi.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            ChipFlow(spacing: 8) {
                GlowChip(text: whenLabel, icon: "calendar")
                if !note.placeName.isEmpty {
                    GlowChip(text: note.placeName, icon: "mappin.and.ellipse")
                }
                if !note.people.isEmpty {
                    GlowChip(text: peopleLabel, icon: "person.2")
                }
                GlowChip(text: note.sourceRef.isEmpty ? "iPhone" : "Bee", icon: note.sourceRef.isEmpty ? "iphone" : "wave.3.right")
                if !note.modelName.isEmpty {
                    GlowChip(text: note.modelName, icon: "cpu")
                }
            }
        }
        .padding(.top, Omi.Space.xxs)
    }

    /// "Today 12:40 PM · 14m", Omi's when chip.
    private var whenLabel: String {
        let start = note.startedAt
        let calendar = Calendar.current
        let day: String
        if calendar.isDateInToday(start) {
            day = "Today"
        } else if calendar.isDateInYesterday(start) {
            day = "Yesterday"
        } else {
            day = start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
        return "\(day) \(start.formatted(date: .omitted, time: .shortened)) · \(note.durationMinutes)m"
    }

    private var peopleLabel: String {
        let first = note.people[0].components(separatedBy: " (").first ?? note.people[0]
        return note.people.count == 1 ? first : "\(first) + \(note.people.count - 1)"
    }

    // MARK: - Tabs

    /// Omi's tabs: 15 pt semibold labels 22 pt apart at the leading edge, the
    /// open one in primary ink with a 2 pt underline on a hairline.
    private var tabs: some View {
        HStack(spacing: 22) {
            ForEach(DetailTab.allCases, id: \.self) { item in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.easeInOut(duration: 0.2)) { tab = item }
                } label: {
                    Text(item.rawValue)
                        .font(Omi.Font.subhead.weight(.semibold))
                        .foregroundStyle(tab == item ? Omi.textPrimary : Omi.textTertiary)
                        .frame(height: 44)
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(tab == item ? Omi.textPrimary : .clear)
                                .frame(height: 2)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
            Spacer()
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Omi.hairline).frame(height: 1)
        }
    }

    // MARK: - Summary

    @ViewBuilder
    private var summary: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !note.overview.isEmpty {
                section("Overview") { Text(note.overview).noteBody() }
            }
            if !note.detailedNotes.isEmpty {
                section("Detailed notes") { Text(note.detailedNotes).noteBody() }
            }
            if !note.keyPoints.isEmpty {
                section("Key points") { bulletList(note.keyPoints) }
            }
            if !note.decisions.isEmpty {
                section("Decisions") { bulletList(note.decisions) }
            }
            if !note.actionItems.isEmpty {
                section("Action items") { actionItemsList }
            }
            if !note.detectedEvents.isEmpty {
                section("Events") { eventsList }
            }
            if !note.followUps.isEmpty {
                section("Follow-ups") { bulletList(note.followUps) }
            }
            if !note.people.isEmpty {
                section("People") { bulletList(note.people) }
            }
            if !note.photoIdentifiers.isEmpty {
                section("Photos") { NotePhotoStrip(identifiers: note.photoIdentifiers) }
            }
            if note.overview.isEmpty && note.detailedNotes.isEmpty && note.keyPoints.isEmpty
                && note.decisions.isEmpty && note.actionItems.isEmpty && note.detectedEvents.isEmpty
                && note.followUps.isEmpty {
                Text("No summary for this conversation. The transcript is in the Transcript tab.")
                    .font(Omi.Font.subhead)
                    .foregroundStyle(Omi.textTertiary)
                    .padding(.top, Omi.Space.lg)
            }
            Text("Composed entirely on this iPhone")
                .font(Omi.Font.footnote)
                .foregroundStyle(Omi.textTertiary)
                .padding(.top, Omi.Space.xl)
        }
    }

    /// A heading in Omi's summary style (17 pt semibold) and its body.
    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(Omi.Font.headline)
                .foregroundStyle(Omi.textPrimary)
                .frame(minHeight: 44, alignment: .bottomLeading)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 15)
        .padding(.bottom, Omi.Space.xxs)
    }

    private func bulletList(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\u{2022}").foregroundStyle(Omi.textTertiary)
                    Text(item).noteBody()
                }
            }
        }
    }

    /// Omi's action item rows: a circle that fills green when done, the task
    /// in callout ink, owner and due date in a quieter line.
    private var actionItemsList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(note.actionItems) { item in
                Button {
                    toggle(item)
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20))
                            .foregroundStyle(item.isDone ? Omi.success : Omi.textTertiary)
                            .frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.task)
                                .font(Omi.Font.callout)
                                .foregroundStyle(item.isDone ? Omi.textSecondary : Omi.textPrimary)
                                .strikethrough(item.isDone, color: Omi.textSecondary)
                                .multilineTextAlignment(.leading)
                            if item.owner != nil || item.due != nil {
                                Text([item.owner, item.due.map { "due \($0)" }].compactMap { $0 }.joined(separator: " · "))
                                    .font(Omi.Font.footnote)
                                    .foregroundStyle(Omi.textSecondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(item.isDone ? "Completed" : "Not completed")
            }
        }
    }

    private var eventsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(note.detectedEvents) { event in
                HStack(alignment: .center, spacing: 12) {
                    RowTile { Image(systemName: "calendar").font(.system(size: 15, weight: .medium)) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(event.title)
                            .font(Omi.Font.callout)
                            .foregroundStyle(Omi.textPrimary)
                        Text(event.startDate?.formatted(date: .abbreviated, time: .shortened) ?? "\u{201C}\(event.rawWhen)\u{201D}")
                            .font(Omi.Font.footnote)
                            .foregroundStyle(Omi.textSecondary)
                        if let location = event.location, !location.isEmpty {
                            Text(location)
                                .font(Omi.Font.footnote)
                                .foregroundStyle(Omi.textTertiary)
                        }
                    }
                    Spacer(minLength: 0)
                    if event.isScheduled {
                        GlowChip(text: "On Calendar", icon: "checkmark", tint: Omi.success)
                    } else {
                        Button("Schedule") { schedule(event) }
                            .buttonStyle(OmiButtonStyle(variant: .secondary, compact: true, pill: true))
                    }
                }
                .padding(14)
                .omiCard(radius: Omi.Radius.lg)
            }
        }
    }

    // MARK: - Transcript

    private var transcriptTab: some View {
        VStack(alignment: .leading, spacing: Omi.Space.md) {
            GlowChip(text: "Transcript · \(note.durationMinutes) min", icon: "text.alignleft")
                .padding(.top, Omi.Space.md)
            if note.transcript.isEmpty {
                Text("No transcript was kept for this conversation.")
                    .font(Omi.Font.subhead)
                    .foregroundStyle(Omi.textTertiary)
            } else {
                Text(note.transcript)
                    .font(Omi.Font.callout)
                    .foregroundStyle(Omi.words)
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Actions

    private func toggle(_ item: ActionItem) {
        guard let index = note.actionItems.firstIndex(where: { $0.id == item.id }) else { return }
        var items = note.actionItems
        items[index].isDone.toggle()
        note.actionItems = items
        try? modelContext.save()
    }

    private func schedule(_ event: DetectedEvent) {
        Task { @MainActor in
            if !pilot.scheduler.hasAccess {
                _ = await pilot.scheduler.requestAccess()
            }
            do {
                let identifier = try pilot.scheduler.schedule(event)
                if let index = note.detectedEvents.firstIndex(where: { $0.id == event.id }) {
                    var events = note.detectedEvents
                    events[index].calendarEventID = identifier
                    note.detectedEvents = events
                    try? modelContext.save()
                }
            } catch {
                scheduleError = error.localizedDescription
            }
        }
    }
}

/// Thumbnails of the photos taken during a conversation. Photos you've since
/// deleted, or that iOS no longer lets Myna see, simply don't appear.
private struct NotePhotoStrip: View {
    let identifiers: [String]
    @State private var images: [Thumbnail] = []

    private struct Thumbnail: Identifiable {
        let id: String
        let image: UIImage
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(images) { entry in
                    Image(uiImage: entry.image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 96, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
        .scrollIndicators(.hidden)
        .frame(height: images.isEmpty ? 0 : 96)
        .task(id: identifiers) {
            var loaded: [Thumbnail] = []
            for id in identifiers {
                if let image = await PhotosContext.thumbnail(for: id, side: 240) {
                    loaded.append(Thumbnail(id: id, image: image))
                }
            }
            images = loaded
        }
    }
}

private extension Text {
    func noteBody() -> some View {
        font(Omi.Font.callout)
            .foregroundStyle(Omi.words)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Lays chips out left to right, wrapping onto new lines.
struct ChipFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
