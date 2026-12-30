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
