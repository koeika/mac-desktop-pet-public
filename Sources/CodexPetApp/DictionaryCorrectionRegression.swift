import Foundation
import CodexPetCore

enum DictionaryCorrectionRegression {
    @MainActor static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try AppDataStore(root: root)
        let original = DictionaryEntry(term: "何分", reading: "なんぷん", meaning: "旧释义")
        let pack = DictionaryPack(id: "correction-fixture", name: "日语", entries: [original])
        let file = store.dictionariesURL.appendingPathComponent("\(pack.id).json")
        try JSONFileStore.save(pack, to: file)
        store.dictionaries.append(pack)
        let scoped = ScopedDictionaryEntry(dictionaryID: pack.id, dictionaryName: pack.name, entry: original)
        try store.reviewWord(scoped, action: .known)
        let progress = try Data(contentsOf: store.progressURL)
        let before = try Data(contentsOf: file)
        let corrected = DictionaryEntry(term: original.term, reading: "なんぷん／なにぶん", meaning: "依读音及语境区分义项")
        let proposed = DictionaryCorrection(entry: corrected, reason: "测试说明，不作为词典事实")
        let responseBody: [String: Any] = ["choices": [["message": ["content": String(decoding: try JSONFileStore.encoder.encode(proposed), as: UTF8.self)]]]]
        let proposal = try await store.suggestCorrection(for: scoped, transport: { request in
            precondition(request.url?.scheme == "https")
            precondition(request.httpMethod == "POST")
            return (try JSONSerialization.data(withJSONObject: responseBody), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, apiKey: "synthetic-test-key")
        let previewBytes = try Data(contentsOf: file)
        precondition(previewBytes == before, "Preview must not save")
        try store.acceptCorrection(proposal, for: scoped)
        let restarted = try AppDataStore(root: root)
        precondition(restarted.dictionaries.first { $0.id == pack.id }?.entries == [corrected])
        let progressAfter = try Data(contentsOf: store.progressURL)
        precondition(progressAfter == progress)
        // Imported filenames need not equal pack IDs. Replace the actual source.
        let alternate = store.dictionariesURL.appendingPathComponent("z-imported.json")
        try FileManager.default.moveItem(at: file, to: alternate)
        var currentForRename = scoped
        currentForRename.entry = corrected
        var renamedProposal = proposed
        renamedProposal.entry.hint = "filename regression"
        try store.acceptCorrection(renamedProposal, for: currentForRename)
        let afterRename = try AppDataStore(root: root)
        precondition(afterRename.dictionaries.first { $0.id == pack.id }?.entries == [renamedProposal.entry])
        precondition(!FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.moveItem(at: alternate, to: file)
        // Restore this fixture through the same checked save path.
        var renamedScoped = scoped
        renamedScoped.entry = renamedProposal.entry
        try store.acceptCorrection(proposed, for: renamedScoped)
        let unsafe = DictionaryPack(id: "../settings", name: "unsafe", entries: [original])
        let unsafeFile = store.dictionariesURL.appendingPathComponent("unsafe.json")
        try JSONFileStore.save(unsafe, to: unsafeFile)
        store.dictionaries.append(unsafe)
        let settingsBefore = try Data(contentsOf: store.settingsURL)
        do {
            try store.acceptCorrection(proposed, for: ScopedDictionaryEntry(dictionaryID: unsafe.id, dictionaryName: unsafe.name, entry: original))
            preconditionFailure("Unsafe ID accepted")
        } catch { precondition(error is CaptureError) }
        let settingsAfter = try Data(contentsOf: store.settingsURL)
        precondition(settingsBefore == settingsAfter)
        let backups = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("CorrectionBackups"), includingPropertiesForKeys: nil)
        precondition(backups.count == 3)
        let backupsDecoded = try backups.map { try JSONFileStore.decoder.decode(DictionaryPack.self, from: Data(contentsOf: $0)) }
        precondition(backupsDecoded.contains(pack))
        do { try store.acceptCorrection(proposal, for: scoped); preconditionFailure("Stale edit accepted") }
        catch { precondition(error is CaptureError) }
        var invalid = proposed
        invalid.entry.term = "other"
        do { _ = try invalid.validated(for: original); preconditionFailure("Identity changed") }
        catch { precondition(error is CaptureError) }
        do {
            _ = try await store.suggestCorrection(for: scoped, transport: { request in
                (Data(), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
            }, apiKey: "synthetic-test-key")
            preconditionFailure("HTTP failure ignored")
        } catch { precondition(error is DeepSeekServiceError) }
        do {
            _ = try await store.suggestCorrection(for: scoped, transport: { request in
                (Data("{\"choices\":[]}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }, apiKey: "synthetic-test-key")
            preconditionFailure("Empty response accepted")
        } catch { precondition(error is DeepSeekServiceError) }
        var current = scoped
        current.entry = corrected
        var next = proposed
        next.entry.meaning = "另一建议"
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        do { try store.acceptCorrection(next, for: current); preconditionFailure("Failed write accepted") }
        catch { precondition(store.dictionaries.first { $0.id == pack.id }?.entries == [corrected]) }
        print("correction-regression: preview-only, explicit acceptance, restart, backup, unchanged progress, stale/identity rejection and HTTP error passed (fixture transport)")
    }
}
