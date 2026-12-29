import Foundation

/// 決定下一個要翻譯什麼。
/// 已說完的句子優先，而且最新的先翻，讓畫面跟得上；較早的句子之後補上，不會被丟掉。
/// 沒有完整句子等待時，才翻譯正在說的半句。
struct TranslationQueue {
    enum Job: Equatable {
        case line(UUID)
        case partial(String)
    }

    private var pending: [UUID] = []
    private var partial = ""
    private var translatedPartial = ""

    mutating func add(_ id: UUID) {
        pending.append(id)
        partial = ""
        translatedPartial = ""
    }

    mutating func setPartial(_ text: String) { partial = text }

    mutating func next() -> Job? {
        if let id = pending.popLast() { return .line(id) }
        // 一兩個字的翻譯沒有意義，只會閃爍。
        guard partial.count >= 3, partial != translatedPartial else { return nil }
        translatedPartial = partial
        return .partial(partial)
    }
}
