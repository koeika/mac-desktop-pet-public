import AppKit
import AVFoundation
import CryptoKit
import CodexPetCore

enum VocabularySpeechKind: String { case word, example }
enum VocabularySpeechState { case idle, loading, playing }

actor SpeechAudioCache {
    static let shared = SpeechAudioCache()
    private var generations: [String: Int] = [:]
    func generation(_ directory: URL) -> Int { generations[directory.standardizedFileURL.path, default: 0] }
    func read(_ file: URL) -> Data? { VocabularySpeech.cachedAudio(file) }
    func save(_ data: Data, file: URL, directory: URL, generation: Int) throws {
        try Task.checkCancellation()
        guard generation == self.generation(directory) else { return }
        try VocabularySpeech.saveCache(data, file: file, directory: directory)
    }
    func clear(_ directory: URL) throws {
        generations[directory.standardizedFileURL.path, default: 0] &+= 1
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }
}

@MainActor final class VocabularySpeech: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    var onState: ((VocabularySpeechKind?, VocabularySpeechState) -> Void)?
    var onError: ((String) -> Void)?
    private let synthesizer = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var task: Task<Void, Never>?
    private var current: VocabularySpeechKind?
    private var activeUtterance: AVSpeechUtterance?
    private var revision = 0

    override init() { super.init(); synthesizer.delegate = self }

    static func text(for entry: DictionaryEntry, kind: VocabularySpeechKind, english: String) -> (String, String) {
        let japanese = entry.term.range(of: "[ぁ-んァ-ン一-龯]", options: .regularExpression) != nil
        let reading = entry.reading?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let kana = !reading.isEmpty && reading.range(of: "^[ぁ-んァ-ンー・\\s]+$", options: .regularExpression) != nil
        let text = kind == .example ? (entry.example ?? "") : (japanese && kana ? reading : entry.term)
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), japanese ? "ja-JP" : english)
    }

    func stop() {
        revision += 1
        task?.cancel(); task = nil
        activeUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        player?.stop(); player = nil
        current = nil
        onState?(nil, .idle)
    }

    func toggle(entry: DictionaryEntry, kind: VocabularySpeechKind, store: AppDataStore, forceSystem: Bool = false,
                apiKey: String? = nil, transport: ((URLRequest) async throws -> (Data, URLResponse))? = nil) {
        let same = current == kind
        stop()
        guard !same else { return }
        let (text, language) = Self.text(for: entry, kind: kind, english: store.settings.speechEnglishLanguage)
        guard !text.isEmpty else { return }
        current = kind
        if forceSystem || store.settings.speechProvider != "deepseek" {
            speakSystem(text, language: language)
            return
        }
        let version = revision
        onState?(kind, .loading)
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let data = try await Self.audio(text: text, language: language, settings: store.settings, root: store.rootURL,
                                                key: apiKey, transport: transport)
                try Task.checkCancellation()
                guard revision == version else { return }
                let audio = try AVAudioPlayer(data: data)
                audio.delegate = self
                player = audio
                guard audio.play() else { throw CaptureError.invalid("无法播放音频。") }
                onState?(kind, .playing)
            } catch {
                guard revision == version, !Task.isCancelled else { return }
                stop()
                onError?("DeepSeek 语音暂不可用：\(error.localizedDescription)")
            }
        }
    }

    func speakSystem(_ text: String, language: String) {
        guard let voice = AVSpeechSynthesisVoice(language: language) else {
            stop(); onError?("未找到对应系统语音，请在 macOS 设置中下载该语言的语音。"); return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.85
        activeUtterance = utterance
        synthesizer.speak(utterance)
        onState?(current, .playing)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, activeUtterance === utterance else { return }
            activeUtterance = nil; current = nil; onState?(nil, .idle)
        }
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.player === player else { return }
            stop()
            if !flag { onError?("音频播放未完成，请重试。") }
        }
    }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.player === player else { return }
            stop(); onError?("音频解码失败，请重试。")
        }
    }

    static func audio(text: String, language: String, settings: AppSettings, root: URL,
                      key: String? = nil,
                      transport: ((URLRequest) async throws -> (Data, URLResponse))? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard text.count <= 2000, let base = URL(string: settings.deepSeekBaseURL), base.scheme == "https",
              base.host != nil, base.user == nil, base.password == nil, base.query == nil, base.fragment == nil else {
            throw CaptureError.invalid("语音文本过长或 DeepSeek 地址无效（须 HTTPS）。")
        }
        let endpoint = base.appendingPathComponent(base.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).hasSuffix("v1") ? "tools/tts" : "v1/tools/tts")
        let cache = root.appendingPathComponent("SpeechCache", isDirectory: true)
        let generation = await SpeechAudioCache.shared.generation(cache)
        let identity = endpoint.absoluteString + "|" + settings.deepSeekSpeechVoice + "|" + language + "|" + text
        let hash = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = cache.appendingPathComponent(hash + ".wav")
        if let data = await SpeechAudioCache.shared.read(file) { return data }
        try Task.checkCancellation()
        let token = (key ?? KeychainStore.readExampleAPIKey(provider: .deepSeek) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw CaptureError.invalid("请在连接与 AI 中保存 DeepSeek Key。") }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"; request.timeoutInterval = 45
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["text": text, "voice_id": settings.deepSeekSpeechVoice, "format": "wav"])
        let result: (Data, URLResponse)
        if let transport { result = try await transport(request) }
        else { result = try await Self.download(request) }
        try Task.checkCancellation()
        guard let response = result.1 as? HTTPURLResponse else { throw DeepSeekServiceError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw DeepSeekServiceError.httpStatus(response.statusCode) }
        guard validAudio(result.0) else { throw CaptureError.invalid("语音服务返回了无效或不完整的 WAV 音频。") }
        let bytes = result.0
        try await SpeechAudioCache.shared.save(bytes, file: file, directory: cache, generation: generation)
        return bytes
    }

    nonisolated static func cachedAudio(_ file: URL) -> Data? {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4_000_000,
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4_000_001), validAudio(data) else { return nil }
        return data
    }

    nonisolated static func download(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard response.expectedContentLength <= 4_000_000 else {
            throw CaptureError.invalid("音频超过大小限制。")
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DeepSeekServiceError.httpStatus(http.statusCode)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 4_000_000 else { throw CaptureError.invalid("音频超过大小限制。") }
            if data.count % 65536 == 0 { try Task.checkCancellation() }
            data.append(byte)
        }
        return (data, response)
    }

    nonisolated static func saveCache(_ data: Data, file: URL, directory cache: URL) throws {
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let files = try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter { $0.pathExtension == "wav" }.sorted {
                ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                < ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }
        for old in files.prefix(max(0, files.count - 128)) { try? FileManager.default.removeItem(at: old) }
    }

    nonisolated static func validAudio(_ data: Data) -> Bool {
        guard data.count > 44, data.count <= 4_000_000,
              data.prefix(4) == Data("RIFF".utf8), data.subdata(in: 8..<12) == Data("WAVE".utf8),
              let audio = try? AVAudioPlayer(data: data), audio.duration > 0 else { return false }
        let declared = data[4..<8].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << ($1.offset * 8) }
        return Int(declared) + 8 == data.count
    }
}
