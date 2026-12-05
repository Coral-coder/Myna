import SwiftData
import SwiftUI

/// To-dos, shopping, reminders and memos: everything Myna is keeping track
/// of for you, whether you said it, typed it, or it came up in conversation.
/// Laid out like Omi's Tasks page, with filter chips for each list.
struct ListsView: View {
    @EnvironmentObject private var brain: MynaBrain
    @Query(sort: \MynaItem.createdAt) private var items: [MynaItem]

    @AppStorage("myna.lists.kind") private var kindRaw = ItemKind.todo.rawValue
    @State private var draft = ""
    @State private var showDone = false
    @FocusState private var draftFocused: Bool

    private var kind: ItemKind { ItemKind(rawValue: kindRaw) ?? .todo }

    private var open: [MynaItem] {
        let list = items.filter { $0.kind == kind && !$0.isDone }
        guard kind == .reminder else { return list }
        // Reminders read best soonest-first, undated at the end.
        return list.sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    private var done: [MynaItem] {
        items.filter { $0.kind == kind && $0.isDone }
            .sorted { ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt) }
    }

    var body: some View {
        VStack(spacing: 0) {
            OmiPageTitle(title: "Lists")
                .padding(.horizontal, Omi.Space.md)
            kindPicker
            ScrollView {
                VStack(spacing: Omi.Space.xs) {
                    composer
                        .padding(.bottom, Omi.Space.xs)

                    if open.isEmpty {
                        emptyState
                    } else {
                        VStack(spacing: Omi.Space.xs) {
                            ForEach(open) { item in
                                ItemRow(item: item)
                            }
                        }
                    }

                    if !done.isEmpty {
                        doneSection
                    }
                }
                .padding(.horizontal, Omi.Space.md)
                .padding(.top, Omi.Space.xs)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    // MARK: - Pieces

    /// Omi's filter chips: a pill per list, the selected one filled with the
    /// accent, with the open count after the label at 60 %.
    private var kindPicker: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Omi.Space.xs) {
                ForEach(ItemKind.allCases) { option in
                    let count = items.filter { $0.kind == option && !$0.isDone }.count
                    let selected = option == kind
                    Button {
                        guard !selected else { return }
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.easeInOut(duration: 0.15)) { kindRaw = option.rawValue }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: option.icon)
                                .font(.system(size: 13, weight: .semibold))
                            Text(option.title)
                            if count > 0 {
                                Text("\(count)").opacity(0.6)
                            }
                        }
                        .font(Omi.Font.subhead.weight(.medium))
                        .foregroundStyle(selected ? Omi.onAccent : Omi.textPrimary)
                        .padding(.horizontal, Omi.Space.sm)
                        .frame(minHeight: 32)
                        .background(Capsule().fill(selected ? Omi.accent : Omi.surface2))
                        .frame(minHeight: Omi.minTapTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, Omi.Space.md)
        }
        .scrollIndicators(.hidden)
    }

