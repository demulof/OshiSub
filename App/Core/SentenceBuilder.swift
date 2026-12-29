import Foundation

/// 把系統分段送來的日文接成完整句子。
/// 系統常在一句話中間就送出一段，沒看到句尾標點前先留著，等後面的內容接上。
struct SentenceBuilder {
    static let endings: Set<Character> = ["。", "！", "？", "!", "?", "…"]
    static let maxLength = 80
    private(set) var held = ""

    static func isComplete(_ text: String) -> Bool { text.last.map(endings.contains) ?? false }

    /// 加入一段已確定的文字。句子完整時回傳整句，否則回傳 nil。
    mutating func add(_ text: String) -> String? {
        held += text
        if Self.isComplete(held) { return flush() }
        guard held.count > Self.maxLength else { return nil }
        // 一直沒有句尾時，優先在最後一個逗號切開，後半段留到下一句。
        guard let comma = held.lastIndex(of: "、") else { return flush() }
        let end = held.index(after: comma)
        let sentence = String(held[..<end])
        held = String(held[end...])
        return sentence
    }

    /// 停頓夠久，不管有沒有句尾都收尾。
    mutating func flush() -> String? {
        defer { held = "" }
        return held.isEmpty ? nil : held
    }
}

enum Caption {
    /// 全螢幕只放得下兩行，太長時保留最新的部分，盡量從標點後面開始。
    static func tail(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let tail = text.suffix(limit)
        let marks: Set<Character> = ["，", "、", "。", "！", "？", " "]
        if let mark = tail.prefix(limit / 2).firstIndex(where: marks.contains) {
            return String(tail[tail.index(after: mark)...]).trimmingCharacters(in: .whitespaces)
        }
        return String(tail)
    }
}
