import Foundation

/// Files that save themselves: a moment after the typing stops, and at once
/// when the file or its window is left.
enum Autosave {
    static let key = "editorAutosave"
    /// How long after the last key.
    static let delay: Duration = .seconds(1)

    /// On until turned off in Settings; in tests, only when one asks.
    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? !AgentmanApp.underTests }
}

extension EditorStore {
    /// A file's text changed, however it did.
    func edited(_ document: EditorDocument) {
        document.autosave?.cancel()
        document.autosave = nil
        guard Autosave.isOn, !document.readOnly else { return }
        document.autosave = Task { [weak self, weak document] in
            try? await Task.sleep(for: Autosave.delay)
            guard !Task.isCancelled, let self, let document else { return }
            self.saveByItself(document)
        }
    }

    /// Saves a file nobody asked to save. Not over what something else wrote
    /// to it, or deleted: that is asked about. True once there is nothing of
    /// it left to save.
    @discardableResult
    func saveByItself(_ document: EditorDocument) -> Bool {
        guard document.isDirty else { return true }
        // One that couldn't be saved said so once: the next try is the user's.
        guard Autosave.isOn, !document.readOnly, !document.couldNotSave else { return false }
        document.checkDisk()
        guard document.isDirty else { return true }
        guard !document.changedOnDisk, !document.deletedOnDisk else { return false }
        return document.save()
    }

    func saveThemselves() {
        for document in documents { saveByItself(document) }
    }

    /// A file no split shows any more, still open in its tab.
    func left(_ document: EditorDocument) {
        guard Autosave.isOn, saveByItself(document), document.touched else { return }
        putInOrder(document)
    }
}
