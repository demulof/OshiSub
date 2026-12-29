import Foundation

/// Holodex 頻道。釘選清單直接存這個結構。
struct Channel: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    var englishName: String?
    var org: String?
    var photo: String?

    enum CodingKeys: String, CodingKey {
        case id, name, org, photo
        case englishName = "english_name"
    }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return true }
        return name.lowercased().contains(q) || (englishName ?? "").lowercased().contains(q)
    }
}

/// Holodex 影片或直播。
struct Video: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let status: String
    var duration: Double?
    var startScheduled: String?
    var startActual: String?
    var availableAt: String?
    var liveViewers: Int?
    var channel: Channel?
    var channelID: String?

    enum CodingKeys: String, CodingKey {
        case id, title, status, duration, channel
        case startScheduled = "start_scheduled"
        case startActual = "start_actual"
        case availableAt = "available_at"
        case liveViewers = "live_viewers"
        case channelID = "channel_id"
    }

    var isLive: Bool { status == "live" }
    var isUpcoming: Bool { status == "upcoming" || status == "new" }
    var ownerID: String? { channel?.id ?? channelID }

    var date: Date? {
        for text in [startActual, startScheduled, availableAt] {
            if let text, let date = Video.parseDate(text) { return date }
        }
        return nil
    }

    static func parseDate(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }

    /// 由貼上的連結建立，還不知道標題與長度。
    static func pasted(id: String) -> Video {
        Video(id: id, title: "貼上的影片", status: "unknown")
    }
}
