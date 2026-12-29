import Foundation

struct SubtitleLine: Codable, Identifiable, Equatable {
    var id = UUID()
    var start: Double
    var end: Double
    var source: String
    var target: String
}

/// 依播放時間找出要顯示的字幕。lines 必須依 start 排序。
struct SubtitleTimeline {
    let lines: [SubtitleLine]

    init(_ lines: [SubtitleLine]) { self.lines = lines.sorted { $0.start < $1.start } }

    func line(at time: Double) -> SubtitleLine? {
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let line = lines[low - 1]
        return time <= line.end ? line : nil
    }
}

struct GlossaryEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var source: String
    var target: String
}

enum Glossary {
    static let starter: [GlossaryEntry] = [
        .init(source: "てぇてぇ", target: "好尊"),
        .init(source: "スパチャ", target: "SC"),
        .init(source: "メンバーシップ", target: "會員"),
        .init(source: "凸待ち", target: "等人連線"),
        .init(source: "歌枠", target: "歌回"),
        .init(source: "切り抜き", target: "精華剪輯"),
    ]

    static func usable(_ entries: [GlossaryEntry]) -> [GlossaryEntry] {
        entries.filter { !$0.source.isEmpty && !$0.target.isEmpty }
            .sorted { $0.source.count > $1.source.count }
    }

    /// 內建翻譯無法吃詞庫，所以翻譯前先把日文詞換成指定譯名。長詞優先。
    static func apply(_ entries: [GlossaryEntry], to text: String) -> String {
        // 只掃描一次，已換好的譯名不會再被其他短詞改掉。
        let terms = usable(entries)
        var result = "", rest = Substring(text)
        while let first = rest.first {
            if let hit = terms.first(where: { rest.hasPrefix($0.source) }) {
                result += hit.target
                rest = rest.dropFirst(hit.source.count)
            } else {
                result.append(first)
                rest = rest.dropFirst()
            }
        }
        return result
    }

    /// 只挑出這句話用得到的詞，避免每次都送整本詞庫。
    static func prompt(_ entries: [GlossaryEntry], for text: String? = nil) -> String {
        usable(entries).filter { text == nil || text!.contains($0.source) }
            .map { "\($0.source) → \($0.target)" }.joined(separator: "\n")
    }
}
