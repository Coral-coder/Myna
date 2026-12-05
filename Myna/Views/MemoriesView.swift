import SwiftData
import SwiftUI

/// Your memory — the durable facts Myna has distilled about you, plus outside
/// wisdom worth keeping. Omi's "second brain", on-device. Browse, add your own,
/// pin the ones that matter, and set aside the ones that don't.
struct MemoriesView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(
        filter: #Predicate<Memory> { !$0.archived },
        sort: [SortDescriptor(\Memory.createdAt, order: .reverse)]
    )
    private var memories: [Memory]

    @State private var draft = ""
    @FocusState private var adding: Bool

    private var grouped: [(MemoryCategory, [Memory])] {
        MemoryCategory.allCases.compactMap { category in
            let items = memories
                .filter { $0.category == category }
                .sorted { a, b in a.pinned != b.pinned ? a.pinned : a.createdAt > b.createdAt }
            return items.isEmpty ? nil : (category, items)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            OmiPageTitle(title: "Memories")
                .padding(.horizontal, Omi.Space.md)
            ScrollView {
                VStack(alignment: .leading, spacing: Omi.Space.lg) {
                    addRow
                    if memories.isEmpty {
                        emptyState
                    } else {
                        ForEach(grouped, id: \.0) { category, items in
                            VStack(alignment: .leading, spacing: Omi.Space.xs) {
                                SectionHeading(icon: category.icon, title: category.title)
                                    .padding(.horizontal, Omi.Space.xxs)
                                    .padding(.bottom, Omi.Space.xxs)
                                ForEach(items) { memory in row(memory) }
                            }
                        }
                    }
                }
                .padding(.horizontal, Omi.Space.md)
                .padding(.top, Omi.Space.xs)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var addRow: some View {
        HStack(spacing: 8) {
            TextField("Add something to remember", text: $draft, axis: .vertical)
                .font(Omi.Font.subhead)
                .foregroundStyle(Omi.textPrimary)
                .lineLimit(1...3)
                .focused($adding)
                .onSubmit(addManual)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: Omi.Radius.xl, style: .continuous).fill(Omi.surface1))
            Button(action: addManual) {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(canAdd ? Omi.onAccent : Omi.textDisabled)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(canAdd ? Omi.accent : Omi.surface3))
                    .frame(width: 44, height: 44)
            }
            .disabled(!canAdd)
            .accessibilityLabel("Add memory")
        }
    }

    private var canAdd: Bool {
        !draft.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Omi's memory row: the fact in 15 pt reading ink on a card, a pin when
    /// it is pinned, and the row's menu at the trailing edge.
    private func row(_ memory: Memory) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if memory.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Omi.textSecondary)
                    .padding(.top, 3)
            }
            Text(memory.content)
                .font(Omi.Font.subhead)
                .lineSpacing(5)
                .foregroundStyle(Omi.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            Menu {
                Button { memory.pinned.toggle(); try? modelContext.save() } label: {
                    Label(memory.pinned ? "Unpin" : "Pin", systemImage: memory.pinned ? "pin.slash" : "pin")
                }
                Button { memory.archived = true; try? modelContext.save() } label: {
                    Label("Set aside", systemImage: "archivebox")
                }
                Button(role: .destructive) { modelContext.delete(memory); try? modelContext.save() } label: {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Omi.textTertiary)
                    .frame(width: 32, height: 24)
            }
            .accessibilityLabel("Memory options")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .omiCard(radius: Omi.Radius.md)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nothing remembered yet")
                .font(Omi.Font.title3)
                .foregroundStyle(Omi.textPrimary)
            Text("As Myna hears your conversations, it keeps the durable facts about you here: your preferences, people, projects, plus any outside wisdom worth holding onto. You can add your own above.")
                .font(Omi.Font.subhead)
                .foregroundStyle(Omi.textSecondary)
        }
        .padding(.top, 20)
        .padding(.horizontal, Omi.Space.xxs)
    }

    private func addManual() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        modelContext.insert(Memory(content: text, category: .system, manuallyAdded: true))
        try? modelContext.save()
        draft = ""
        adding = false
    }
}
