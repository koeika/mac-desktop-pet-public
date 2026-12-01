import AppKit
import AVFoundation
import CodexPetCore

enum VocabularySpeechRegression {
    @MainActor static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try AppDataStore(root: root)
        precondition(store.settings.speechProvider == "system")
        store.settings.speechProvider = "deepseek"
        store.settings.speechEnglishLanguage = "en-GB"
        store.settings.deepSeekSpeechVoice = "tide"
        store.saveSettings()
        let reloaded = try AppDataStore(root: root)
        precondition(reloaded.settings.speechProvider == "deepseek" && reloaded.settings.speechEnglishLanguage == "en-GB" && reloaded.settings.deepSeekSpeechVoice == "tide")
        let ja = DictionaryEntry(term: "学校", reading: "がっこう", meaning: "学校", example: "学校に行きます。")
        precondition(VocabularySpeech.text(for: ja, kind: .word, english: "en-US") == ("がっこう", "ja-JP"))
        precondition(VocabularySpeech.text(for: ja, kind: .example, english: "en-US") == ("学校に行きます。", "ja-JP"))
        let en = DictionaryEntry(term: "hello", meaning: "你好", example: "Hello there.")
        precondition(VocabularySpeech.text(for: en, kind: .word, english: "en-GB") == ("hello", "en-GB"))
        var wav = Data()
        func ascii(_ value: String) { wav.append(contentsOf: value.utf8) }
        func number(_ value: UInt32, count: Int = 4) { for i in 0..<count { wav.append(UInt8((value >> (i * 8)) & 255)) } }
        ascii("RIFF"); number(36 + 4800); ascii("WAVEfmt "); number(16)
        number(1, count: 2); number(1, count: 2); number(24000); number(48000)
        number(2, count: 2); number(16, count: 2); ascii("data"); number(4800)
        wav.append(Data(repeating: 0, count: 4800))
        precondition(VocabularySpeech.validAudio(wav))
        precondition(!VocabularySpeech.validAudio(Data(wav.dropLast(10))))
        precondition(!VocabularySpeech.validAudio(Data("{\"error\":\"bad\"}".utf8)))
        var calls = 0
        let transport: (URLRequest) async throws -> (Data, URLResponse) = { request in
            calls += 1
            precondition(request.url?.path == "/v1/tools/tts")
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: String]
            precondition(body["format"] == "wav" && body["voice_id"] == "tide" && body["text"] == "hello")
            return (wav, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let first = try await VocabularySpeech.audio(text: "hello", language: "en", settings: store.settings, root: root, key: "fixture", transport: transport)
        let cached = try await VocabularySpeech.audio(text: "hello", language: "en", settings: store.settings, root: root, key: "", transport: transport)
        precondition(first == wav && cached == wav && calls == 1)
        var settings = store.settings
        settings.deepSeekBaseURL = "https://api.deepseek.com/v1/"
        _ = try await VocabularySpeech.audio(text: "hello", language: "en", settings: settings, root: root, key: "fixture", transport: transport)
        precondition(calls == 1)
        let cacheDirectory = root.appendingPathComponent("SpeechCache", isDirectory: true)
        _ = try await VocabularySpeech.audio(text: "in-flight", language: "en", settings: settings, root: root, key: "fixture", transport: { request in
            try await SpeechAudioCache.shared.clear(cacheDirectory)
            return (wav, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        precondition(!FileManager.default.fileExists(atPath: cacheDirectory.path), "Stale request repopulated cleared cache")
        let speech = VocabularySpeech()
        var played = false
        var state: VocabularySpeechState = .idle
        speech.onState = { _, next in state = next; if next == .playing { played = true } }
        speech.toggle(entry: en, kind: .word, store: store, apiKey: "fixture", transport: transport)
        for _ in 0..<100 where !played { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(played, "Silent WAV did not enter AVAudioPlayer playback")
        speech.stop()
        precondition(state == .idle)
        played = false
        speech.toggle(entry: en, kind: .example, store: store, apiKey: "fixture", transport: { request in
            try await Task.sleep(nanoseconds: 100_000_000)
            return (wav, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        speech.stop()
        try await Task.sleep(nanoseconds: 150_000_000)
        precondition(!played && state == .idle, "Cancelled playback started later")
        do {
            _ = try await VocabularySpeech.audio(text: "failure", language: "en", settings: settings, root: root, key: "fixture", transport: { request in
                (Data(), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
            })
            preconditionFailure("HTTP error accepted")
        } catch { precondition(error is DeepSeekServiceError) }
        for theme in AppVisualTheme.allCases {
            let view = PetContentView(frame: NSRect(x: 0, y: 0, width: 420, height: 620))
            var clicked: [VocabularySpeechKind] = []
            view.onSpeak = { clicked.append($0) }
            view.applyTheme(theme)
            view.showVocabularyCard(kicker: "Fixture", entry: en, revealed: true, footer: "", known: "", unknown: "", hard: "")
            view.layoutSubtreeIfNeeded()
            func buttons(_ parent: NSView) -> [NSButton] {
                parent.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? buttons($0) }
            }
            let speakers = buttons(view).filter { $0.toolTip == "朗读单词" || $0.toolTip == "朗读例句" }
            precondition(speakers.count == 2 && speakers.allSatisfy { !$0.isHidden && $0.frame.width == 26 })
            for button in speakers { button.performClick(nil) }
            precondition(clicked.count == 2 && Set(clicked.map(\.rawValue)) == ["word", "example"])
            if theme == .comic, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                if let png = bitmap.representation(using: .png, properties: [:]) {
                    try png.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("petpetknows-speech-preview.png"))
                }
            }
            view.setSpeechState(.word, state: .loading)
            precondition(speakers.contains { $0.toolTip == "停止朗读" })
            view.setSpeechState(nil, state: .idle)
            view.showVocabularyCard(kicker: "Fixture", entry: en, revealed: false, footer: "", known: "", unknown: "", hard: "")
            view.layoutSubtreeIfNeeded()
            precondition(speakers.filter { !$0.isHidden }.count == 1)
        }
        print("speech-regression: settings migration/restart, Japanese reading, WAV rejection, fixture TTS/cache/HTTP, three-theme native speaker clicks and hidden-example controls passed; no live API or audible playback")
    }
}
