import AppKit
import SwiftUI

// MARK: - To-do (local)

struct WTodoItem: Codable, Equatable, Identifiable {
    var id = UUID()
    var title: String
    var done = false
    var created = Date()
    var completed: Date? = nil
}

@MainActor
enum WTodos {
    static let store = PersistedStore<[WTodoItem]>(name: "widgets-todos", default: [
        WTodoItem(title: "Try the Hatch widgets"),
        WTodoItem(title: "Add your first task"),
    ])

    static func add(_ title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        withAnimation { store.value.insert(WTodoItem(title: t), at: 0) }
    }

    static func toggle(_ id: UUID) {
        guard let i = store.value.firstIndex(where: { $0.id == id }) else { return }
        withAnimation {
            store.value[i].done.toggle()
            store.value[i].completed = store.value[i].done ? Date() : nil
        }
    }

    static func delete(_ id: UUID) { withAnimation { store.value.removeAll { $0.id == id } } }
    static func clearDone() { withAnimation { store.value.removeAll(where: \.done) } }

    /// Open items first (newest first), then completed (most recently completed first).
    static var ordered: [WTodoItem] {
        let open = store.value.filter { !$0.done }
        let done = store.value.filter(\.done).sorted { ($0.completed ?? .distantPast) > ($1.completed ?? .distantPast) }
        return open + done
    }
}

struct WTodoTile: View {
    let ctx: WidgetContext
    @ObservedObject private var store = WTodos.store

    var body: some View {
        let m = WM(ctx)
        let open = store.value.filter { !$0.done }
        let total = store.value.count
        WTile(ctx, padding: m.short * 0.09) {
            if m.isSmall {
                ZStack {
                    WRing(progress: total == 0 ? 0 : Double(total - open.count) / Double(total), color: .blue, lineWidth: m.short * 0.07)
                    VStack(spacing: 0) {
                        Text("\(open.count)").font(m.font(0.3, .semibold)).monospacedDigit()
                        Text("to do").font(m.font(0.11, .medium)).foregroundStyle(.secondary)
                    }
                }
                .padding(m.short * 0.02)
            } else if open.isEmpty {
                WTileMessage(m: m, symbol: "checkmark.circle.fill", text: total == 0 ? "No tasks" : "All done", color: .green)
            } else {
                let perColumn = m.horizontal ? 2 : max(1, Int((m.h - m.pad) / (m.short * 0.44)))
                let columns = m.horizontal && m.isLarge ? 2 : 1
                let shown = Array(open.prefix(perColumn * columns))
                HStack(alignment: .top, spacing: m.pad) {
                    ForEach(0..<columns, id: \.self) { c in
                        VStack(alignment: .leading, spacing: m.short * 0.07) {
                            ForEach(Array(shown.dropFirst(c * perColumn).prefix(perColumn))) { item in
                                HStack(spacing: m.short * 0.07) {
                                    Button { WTodos.toggle(item.id) } label: { WCheckCircle(color: .blue, checked: item.done, size: m.short * 0.22) }
                                        .buttonStyle(WPressStyle())
                                    Text(item.title).font(m.font(0.15, .medium)).lineLimit(m.horizontal ? 1 : 2)
                                }
                                .frame(height: m.short * 0.34, alignment: .leading)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}

struct WTodoExpanded: View {
    @ObservedObject private var store = WTodos.store
    @State private var draft = ""

    var body: some View {
        let items = WTodos.ordered
        let open = items.filter { !$0.done }.count
        WPopover("To-Do", symbol: "checkmark.circle.fill", color: .blue, subtitle: open == 0 ? "All done" : "\(open) remaining", accessory: {
            if items.contains(where: \.done) {
                WPillButton(title: "Clear done", tint: .secondary) { WTodos.clearDone() }
            }
        }) {
            VStack(spacing: 8) {
                HStack {
                    TextField("Add a task", text: $draft).textFieldStyle(.roundedBorder)
                        .onSubmit { WTodos.add(draft); draft = "" }
                    WCircleButton(symbol: "plus", size: 24, tint: .blue, filled: true) { WTodos.add(draft); draft = "" }
                }
                .background(WKeyFocusEnabler())
                if items.isEmpty {
                    WPopoverMessage(symbol: "checkmark.circle", title: "Nothing to do", message: "Type above and press Return to add a task.")
                } else {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(items) { item in
                                HStack(spacing: 9) {
                                    Button { WTodos.toggle(item.id) } label: { WCheckCircle(color: .blue, checked: item.done, size: 18) }
                                        .buttonStyle(WPressStyle())
                                    Text(item.title).font(.system(size: 12.5)).lineLimit(3)
                                        .strikethrough(item.done).foregroundStyle(item.done ? .secondary : .primary)
                                    Spacer()
                                    Button { WTodos.delete(item.id) } label: {
                                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                                            .frame(width: 18, height: 18)
                                    }
                                    .buttonStyle(WPressStyle())
                                }
                                .padding(.vertical, 6).padding(.horizontal, 8)
                                .background(WRowCard(radius: 8))
                            }
                        }
                    }
                    .scrollIndicators(.never)
                }
            }
        }
    }
}

// MARK: - Quick notes (per instance)

private let wNoteYellow = Color(red: 1.0, green: 0.84, blue: 0.26)

struct WNoteTile: View {
    let ctx: WidgetContext
    @ObservedObject private var storage = WidgetStorage.shared
    @Environment(\.wPreview) private var preview

    var body: some View {
        let m = WM(ctx)
        let stored = storage.get(ctx.instanceID, "text") ?? ""
        let text = stored.isEmpty && preview ? "Buy oat milk\nCall Alex re: trip\nIdeas: dark dock theme" : stored
        WTile(ctx, tint: wNoteYellow, padding: m.short * 0.1) {
            if text.isEmpty {
                WTileMessage(m: m, symbol: "note.text", text: m.isSmall ? nil : "Click to write a note", color: .orange)
            } else if m.isSmall {
                VStack(alignment: .leading, spacing: 1) {
                    Image(systemName: "note.text").font(m.font(0.16)).foregroundStyle(.orange)
                    Text(text).font(m.font(0.12, .medium, design: .default)).lineLimit(3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else {
                Text(text)
                    .font(m.font(m.horizontal ? 0.15 : 0.14, .medium, design: .default))
                    .lineLimit(nil)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}

struct WNoteExpanded: View {
    let ctx: WidgetContext
    @ObservedObject private var storage = WidgetStorage.shared

    var body: some View {
        let binding = storage.binding(ctx.instanceID, "text")
        WPopover("Quick Note", symbol: "note.text", color: .orange, subtitle: "\(binding.wrappedValue.count) characters", accessory: {
            HStack(spacing: 4) {
                WCircleButton(symbol: "doc.on.doc", size: 24, help: "Copy") { WSystem.copy(binding.wrappedValue) }
                WCircleButton(symbol: "trash", size: 24, help: "Clear") { binding.wrappedValue = "" }
            }
        }) {
            TextEditor(text: binding)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(wNoteYellow.opacity(0.16)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(wNoteYellow.opacity(0.4)))
                .background(WKeyFocusEnabler())
        }
    }
}
