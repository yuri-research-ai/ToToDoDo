import Foundation
import Testing
@testable import Core

@Suite struct MaterialTests {
    @Test func createProcessAndPick() throws {
        let s = try makeStore()
        let m = try s.createMaterial(body: "\n  Созвон по релизу\nПетя: выкатим в пятницу\nЯ: проверю миграции\n")
        #expect(m.title == "Созвон по релизу")
        #expect(m.status == .new)
        #expect(m.body.hasPrefix("Созвон"))

        try s.setMaterialStatus(id: m.id, .processing, runID: "r1")
        let done = try s.saveMinutes(id: m.id, minutes: "## Итоги\n- релиз в пятницу", title: "Релиз: созвон", items: [
            ProposedItem(text: "Проверить миграции", mine: true),
            ProposedItem(text: "Выкатить релиз", owner: "Петя"),
            ProposedItem(text: "   "),
        ], actor: "claude")
        #expect(done.status == .done)
        #expect(done.title == "Релиз: созвон")
        #expect(done.items.map(\.text) == ["Проверить миграции", "Выкатить релиз"])
        #expect(done.runID == "r1")

        let tasks = try s.createTasks(fromItems: done.items.map(\.id))
        #expect(tasks.count == 2)
        #expect(tasks[0].status == .todo)
        #expect(tasks[1].status == .waiting, "someone else's item waits")
        #expect(tasks[1].notes.contains("Исполнитель: Петя"))
        #expect(tasks[0].links.first?.url == SourceMaterial.url(m.id))
        // Idempotent: picking again creates nothing.
        #expect(try s.createTasks(fromItems: done.items.map(\.id)).isEmpty)

        // Reprocessing keeps items that became tasks and replaces the rest.
        let again = try s.saveMinutes(id: m.id, minutes: "v2", title: nil, items: [ProposedItem(text: "Новое")], actor: "claude")
        #expect(again.items.count == 3)
        #expect(again.items.last?.index == 3)
        #expect(again.title == "Релиз: созвон")
    }

    @Test func undoFreesItems() throws {
        let s = try makeStore()
        let m = try s.createMaterial(body: "x")
        let done = try s.saveMinutes(id: m.id, minutes: "m", title: nil, items: [ProposedItem(text: "a")], actor: "claude")
        _ = try s.createTasks(fromItems: done.items.map(\.id))
        #expect(try s.tasks().count == 1)
        try s.undoLast()
        #expect(try s.tasks().isEmpty)
        #expect(try s.createTasks(fromItems: done.items.map(\.id)).count == 1)
    }

    @Test func validationAndDelete() throws {
        let s = try makeStore()
        #expect(throws: StoreError.self) { try s.createMaterial(body: "  \n ") }
        let m = try s.createMaterial(title: "T", body: "b", hint: "встреча")
        #expect(m.hint == "встреча")
        #expect(throws: StoreError.self) { try s.saveMinutes(id: m.id, minutes: " ", title: nil, items: [], actor: "a") }
        try s.deleteMaterial(id: m.id)
        #expect(try s.materials().isEmpty)
    }

    @Test func migratesExistingV1Database() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("tt-\(UUID().uuidString).sqlite").path
        defer { for x in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + x) } }
        do {
            let db = try Database(path: path)
            try db.exec(TaskStore.schemaV1)
            try db.setUserVersion(1)
        }
        let s = try TaskStore(path: path)
        _ = try s.createMaterial(body: "after migration")
        #expect(try s.materials().count == 1)
    }
}