    private var composer: some View {
        HStack(spacing: 8) {
            TextField(placeholder, text: $draft)
                .font(Omi.Font.subhead)
                .foregroundStyle(Omi.textPrimary)
                .focused($draftFocused)
                .submitLabel(.done)
                .onSubmit(addDraft)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: Omi.Radius.xl, style: .continuous).fill(Omi.surface1))
            Button(action: addDraft) {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(draft.isEmpty ? Omi.textDisabled : Omi.onAccent)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(draft.isEmpty ? Omi.surface3 : Omi.accent))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .disabled(draft.isEmpty)
            .accessibilityLabel("Add")
        }
    }

    private var placeholder: String {
        switch kind {
        case .todo: return "Add a to-do…"
        case .shopping: return "Milk, eggs, coffee…"
        case .reminder: return "Call Mom tomorrow at 6…"
        case .memo: return "Jot something down…"
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(emptyTitle)
                .font(Omi.Font.title3)
                .foregroundStyle(Omi.textPrimary)
            Text(emptyHint)
                .font(Omi.Font.subhead)
                .foregroundStyle(Omi.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Omi.Space.xxs)
        .padding(.vertical, 28)
    }

    private var emptyTitle: String {
        switch kind {
        case .todo: return "Nothing to do"
        case .shopping: return "Shopping list is empty"
        case .reminder: return "No reminders"
        case .memo: return "No memos yet"
        }
    }

    private var emptyHint: String {
        switch kind {
        case .todo: return "Say “Myna, I need to renew my passport” —\nor just mention it in a meeting."
        case .shopping: return "Say “Myna, we're out of coffee”\nand it lands here."
        case .reminder: return "Say “Myna, remind me to call Mom at 6.”"
        case .memo: return "Say “Myna, take a note: the garage code is 4512.”"
        }
    }

    private var doneSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button {
                    withAnimation(.easeInOut) { showDone.toggle() }
                } label: {
                    HStack {
                        Text("Completed · \(done.count)")
                            .font(Omi.Font.subhead.weight(.semibold))
                            .foregroundStyle(Omi.textSecondary)
                        Image(systemName: showDone ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Omi.textTertiary)
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                if showDone {
                    Button("Clear") {
                        for item in done { brain.delete(item) }
                    }
                    .buttonStyle(.plain)
                    .font(Omi.Font.subhead.weight(.semibold))
                    .foregroundStyle(Omi.textPrimary)
                }
            }

            if showDone {
                ForEach(done.prefix(40)) { item in
                    ItemRow(item: item)
                }
            }
        }
        .padding(.top, Omi.Space.sm)
    }

    // MARK: - Actions

    private func addDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        switch kind {
        case .shopping:
            brain.add(.shopping, texts: CommandParser.splitItems(text), source: .typed)
        case .reminder, .todo:
            if let match = TimePhrase.find(in: text), match.hasTime || kind == .reminder {
                brain.add(.reminder, texts: [match.remainder.isEmpty ? text : match.remainder], due: match.date, source: .typed)
            } else {
                brain.add(kind, texts: [text], source: .typed)
            }
        case .memo:
            brain.add(.memo, texts: [text], source: .typed)
        }
        draft = ""
        draftFocused = true
    }
}

private struct ItemRow: View {
    @Bindable var item: MynaItem
    @EnvironmentObject private var brain: MynaBrain

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if item.kind != .memo {
                Button {
                    withAnimation(.snappy) { brain.setDone(item, !item.isDone) }
                } label: {
                    Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(item.isDone ? Omi.success : Omi.textTertiary)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.text)
                    .font(Omi.Font.callout)
                    .foregroundStyle(item.isDone ? Omi.textSecondary : Omi.textPrimary)
                    .strikethrough(item.isDone, color: Omi.textSecondary)
                HStack(spacing: 8) {
                    if let due = item.dueDate {
                        Label(due.formatted(date: .abbreviated, time: .shortened), systemImage: "bell.fill")
                            .foregroundStyle(due < .now && !item.isDone ? Omi.danger : Omi.textSecondary)
                    }
                    Label(sourceLabel, systemImage: item.source.icon)
                        .foregroundStyle(Omi.textTertiary)
                }
                .font(Omi.Font.footnote)
                .labelStyle(.titleAndIcon)
                if !item.detail.isEmpty {
                    Text(item.detail)
                        .font(Omi.Font.footnote)
                        .foregroundStyle(Omi.textTertiary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Omi.Space.md)
        .padding(.vertical, Omi.Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .omiCard(radius: Omi.Radius.md)
        .contextMenu {
            Button(role: .destructive) {
                brain.delete(item)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private var sourceLabel: String {
        switch item.source {
        case .voice: return "Said"
        case .typed: return "Typed"
        case .conversation: return "Heard"
        case .siri: return "Siri"
        }
    }
}
