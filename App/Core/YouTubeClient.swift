import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// YouTube 官方 API。search 每天只能用 100 次，所以改讀每個頻道的「直播」清單，每次只花 1 單位。
struct YouTubeClient {
    let accessToken: String

    struct NotFound: Error {}

    private func get(_ path: String, _ query: [String: String]) async throws -> Data {
        guard var parts = URLComponents(string: "https://www.googleapis.com/youtube/v3/" + path) else {
            throw ServiceError(message: "YouTube 網址格式錯誤")
        }
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts.url else { throw ServiceError(message: "YouTube 網址格式錯誤") }
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: r)
        try Self.check(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
        return data
    }

    static func check(_ data: Data, status: Int) throws {
        if (200..<300).contains(status) { return }
        if status == 404 { throw NotFound() }
        let error = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? [String: Any]
        let reason = (error?["errors"] as? [[String: Any]])?.first?["reason"] as? String ?? ""
        switch reason {
        case "quotaExceeded", "rateLimitExceeded", "dailyLimitExceeded":
            throw ServiceError(message: "今天的 YouTube 查詢額度已用完，台灣時間下午三、四點會重置")
        case "accessNotConfigured":
            throw ServiceError(message: "Google 專案還沒有啟用 YouTube Data API v3")
        case "insufficientPermissions":
            throw ServiceError(message: "登入時沒有勾選 YouTube 權限，請登出後重新登入")
        default:
            throw ServiceError(message: status == 401 ? "Google 登入已失效，請重新登入"
                               : "YouTube 回應錯誤（\(status) \(reason)）")
        }
    }

    // MARK: 訂閱清單

    func subscriptions() async throws -> [Channel] {
        var all: [Channel] = []
        var page = ""
        // 每頁 50 個，最多讀 1000 個頻道。
        for _ in 0..<20 {
            var query = ["part": "snippet", "mine": "true", "maxResults": "50", "order": "alphabetical"]
            if !page.isEmpty { query["pageToken"] = page }
            let (channels, next) = try Self.parseSubscriptions(try await get("subscriptions", query))
            all += channels
            guard let next else { break }
            page = next
        }
        return all
    }

    static func parseSubscriptions(_ data: Data) throws -> ([Channel], String?) {
        struct Page: Decodable {
            struct Item: Decodable { let snippet: Snippet }
            struct Snippet: Decodable {
                struct Resource: Decodable { let channelId: String }
                struct Image: Decodable { let url: String }
                let title: String
                let resourceId: Resource
                let thumbnails: [String: Image]?
            }
            let items: [Item]?
            let nextPageToken: String?
        }
        let page = try JSONDecoder().decode(Page.self, from: data)
        return ((page.items ?? []).map {
            Channel(id: $0.snippet.resourceId.channelId, name: $0.snippet.title,
                    photo: $0.snippet.thumbnails?["default"]?.url)
        }, page.nextPageToken)
    }

    // MARK: 直播

    /// 頻道「直播」分頁最近的影片 ID。沒有直播分頁的頻道回傳 nil。
    func streamIDs(channelID: String) async throws -> [String]? {
        struct Page: Decodable {
            struct Item: Decodable { let contentDetails: Details }
            struct Details: Decodable { let videoId: String }
            let items: [Item]?
        }
        let data: Data
        do {
            data = try await get("playlistItems", [
                "part": "contentDetails", "playlistId": Self.streamPlaylist(channelID: channelID), "maxResults": "8",
            ])
        } catch is NotFound { return nil }
        return (try JSONDecoder().decode(Page.self, from: data).items ?? []).map(\.contentDetails.videoId)
    }

    static func streamPlaylist(channelID: String) -> String { "UULV" + channelID.dropFirst(2) }

    /// 從影片中留下正在直播與即將開始的。每 50 支花 1 單位。
    func liveAndUpcoming(ids: [String]) async throws -> [Video] {
        var all: [Video] = []
        for start in stride(from: 0, to: ids.count, by: 50) {
            let part = ids[start..<min(start + 50, ids.count)]
            all += try Self.parseVideos(try await get("videos", [
                "part": "snippet,liveStreamingDetails", "id": part.joined(separator: ","), "maxResults": "50",
            ]))
        }
        return all
    }

    static func parseVideos(_ data: Data) throws -> [Video] {
        struct Page: Decodable {
            struct Item: Decodable {
                let id: String
                let snippet: Snippet
                let liveStreamingDetails: Live?
            }
            struct Snippet: Decodable {
                let title, channelId, channelTitle: String
                let liveBroadcastContent: String?
            }
            struct Live: Decodable {
                let scheduledStartTime, actualStartTime, concurrentViewers: String?
            }
            let items: [Item]?
        }
        return (try JSONDecoder().decode(Page.self, from: data).items ?? []).compactMap { item in
            guard let status = item.snippet.liveBroadcastContent, status == "live" || status == "upcoming" else { return nil }
            return Video(id: item.id, title: item.snippet.title, status: status,
                         startScheduled: item.liveStreamingDetails?.scheduledStartTime,
                         startActual: item.liveStreamingDetails?.actualStartTime,
                         liveViewers: item.liveStreamingDetails?.concurrentViewers.flatMap { Int($0) },
                         channel: Channel(id: item.snippet.channelId, name: item.snippet.channelTitle))
        }
    }
}

enum VideoList {
    /// 合併釘選與訂閱的結果，同一支影片只留一筆。直播排序：釘選在前，再依觀看人數。
    static func live(_ first: [Video], _ second: [Video], pinned: Set<String>) -> [Video] {
        merge(first, second).filter(\.isLive).sorted {
            let a = pinned.contains($0.ownerID ?? ""), b = pinned.contains($1.ownerID ?? "")
            return a != b ? a : ($0.liveViewers ?? 0) > ($1.liveViewers ?? 0)
        }
    }

    /// 只留前 6 小時到未來 7 天，排除長期掛著的待機室。
    static func upcoming(_ first: [Video], _ second: [Video], now: Date) -> [Video] {
        merge(first, second).filter { video in
            guard video.isUpcoming, let date = video.date else { return false }
            return date > now.addingTimeInterval(-6 * 3600) && date < now.addingTimeInterval(7 * 86400)
        }.sorted { ($0.date ?? now) < ($1.date ?? now) }
    }

    private static func merge(_ first: [Video], _ second: [Video]) -> [Video] {
        var seen = Set<String>()
        return (first + second).filter { seen.insert($0.id).inserted }
    }
}
