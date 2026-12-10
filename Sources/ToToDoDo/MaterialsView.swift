import AppKit
import Core
import SwiftUI

/// Pasted texts (transcripts, notes): minutes from the agent and action items
/// the user turns into tasks.
struct MaterialsView: View {
    @EnvironmentObject var model: AppModel
    @LocalState private var showNew = false

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Button { showNew = true } label: { Label("Вставить текст", systemImage: "doc.on.clipboard") }
                        .help("Новый материал: транскрипт, заметки, переписка")
                    Spacer()
                }
                .padding(10)
                Divider()
                if model.materials.isEmpty {
                    ContentUnavailableView("Материалов нет", systemImage: "doc.text",
                                           description: Text("Вставьте транскрипт встречи или заметки — агент сделает минуты и предложит задачи."))
                        .frame(maxHeight: .infinity)
                } else {
                    List(selection: $model.selectedMaterial) {
                        ForEach(model.materials) { m in MaterialRow(material: m).tag(m.id) }
                    }
                }
            }
            .frame(minWidth: 240, idealWidth: 290, maxWidth: 380)
            .onDrop(of: [.utf8PlainText, .plainText, .fileURL], isTargeted: nil) { providers in
                loadDropped(providers)
            }

            Group {
                if let m = model.material(model.selectedMaterial) {
                    MaterialDetail(material: m).id(m.id)
                } else {
                    ContentUnavailableView("Выберите материал", systemImage: "doc.text")
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $showNew) { NewMaterialSheet() }
        .onReceive(NotificationCenter.default.publisher(for: .newMaterial)) { _ in showNew = true }
    }

    func loadDropped(_ providers: [NSItemProvider]) -> Bool {
        var ok = false
        for p in providers {
            if p.canLoadObject(ofClass: URL.self) {
                ok = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.isFileURL, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
                    let name = url.deletingPathExtension().lastPathComponent
                    Task { @MainActor in model.addMaterial(title: name, body: text, hint: "") }
                }
            } else if p.canLoadObject(ofClass: String.self) {
                ok = true
                _ = p.loadObject(ofClass: String.self) { s, _ in
                    guard let s, TaskDrag.ids(s) == nil else { return }
                    Task { @MainActor in model.addMaterial(title: nil, body: s, hint: "") }
                }
            }
        }
        return ok
    }
}

extension Notification.Name {
    static let newMaterial = Notification.Name("totododo.newMaterial")
}

struct MaterialRow: View {
    let material: SourceMaterial

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(material.title).lineLimit(2)
            HStack(spacing: 6) {
                MaterialStatusBadge(status: material.status)
                let open = material.items.filter { $0.taskID == nil && !$0.dismissed }.count
                if open > 0 { Text("пунктов: \(open)").foregroundStyle(.secondary) }
                Spacer()
                Text(material.createdAt.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.tertiary)
            }
            .sFont(.caption)
        }
        .padding(.vertical, 2)
    }
}

struct MaterialStatusBadge: View {
    let status: MaterialStatus

    var body: some View {
        switch status {
        case .new: Label(status.title, systemImage: "circle.dashed").foregroundStyle(.secondary)
        case .processing: Label(status.title, systemImage: "sparkles").foregroundStyle(.purple)
        case .done: Label(status.title, systemImage: "checkmark.circle").foregroundStyle(.green)
        case .failed: Label(status.title, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        }
    }
}

struct NewMaterialSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @LocalState private var title = ""
    @LocalState private var text = ""
    @LocalState private var hint = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Новый материал").sFont(.title3, weight: .semibold)
            TextField("Название (необязательно)", text: $title)
            TextEditor(text: $text)
                .sFont(.body)
                .frame(minHeight: 260)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Вставьте текст: транскрипт встречи, заметки, переписку…")
                            .foregroundStyle(.tertiary).padding(6).allowsHitTesting(false)
                    }
                }
                .border(Color.secondary.opacity(0.2))
            TextField("Подсказка агенту", text: $hint, prompt: Text("Например: я — Юра; это синк по релизу; важны сроки"), axis: .vertical)
            HStack {
                Button("Из буфера обмена") {
                    if let s = NSPasteboard.general.string(forType: .string) { text = s }
                }
                Text("\(text.count) символов").sFont(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Отмена") { dismiss() }
                Button("Сохранить") {
                    if model.addMaterial(title: title, body: text, hint: hint) != nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 640)
        .onAppear {
            // Most of the time the text is already on the clipboard.
            if text.isEmpty, let s = NSPasteboard.general.string(forType: .string), s.count > 200 { text = s }
        }
    }
}

struct MaterialDetail: View {
    @EnvironmentObject var model: AppModel
    let material: SourceMaterial
    @LocalState private var title = ""
    @LocalState private var hint = ""
    @LocalState private var picked: Set<String> = []
    @LocalState private var showSource = false
    @LocalState private var copied = false
    @LocalState private var confirmDelete = false

    var openItems: [MaterialItem] { material.items.filter { !taskExists($0) && !$0.dismissed } }

