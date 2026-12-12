import Foundation
import OmegaJournalCore

// Facade: templates live in `TemplateRepository`, settings in `SettingsStore`;
// these keep every existing call site compiling unchanged.
extension DatabaseManager {
    var templateRepository: TemplateRepository { TemplateRepository(connection: connection) }

    // MARK: - Templates

    func seedDefaultTemplates() { templateRepository.seedDefaultTemplates() }

    func templates() -> [EntryTemplate] { templateRepository.templates() }

    @discardableResult
    func saveTemplate(_ template: EntryTemplate) -> Bool { templateRepository.saveTemplate(template) }

    @discardableResult
    func deleteTemplate(id: String) -> Bool { templateRepository.deleteTemplate(id: id) }

    /// Rewrites `sort_order` to match the given id order (one transaction).
    @discardableResult
    func reorderTemplates(ids: [String]) -> Bool { templateRepository.reorderTemplates(ids: ids) }

    // MARK: - Settings

    // Stored in `SettingsStore`.
    func getSetting(_ key: String, defaultValue: String = "") -> String {
        settingsStore.getSetting(key, defaultValue: defaultValue)
    }

    /// Stores a setting. Returns whether the write landed (callers may ignore).
    @discardableResult
    func setSetting(_ key: String, value: String) -> Bool { settingsStore.setSetting(key, value: value) }
}
