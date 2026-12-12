import Foundation
import SQLite3
import OmegaJournalCore

extension DatabaseManager {
    // MARK: - Templates

    func seedDefaultTemplates() {
        guard templates().isEmpty else { return }
        for (i, t) in EntryTemplate.builtIns.enumerated() {
            var copy = t
            copy.sortOrder = i
            saveTemplate(copy)
        }
    }

    func templates() -> [EntryTemplate] {
        let sql = "SELECT id, name, body, tags, icon, sort_order FROM templates ORDER BY sort_order, name;"
        return query(sql, context: "templates") { row in
            EntryTemplate(
                id: row.text(0),
                name: row.text(1),
                body: row.text(2),
                tags: row.text(3).split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
                icon: row.text(4),
                sortOrder: Int(row.int32(5))
            )
        } ?? []
    }

    @discardableResult
    func saveTemplate(_ template: EntryTemplate) -> Bool {
        let sql = """
            INSERT INTO templates (id, name, body, tags, icon, sort_order)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name=excluded.name, body=excluded.body, tags=excluded.tags,
                icon=excluded.icon, sort_order=excluded.sort_order;
        """
        return execChecked(sql, context: "Saving template failed") { stmt in
            bindText(stmt, index: 1, value: template.id)
            bindText(stmt, index: 2, value: template.name)
            bindText(stmt, index: 3, value: template.body)
            // Commas are the storage separator, so tags are normalised (no commas/#, no dupes) on the way in.
            bindText(stmt, index: 4, value: TemplateExpander.parseTagField(template.tags.joined(separator: ",")).joined(separator: ","))
            bindText(stmt, index: 5, value: template.icon)
            sqlite3_bind_int(stmt, 6, Int32(template.sortOrder))
        }
    }

    @discardableResult
    func deleteTemplate(id: String) -> Bool {
        execChecked("DELETE FROM templates WHERE id = ?;", context: "Deleting template failed") { stmt in
            bindText(stmt, index: 1, value: id)
        }
    }

    // MARK: - Settings

    func getSetting(_ key: String, defaultValue: String = "") -> String {
        scalarText("SELECT value FROM settings WHERE key = ?;", context: "getSetting",
                   bind: { self.bindText($0, index: 1, value: key) }) ?? defaultValue
    }

    /// Stores a setting. Returns whether the write landed (callers may ignore).
    @discardableResult
    func setSetting(_ key: String, value: String) -> Bool {
        execChecked("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value;",
                    context: "Saving setting '\(key)' failed") { stmt in
            bindText(stmt, index: 1, value: key)
            bindText(stmt, index: 2, value: value)
        }
    }
}

extension DatabaseManager {
    /// Rewrites `sort_order` to match the given id order (one transaction).
    @discardableResult
    func reorderTemplates(ids: [String]) -> Bool {
        inTransaction {
            for (i, id) in ids.enumerated() {
                execChecked("UPDATE templates SET sort_order = ? WHERE id = ?;", context: "Reordering templates failed") { stmt in
                    sqlite3_bind_int(stmt, 1, Int32(i))
                    bindText(stmt, index: 2, value: id)
                }
            }
        }
    }
}