    func taskExists(_ i: MaterialItem) -> Bool { i.taskID.map { model.task($0) != nil } ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TextField("Название", text: $title)
                    .textFieldStyle(.plain)
                    .sFont(.title2, weight: .semibold)
                    .onSubmit { model.renameMaterial(material.id, title) }
                HStack(spacing: 10) {
                    MaterialStatusBadge(status: material.status)
                    if let p = material.processedAt { Text("обработан \(p.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(.secondary) }
                    if let e = material.error, material.status == .failed { Text(e).foregroundStyle(.red) }
                    Spacer()
                    if let run = material.runID {
                        Button("Запуск агента") { OpenWindow.open("agent") }.buttonStyle(.link).help(run)
                    }
                }
                .sFont(.callout)

                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Подсказка агенту", text: $hint, prompt: Text("кто вы, что за встреча, на чём сфокусироваться"), axis: .vertical)
                        HStack {
                            Button {
                                model.processMaterial(material, hint: hint)
                            } label: {
                                Label(material.status == .new ? "Обработать" : "Обработать заново", systemImage: "sparkles")
                            }
                            .disabled(material.status == .processing)
                            if material.status == .processing { ProgressView().controlSize(.small) }
                            Spacer()
                            Text("Агент сделает минуты и предложит пункты; задачи создаёте вы.").sFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !material.minutes.isEmpty {
                    HStack {
                        Text("Минуты").sFont(.headline)
                        Spacer()
                        Button(copied ? "Скопировано" : "Скопировать") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(material.minutes, forType: .string)
                            copied = true
                        }
                    }
                    MarkdownText(text: material.minutes)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                }

                if !material.items.isEmpty {
                    HStack {
                        Text("Пункты").sFont(.headline)
                        Spacer()
                        if !openItems.isEmpty {
                            Button(picked.isEmpty ? "Выбрать мои" : "Снять выбор") {
                                picked = picked.isEmpty ? Set(openItems.filter(\.mine).map(\.id)) : []
                            }
                            Button("Создать задачи (\(picked.count))") {
                                model.createTasks(fromItems: Array(picked))
                                picked = []
                            }
                            .disabled(picked.isEmpty)
                            .keyboardShortcut(.return, modifiers: .command)
                        }
                    }
                    ForEach(material.items) { item in itemRow(item) }
                }

                DisclosureGroup("Исходный текст (\(material.body.count) символов)", isExpanded: $showSource) {
                    Text(material.body)
                        .sFont(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                }

                HStack {
                    Spacer()
                    Button("Удалить материал", role: .destructive) { confirmDelete = true }
                }
            }
            .padding(18)
        }
        .onAppear {
            title = material.title
            hint = material.hint
        }
        .onChange(of: material.title) { _, t in title = t }
        .confirmationDialog("Удалить «\(material.title)»?", isPresented: $confirmDelete) {
            Button("Удалить", role: .destructive) { model.deleteMaterial(material.id) }
        } message: {
            Text("Минуты и исходный текст удалятся. Созданные задачи останутся.")
        }
    }

    @ViewBuilder func itemRow(_ item: MaterialItem) -> some View {
        let hasTask = taskExists(item)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if hasTask {
                Image(systemName: "checkmark.square.fill").foregroundStyle(.green).help("Задача создана")
            } else {
                Toggle("", isOn: Binding(get: { picked.contains(item.id) }, set: { on in
                    if on { picked.insert(item.id) } else { picked.remove(item.id) }
                }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(item.dismissed)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.text).strikethrough(item.dismissed).foregroundStyle(item.dismissed ? .secondary : .primary)
                HStack(spacing: 8) {
                    if item.mine { Label("моё", systemImage: "person.fill").foregroundStyle(Color.accentColor) }
                    if let o = item.owner, !item.mine { Label(o, systemImage: "person") }
                    if let d = item.dueAt { Label(DueFormat.short(d), systemImage: "calendar") }
                    if hasTask, let tid = item.taskID {
                        Button("открыть задачу") {
                            model.sidebar = .all
                            model.selection = [tid]
                            model.showInspector = true
                        }
                        .buttonStyle(.link)
                    }
                }
                .sFont(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if !hasTask {
                Button(item.dismissed ? "Вернуть" : "Не нужно") { model.dismissItem(item.id, !item.dismissed); picked.remove(item.id) }
                    .buttonStyle(.borderless).sFont(.caption)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Block-level Markdown (headings, bullets) rendered line by line; inline
/// formatting via AttributedString.
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                line(raw)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder func line(_ raw: String) -> some View {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.isEmpty {
            Spacer().frame(height: 4)
        } else if t.hasPrefix("#") {
            let level = t.prefix { $0 == "#" }.count
            inline(String(t.dropFirst(level)).trimmingCharacters(in: .whitespaces))
                .sFont(level <= 1 ? .title3 : .headline, weight: .semibold)
                .padding(.top, 6)
        } else if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("• ") {
            let indent = raw.prefix { $0 == " " }.count / 2
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•").foregroundStyle(.secondary)
                inline(String(t.dropFirst(2)))
            }
            .padding(.leading, CGFloat(indent) * 14)
        } else if let r = t.range(of: #"^\d+[.)] "#, options: .regularExpression) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(t[r]).trimmingCharacters(in: .whitespaces)).foregroundStyle(.secondary)
                inline(String(t[r.upperBound...]))
            }
        } else {
            inline(t)
        }
    }

    func inline(_ s: String) -> Text {
        Text((try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s))
    }
}
