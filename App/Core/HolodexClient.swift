import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct ServiceError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

struct HolodexClient {
    let apiKey: String
    static let base = "https://holodex.net/api/v2"

    func request(_ path: String, _ query: [String: String] = [:]) throws -> URLRequest {
        guard !apiKey.isEmpty else { throw ServiceError(message: "還沒有設定 Holodex 金鑰") }
        guard var parts = URLComponents(string: Self.base + path) else {
            throw ServiceError(message: "Holodex 網址格式錯誤")
        }
        if !query.isEmpty {
            parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = parts.url else { throw ServiceError(message: "Holodex 網址格式錯誤") }
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.setValue(apiKey, forHTTPHeaderField: "X-APIKEY")
        return r
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        let (data, response) = try await URLSession.shared.data(for: request(path, query))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200..<300: break
        case 401, 403: throw ServiceError(message: "Holodex 金鑰無效或已停用，請到設定重新填寫")
        case 429: throw ServiceError(message: "Holodex 查詢太頻繁，請稍後再試")
        default: throw ServiceError(message: "Holodex 回應錯誤（\(code)）")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// 釘選頻道的直播與預告。
    func live(channelIDs: [String]) async throws -> [Video] {
        guard !channelIDs.isEmpty else { return [] }
        return try await get("/users/live", ["channels": channelIDs.joined(separator: ",")])
    }

    /// 單一頻道最近的直播存檔與影片。
    func recent(channelID: String) async throws -> [Video] {
        try await get("/videos", ["channel_id": channelID, "status": "past", "limit": "10"])
    }

    /// 團體的頻道清單。API 每次最多 50 筆，最多讀 6 頁。
    func channels(org: String) async throws -> [Channel] {
        var all: [Channel] = []
        for page in 0..<6 {
            let part: [Channel] = try await get("/channels", [
                "org": org, "type": "vtuber", "limit": "50", "offset": String(page * 50),
            ])
            all += part
            if part.count < 50 { break }
        }
        return all
    }
}
