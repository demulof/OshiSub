import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct GeminiClient {
    let apiKey: String
    var model = GeminiClient.defaultModel
    static let defaultModel = "gemini-3.8-flash"
    /// 單次處理上限。太長的影片輸出容易被截斷，改用即時翻譯。
    static let maxVideoMinutes = 30.0

    // MARK: 影片：整支影片一次產生有時間軸的字幕

    func subtitles(videoID: String, glossary: [GlossaryEntry]) async throws -> [SubtitleLine] {
        let terms = Glossary.prompt(glossary)
        let prompt = """
        這是日文 VTuber 影片。請把所有說話內容逐句轉成日文，並翻譯成自然口語的台灣繁體中文。
        每句最長約 6 秒，太長就拆開。沒有人說話的地方不要產生字幕，聽不清楚的不要猜。
        start 與 end 是影片時間，格式為 MM:SS，超過一小時用 H:MM:SS。
        \(terms.isEmpty ? "" : "固定譯名：\n" + terms)
        """
        let item: [String: Any] = [
            "type": "OBJECT",
            "properties": ["start": ["type": "STRING"], "end": ["type": "STRING"],
                           "ja": ["type": "STRING"], "zh": ["type": "STRING"]],
            "required": ["start", "end", "ja", "zh"],
        ]
        let text = try await generate(parts: [
            ["file_data": ["file_uri": "https://www.youtube.com/watch?v=\(videoID)"]],
            ["text": prompt],
        ], config: ["responseMimeType": "application/json",
                    "responseSchema": ["type": "ARRAY", "items": item]], timeout: 600)
        let lines = Self.parseSubtitles(text)
        guard !lines.isEmpty else { throw ServiceError(message: "沒有辨識到說話內容") }
        return lines
    }

    // MARK: 直播：單句翻譯

    func translate(_ text: String, context: [String], glossary: [GlossaryEntry]) async throws -> String {
        let terms = Glossary.prompt(glossary, for: text)
        let prompt = """
        把 VTuber 直播的日文語音辨識結果翻成自然口語的台灣繁體中文。辨識可能有同音錯字，請依前文修正。
        只輸出譯文，不要解釋。
        \(terms.isEmpty ? "" : "固定譯名：\n\(terms)\n")前文：\(context.joined(separator: " "))
        原文：\(text)
        """
        return try await generate(parts: [["text": prompt]], config: [:], timeout: 8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 共用

    private func generate(parts: [[String: Any]], config: [String: Any], timeout: Double) async throws -> String {
        guard !apiKey.isEmpty else { throw ServiceError(message: "還沒有設定 Gemini 金鑰") }
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            throw ServiceError(message: "Gemini 模型名稱格式錯誤")
        }
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = "POST"
        r.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["contents": [["parts": parts]]]
        if !config.isEmpty { body["generationConfig"] = config }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: r)
        return try Self.parseResponse(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func parseResponse(_ data: Data, status: Int) throws -> String {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            if status == 429 { throw ServiceError(message: "Gemini 用量已達上限，請稍後再試") }
            let detail = (json["error"] as? [String: Any])?["message"] as? String
            throw ServiceError(message: "Gemini 錯誤（\(status)）：\(detail ?? "沒有說明")")
        }
        let first = (json["candidates"] as? [[String: Any]])?.first
        let parts = (first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        let text = parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
        if first?["finishReason"] as? String == "MAX_TOKENS" {
            throw ServiceError(message: "影片內容太長，字幕沒有產生完整，請改用即時翻譯")
        }
        guard !text.isEmpty else { throw ServiceError(message: "Gemini 沒有回傳內容") }
        return text
    }

    static func parseSubtitles(_ text: String) -> [SubtitleLine] {
        struct Raw: Decodable { let start, end, ja, zh: String }
        guard let raws = try? JSONDecoder().decode([Raw].self, from: Data(text.utf8)) else { return [] }
        return raws.compactMap { raw in
            guard let start = seconds(raw.start), let end = seconds(raw.end),
                  !raw.zh.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            // 時間只到秒，至少顯示 1.5 秒。
            return SubtitleLine(start: start, end: max(end, start + 1.5), source: raw.ja, target: raw.zh)
        }.sorted { $0.start < $1.start }
    }

    static func seconds(_ stamp: String) -> Double? {
        let parts = stamp.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        var total = 0.0
        for part in parts {
            guard let n = Double(part), n >= 0 else { return nil }
            total = total * 60 + n
        }
        return total
    }
}
