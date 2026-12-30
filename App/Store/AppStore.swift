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
    /// 自訂譯名，包含對內建詞的修改。
    var glossary: [GlossaryEntry] { didSet { save(glossary, "glossary") } }
    var usesBuiltinGlossary: Bool { didSet { defaults.set(usesBuiltinGlossary, forKey: "usesBuiltinGlossary") } }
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
    @ObservationIgnored private var stoppedDuringScan = UserDefaults.standard.bool(forKey: "isScanning")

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
        var own: [GlossaryEntry] = load("glossary") ?? []
        // 0.3 以前預設放入的 6 個詞已改由內建詞庫提供，沒改過的就移除，使用者自己加的保留。
        if !d.bool(forKey: "glossaryMigrated") {
            let old = ["てぇてぇ": "好尊", "スパチャ": "SC", "メンバーシップ": "會員",
                       "凸待ち": "等人連線", "歌枠": "歌回", "切り抜き": "精華剪輯"]
            own.removeAll { old[$0.source] == $0.target }
            d.set(try? JSONEncoder().encode(own), forKey: "glossary")
            d.set(true, forKey: "glossaryMigrated")
        }
        glossary = own
        usesBuiltinGlossary = d.object(forKey: "usesBuiltinGlossary") as? Bool ?? true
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

    func activeGlossary(for video: Video) -> Glossary {
        guard usesBuiltinGlossary else { return Glossary(custom: glossary) }
        let org = video.channel?.org ?? pinned.first { $0.id == video.ownerID }?.org ?? ""
        return Glossary(custom: glossary, channel: channelName(for: video), org: org, title: video.title)
    }

    /// 內建詞目前使用的譯名。改回原本的譯名時，就不再保留自訂紀錄。
    func target(of term: BuiltinTerm) -> String {
        glossary.first { $0.source == term.source }?.target ?? term.target
    }
    func setTarget(_ target: String, of term: BuiltinTerm) {
        if target == term.target {
            glossary.removeAll { $0.source == term.source }
        } else if let index = glossary.firstIndex(where: { $0.source == term.source }) {
            glossary[index].target = target
        } else {
            glossary.append(GlossaryEntry(source: term.source, target: target))
        }
    }

    func refresh(force: Bool = false) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        errorText = nil
        await refreshPinned()
        await refreshSubscriptions(force: force)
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
        // 上次更新到一半就關閉，可能是閃退。不自動重試，避免每次開啟都卡在同一個地方。
        if stoppedDuringScan, !force {
            errorText = "上次更新訂閱時 App 意外關閉，已暫停自動更新。下拉畫面可以重試。"
            return
        }
        stoppedDuringScan = false
        defaults.set(true, forKey: "isScanning")
        defer { defaults.set(false, forKey: "isScanning") }
        do {
            let client = YouTubeClient(accessToken: try await google.accessToken(clientID: googleClientID))
            subscriptions = try await client.subscriptions()
            let now = Date()
            let targets = subscriptions.map(\.id).filter { (noStreamsUntil[$0] ?? .distantPast) < now }
            let found = try await ChannelScanner.scan(targets) { try await client.streamIDs(channelID: $0) }
            // 從不直播的頻道 3 天後才再檢查，節省額度。
            var skipped = noStreamsUntil
            for id in found.missing { skipped[id] = now.addingTimeInterval(3 * 86400) }
            noStreamsUntil = skipped
            subscribedVideos = try await client.liveAndUpcoming(ids: found.ids)
            lastSubscriptionRefresh = Date()
        } catch { report(error) }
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
