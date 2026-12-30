import Foundation

/// 把不斷更新的日文辨識結果切成一句一句。
///
/// 系統會一直改寫「還沒確定」的文字，對方連續說話時可能長達數十秒。
/// 這裡只看連續兩次更新都沒變的部分，在句尾、子句或詞的交界切開；切出去的句子不再改動。
struct LiveSegmenter {
    static let endings: Set<Character> = ["。", "！", "？", "!", "?", "…"]
    /// 超過這個長度就找子句交界。
    static let softLimit = 26
    /// 超過這個長度一定切開。約為中文字幕兩到三行。
    static let hardLimit = 42

    /// 系統已確定、但還沒湊成一句的文字。
    private var held = ""
    /// 目前未確定文字中，還沒切出去的部分。
    private var rest = ""
    /// 目前未確定文字中，已經切出去的部分。
    private var consumed = ""

    /// 正在說的句子。
    var open: String { held + rest }

    static func isComplete(_ text: String) -> Bool { text.last.map(endings.contains) ?? false }

    mutating func update(_ text: String) -> [String] {
        let new = Self.remainder(of: text, after: consumed)
        let stable = zip(new, rest).prefix { $0 == $1 }.count
        rest = new
        return cutAll(stable: held.count + stable)
    }

    mutating func finalize(_ text: String) -> [String] {
        held += Self.remainder(of: text, after: consumed)
        rest = ""
        consumed = ""
        var sentences = cutAll(stable: held.count)
        if Self.isComplete(held) {
            sentences.append(held)
            held = ""
        }
        return sentences
    }

    /// 停頓夠久，把目前的內容收成一句。
    mutating func flush() -> String? {
        let text = open
        consumed += rest
        held = ""
        rest = ""
        return text.isEmpty ? nil : text
    }

    private mutating func cutAll(stable: Int) -> [String] {
        var sentences: [String] = []
        var stable = stable
        while let count = Self.cut(open, stable: stable) {
            sentences.append(String(open.prefix(count)))
            let fromHeld = min(count, held.count)
            held.removeFirst(fromHeld)
            consumed += rest.prefix(count - fromHeld)
            rest.removeFirst(count - fromHeld)
            stable -= count
        }
        return sentences
    }

    /// 回傳要切出的字數，還不該切時回傳 nil。
    static func cut(_ text: String, stable: Int) -> Int? {
        let chars = Array(text)
        let stable = min(stable, chars.count)
        // 1. 句尾標點，而且後面已經接著說別的。太短的先和下一句放在一起。
        let marks = (0..<min(stable, hardLimit)).filter { endings.contains(chars[$0]) && $0 + 1 < chars.count }
        if let mark = marks.last, mark + 1 >= 6 { return mark + 1 }
        guard stable > softLimit else { return nil }
        let window = 10..<min(stable, hardLimit)
        // 2. 逗號。
        if let comma = window.last(where: { chars[$0] == "、" }) { return comma + 1 }
        // 3. 常見的子句結尾。
        if let clause = window.last(where: { isClauseEnd(chars, at: $0) }) { return clause + 1 }
        guard stable > hardLimit else { return nil }
        // 4. 平假名接漢字或片假名，通常是詞的交界。
        if let word = window.last(where: { isHiragana(chars[$0]) && !isHiragana(chars[$0 + 1]) }) { return word + 1 }
        return hardLimit
    }

    private static let clauseEnds: [[Character]] = [
        "ですけど", "ますけど", "んだけど", "だけど", "けれど", "けど", "ので", "だから", "たから", "るから", "ですね", "ますね",
        "ですよ", "ますよ", "ました", "でした", "です", "ます", "のよ", "のね", "だよね", "だよ", "だね", "よね", "たよ", "るよ", "かな", "らしい",
        "みたいな", "そうそう",
    ].map(Array.init)
    /// 後面接這些字代表子句還沒結束，例如「です」後面的「ね」。
    private static let tails: Set<Character> = ["ね", "よ", "か", "が", "け", "ど", "し", "の", "な", "ら", "そ", "う", "っ", "ん", "、", "。"]

    private static func isClauseEnd(_ chars: [Character], at index: Int) -> Bool {
        guard index + 1 < chars.count, !tails.contains(chars[index + 1]) else { return false }
        return clauseEnds.contains { end in
            index + 1 >= end.count && Array(chars[(index + 1 - end.count)...index]) == end
        }
    }

    private static func isHiragana(_ c: Character) -> Bool {
        c.unicodeScalars.first.map { (0x3041...0x309F).contains($0.value) } ?? false
    }

    /// 去掉已切出的開頭。系統可能改寫過前面的字或補上標點，所以用切點附近的字對位。
    static func remainder(of text: String, after consumed: String) -> String {
        guard !consumed.isEmpty else { return text }
        var start = min(consumed.count, text.count)
        if !text.hasPrefix(consumed) {
            let chars = Array(text)
            search: for size in stride(from: min(6, consumed.count), through: 2, by: -1) {
                let tail = Array(consumed.suffix(size))
                let hits = stride(from: size, through: chars.count, by: 1)
                    .filter { abs($0 - consumed.count) <= 12 && Array(chars[($0 - size)..<$0]) == tail }
                if let best = hits.min(by: { abs($0 - consumed.count) < abs($1 - consumed.count) }) {
                    start = best
                    break search
                }
            }
        }
        return String(text.dropFirst(start).drop { "。、！？!? ".contains($0) })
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
