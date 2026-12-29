import AuthenticationServices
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

    let google = GoogleAuth()
    /// 用戶端 ID 不是密碼，但每個人要用自己的 Google 專案。
    var googleClientID: String { didSet { defaults.set(googleClientID, forKey: "googleClientID") } }
    private(set) var subscriptions: [Channel] { didSet { save(subscriptions, "subscriptions") } }
    private(set) var subscribedVideos: [Video] = []
    @ObservationIgnored private var noStreamsUntil: [String: Date] { didSet { save(noStreamsUntil, "noStreamsUntil") } }
    @ObservationIgnored private var lastSubscriptionRefresh = Date.distantPast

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
        googleClientID = d.string(forKey: "googleClientID") ?? ""
        subscriptions = load("subscriptions") ?? []
        noStreamsUntil = load("noStreamsUntil") ?? [:]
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

    var live: [Video] { VideoList.live(videos, subscribedVideos, pinned: Set(pinned.map(\.id))) }
    var upcoming: [Video] { VideoList.upcoming(videos, subscribedVideos, now: Date()) }

    func isPinned(_ channel: Channel) -> Bool { pinned.contains { $0.id == channel.id } }
    func togglePin(_ channel: Channel) {
        if isPinned(channel) { pinned.removeAll { $0.id == channel.id } } else { pinned.append(channel) }
    }
    func channelName(for video: Video) -> String {
        video.channel?.name ?? pinned.first { $0.id == video.ownerID }?.name ?? ""
    }

    func refresh(force: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        errorText = nil
        async let pinnedDone: Void = refreshPinned()
        async let subscribedDone: Void = refreshSubscriptions(force: force)
        _ = await (pinnedDone, subscribedDone)
    }

    private func refreshPinned() async {
        guard !holodexKey.isEmpty, !pinned.isEmpty else {
            videos = []
            recent = []
            return
        }
        let client = holodex
        let ids = pinned.map(\.id)
        do {
            videos = try await client.live(channelIDs: ids)
            // 依序讀取，避免一次送出太多請求；最多讀前 10 個頻道。
            var found: [Video] = []
            for id in ids.prefix(10) { found += try await client.recent(channelID: id) }
            recent = found.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        } catch { report(error) }
    }

    // MARK: YouTube 訂閱

    /// 每個有直播分頁的頻道花 1 單位，每天共 10,000 單位。自動更新間隔 10 分鐘，手動下拉間隔 1 分鐘。
    private func refreshSubscriptions(force: Bool) async {
        guard google.isSignedIn else { return }
        guard Date().timeIntervalSince(lastSubscriptionRefresh) > (force ? 60 : 600) else { return }
        do {
            let client = YouTubeClient(accessToken: try await google.accessToken(clientID: googleClientID))
            subscriptions = try await client.subscriptions()
            let now = Date()
            let targets = subscriptions.map(\.id).filter { (noStreamsUntil[$0] ?? .distantPast) < now }
            let (ids, missing) = try await Self.streamIDs(of: targets, client: client)
            // 從不直播的頻道 3 天後才再檢查，節省額度。
            for id in missing { noStreamsUntil[id] = now.addingTimeInterval(3 * 86400) }
            subscribedVideos = try await client.liveAndUpcoming(ids: ids)
            lastSubscriptionRefresh = Date()
        } catch { report(error) }
    }

    /// 同時最多 8 個請求。
    private nonisolated static func streamIDs(
        of channels: [String], client: YouTubeClient) async throws -> (ids: [String], missing: [String]) {
        try await withThrowingTaskGroup(of: (String, [String]?).self) { group in
            var waiting = channels.makeIterator()
            func addNext() {
                guard let id = waiting.next() else { return }
                group.addTask {
                    do { return (id, try await client.streamIDs(channelID: id)) } catch is YouTubeClient.NotFound {
                        return (id, nil)
                    }
                }
            }
            for _ in 0..<8 { addNext() }
            var ids: [String] = [], missing: [String] = []
            while let (channel, found) = try await group.next() {
                if let found { ids += found } else { missing.append(channel) }
                addNext()
            }
            return (ids, missing)
        }
    }

    func signIn() async {
        errorText = nil
        do {
            try await google.signIn(clientID: googleClientID)
            lastSubscriptionRefresh = .distantPast
            await refresh(force: true)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
        } catch { report(error) }
    }

    /// 登出時一併刪除訂閱資料。
    func signOut() async {
        subscriptions = []
        subscribedVideos = []
        noStreamsUntil = [:]
        lastSubscriptionRefresh = .distantPast
        await google.signOut()
    }

    private func report(_ error: Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        errorText = error.localizedDescription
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
