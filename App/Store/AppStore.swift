import Foundation
import Observation

enum TranslationEngine: String, CaseIterable, Identifiable {
    case voice, gemini, onDevice
    var id: String { rawValue }
    var label: String {
        switch self {
        case .voice: "Gemini 語音（最準）"
        case .gemini: "手機辨識加 Gemini 修正"
        case .onDevice: "只用手機內建"
        }
    }
}

enum CaptureScope: String, CaseIterable, Identifiable {
    case display, app
    var id: String { rawValue }
    var label: String { self == .display ? "整個螢幕" : "只有這個 App" }
}

enum CaptionPlacement: String, CaseIterable, Identifiable {
    case overlay, below
    var id: String { rawValue }
    var label: String { self == .overlay ? "浮在影片上" : "影片下方" }
}

@MainActor @Observable
final class AppStore {
    var pinned: [Channel] { didSet { save(pinned, "pinned") } }
    var glossary: [GlossaryEntry] { didSet { save(glossary, "glossary") } }
    var engine: TranslationEngine { didSet { defaults.set(engine.rawValue, forKey: "engine") } }
    var scope: CaptureScope { didSet { defaults.set(scope.rawValue, forKey: "scope") } }
    var placement: CaptionPlacement { didSet { defaults.set(placement.rawValue, forKey: "placement") } }
    var showSource: Bool { didSet { defaults.set(showSource, forKey: "showSource") } }
    var fontSize: Double { didSet { defaults.set(fontSize, forKey: "fontSize") } }
    var geminiModel: String { didSet { defaults.set(geminiModel, forKey: "geminiModel") } }
    var holodexKey: String { didSet { Keychain.write(holodexKey, for: "holodex") } }
    var geminiKey: String { didSet { Keychain.write(geminiKey, for: "gemini") } }

    private(set) var videos: [Video] = []
    private(set) var recent: [Video] = []
    private(set) var isLoading = false
    var errorText: String?

    @ObservationIgnored private let defaults = UserDefaults.standard

    init() {
        let d = UserDefaults.standard
        func load<T: Decodable>(_ key: String) -> T? {
            d.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
        pinned = load("pinned") ?? []
        glossary = load("glossary") ?? Glossary.starter
        engine = TranslationEngine(rawValue: d.string(forKey: "engine") ?? "") ?? .onDevice
        scope = CaptureScope(rawValue: d.string(forKey: "scope") ?? "") ?? .display
        placement = CaptionPlacement(rawValue: d.string(forKey: "placement") ?? "") ?? .overlay
        showSource = d.object(forKey: "showSource") as? Bool ?? true
        fontSize = d.object(forKey: "fontSize") as? Double ?? 24
        geminiModel = d.string(forKey: "geminiModel") ?? GeminiClient.defaultModel
        holodexKey = Keychain.read("holodex")
        geminiKey = Keychain.read("gemini")
    }

    var holodex: HolodexClient { HolodexClient(apiKey: holodexKey.trimmingCharacters(in: .whitespacesAndNewlines)) }
    var gemini: GeminiClient {
        GeminiClient(apiKey: geminiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                     model: geminiModel.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var live: [Video] { videos.filter(\.isLive) }
    var upcoming: [Video] {
        videos.filter(\.isUpcoming).sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
    }

    func isPinned(_ channel: Channel) -> Bool { pinned.contains { $0.id == channel.id } }
    func togglePin(_ channel: Channel) {
        if isPinned(channel) { pinned.removeAll { $0.id == channel.id } } else { pinned.append(channel) }
    }
    func channelName(for video: Video) -> String {
        video.channel?.name ?? pinned.first { $0.id == video.ownerID }?.name ?? ""
    }

    func refresh() async {
        guard !holodexKey.isEmpty, !pinned.isEmpty, !isLoading else {
            if pinned.isEmpty { videos = []; recent = [] }
            return
        }
        isLoading = true
        defer { isLoading = false }
        let client = holodex
        let ids = pinned.map(\.id)
        do {
            videos = try await client.live(channelIDs: ids)
            // 依序讀取，避免一次送出太多請求；最多讀前 10 個頻道。
            var found: [Video] = []
            for id in ids.prefix(10) { found += try await client.recent(channelID: id) }
            recent = found.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            errorText = nil
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch { errorText = error.localizedDescription }
    }

    // MARK: 影片字幕暫存，同一支影片不重複花用量

    private func cacheURL(_ id: String) -> URL {
        URL.cachesDirectory.appending(path: "subtitles-\(id).json")
    }
    func cachedSubtitles(_ id: String) -> [SubtitleLine]? {
        (try? Data(contentsOf: cacheURL(id))).flatMap { try? JSONDecoder().decode([SubtitleLine].self, from: $0) }
    }
    func cache(_ lines: [SubtitleLine], for id: String) {
        try? JSONEncoder().encode(lines).write(to: cacheURL(id), options: .atomic)
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
