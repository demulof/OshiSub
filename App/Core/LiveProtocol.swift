import Foundation

/// Gemini Live Translate 的訊息格式。與連線分開，方便測試。
enum LiveProtocol {
    static let defaultModel = "gemini-4-live-translate"

    static func url(apiKey: String) -> URL? {
        var parts = URLComponents(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")
        parts?.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        return parts?.url
    }

    static func setup(instruction: String) -> String {
        json(["setup": [
            "model": "models/" + defaultModel,
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "translationConfig": ["targetLanguageCode": "zh-Hant", "echoTargetLanguage": false],
            ] as [String: Any],
            "systemInstruction": ["parts": [["text": instruction]]],
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
        ] as [String: Any]])
    }

    static func audio(_ pcm: Data) -> String {
        json(["realtimeInput": ["audio": ["data": pcm.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]]])
    }

    static func instruction(channel: String, title: String, glossary: Glossary) -> String {
        var lines = ["這是日文 VTuber 的直播或影片。請翻成自然口語的台灣繁體中文，保留說話的語氣。",
                     "人名、遊戲名與網路用語請依內容判斷，不要逐字直譯。"]
        if !channel.isEmpty { lines.append("頻道：\(channel)") }
        if !title.isEmpty { lines.append("標題：\(title)") }
        // 語音模式的免費額度以每分鐘計算，譯名表控制在 3,500 字內。
        let terms = glossary.prompt(limit: 3500)
        if !terms.isEmpty { lines.append("固定譯名（聽到這些詞時使用，沒聽到就忽略）：\n" + terms) }
        return lines.joined(separator: "\n")
    }

    private static func json(_ value: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    struct Event: Equatable {
        var isReady = false
        var source = ""
        var target = ""
        var turnEnded = false
        var goAway = false
    }

    /// 伺服器也會回傳中文語音，App 不播放，直接略過。
    static func parse(_ data: Data) -> Event {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let content = root["serverContent"] as? [String: Any]
        func text(_ key: String) -> String { (content?[key] as? [String: Any])?["text"] as? String ?? "" }
        return Event(isReady: root["setupComplete"] != nil,
                     source: text("inputTranscription"), target: text("outputTranscription"),
                     turnEnded: content?["turnComplete"] as? Bool == true
                        || content?["generationComplete"] as? Bool == true,
                     goAway: root["goAway"] != nil)
    }
}

/// 把陸續收到的片段接成一句一句的字幕。
struct TranscriptAssembler {
    private(set) var source = ""
    private(set) var target = ""

    struct Sentence: Equatable {
        let source: String
        let target: String
    }

    mutating func add(source newSource: String, target newTarget: String) {
        source = Self.join(source, newSource)
        target = Self.join(target, newTarget)
    }

    /// 取出已完整的句子。force 用在停頓或一輪結束，不管有沒有句號都收尾。
    mutating func take(force: Bool) -> Sentence? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if force { source = "" }
            return nil
        }
        var end = target.endIndex
        if !force {
            if let mark = target.lastIndex(where: LiveSegmenter.endings.contains) {
                end = target.index(after: mark)
            } else if target.count > 32, let comma = target.lastIndex(of: "，") {
                end = target.index(after: comma)
            } else {
                return target.count > 48 ? take(force: true) : nil
            }
            // 太短的句子先留著，和下一句一起顯示，避免一閃而過。
            guard target.distance(from: target.startIndex, to: end) >= 6 else { return nil }
        }
        let sentence = Sentence(source: source.trimmingCharacters(in: .whitespacesAndNewlines),
                                target: String(target[..<end]).trimmingCharacters(in: .whitespacesAndNewlines))
        target = String(target[end...])
        source = ""
        return sentence
    }

    /// 文件沒有說明片段是新增的部分還是累積的全文，兩種都能處理。
    private static func join(_ old: String, _ new: String) -> String {
        if new.isEmpty { return old }
        if old.count >= 2, new.hasPrefix(old) { return new }
        return old + new
    }
}
