import Foundation

/// 使用者自己的譯名。與內建詞相同時以這裡為準；中文留空代表不使用該內建詞。
struct GlossaryEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var source: String
    var target: String
}

enum VTuberGroup: CaseIterable {
    case hololive, vspo, nijisanji

    /// Holodex 的團體名稱、頻道名稱或標題中會出現的字。
    var keywords: [String] {
        switch self {
        case .hololive: ["hololive", "holostars", "ホロライブ", "ホロスターズ"]
        case .vspo: ["vspo", "ぶいすぽ"]
        case .nijisanji: ["nijisanji", "にじさんじ"]
        }
    }
}

struct BuiltinTerm: Identifiable, Hashable {
    let category: String
    let source: String
    let target: String
    var id: String { source }

    /// 沒有團體的是通用詞，任何頻道都會使用。
    var group: VTuberGroup? {
        if category.hasPrefix("hololive") { return .hololive }
        if category.hasPrefix("VSPO") { return .vspo }
        if category.hasPrefix("彩虹社") { return .nijisanji }
        return nil
    }
    var isMember: Bool { category.hasSuffix("成員") || category.hasSuffix("海外") }

    /// 手機內建翻譯只能直接換字，太短的詞容易誤換到一般用語，只交給 Gemini 參考。
    var isSafeToReplace: Bool {
        if source.count >= 4 { return true }
        if source.count == 3 { return !source.allSatisfy { $0.isHiragana || $0 == "ー" } }
        return source.count == 2 && isMember && source.allSatisfy(\.isKanji)
    }
}

enum BuiltinGlossary {
    static let terms: [BuiltinTerm] = {
        var category = "", result: [BuiltinTerm] = []
        for line in BuiltinGlossaryData.text.split(separator: "\n") {
            if line.hasPrefix("# ") { category = String(line.dropFirst(2)); continue }
            let parts = line.split(separator: "\t")
            if parts.count == 2 {
                result.append(BuiltinTerm(category: category, source: String(parts[0]), target: String(parts[1])))
            }
        }
        return result
    }()

    static let categories: [String] = terms.reduce(into: []) { if $0.last != $1.category { $0.append($1.category) } }

    /// 從頻道與標題判斷要用哪些團體的名單。聯動時可能同時有好幾個。
    static func groups(channel: String, org: String, title: String) -> Set<VTuberGroup> {
        let all = [channel, org, title].joined(separator: "\n").lowercased()
        var found = Set(VTuberGroup.allCases.filter { $0.keywords.contains(where: all.contains) })
        let names = channel + "\n" + title
        // 一、兩個字的名字要獨立出現才算，例如「叶 / Kanae」。
        let words = Set(channel.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        for term in terms where term.isMember {
            guard let group = term.group, !found.contains(group) else { continue }
            if term.source.count >= 3 ? names.contains(term.source) : words.contains(term.source) { found.insert(group) }
        }
        return found
    }
}

/// 觀看某支影片時實際使用的詞庫。
struct Glossary {
    let custom: [GlossaryEntry]
    let builtin: [BuiltinTerm]
    private let index: [Character: [Term]]

    private struct Term {
        let source: String
        let target: String
        let isBuiltin: Bool
    }

    init(custom: [GlossaryEntry], builtin: [BuiltinTerm] = []) {
        let replaced = Set(custom.map(\.source))
        let own = custom.filter { !$0.source.isEmpty && !$0.target.isEmpty }
        let rest = builtin.filter { !replaced.contains($0.source) }
        self.custom = own
        self.builtin = rest
        let terms = own.map { Term(source: $0.source, target: $0.target, isBuiltin: false) }
            + rest.filter(\.isSafeToReplace).map { Term(source: $0.source, target: $0.target, isBuiltin: true) }
        // 長詞優先。
        index = Dictionary(grouping: terms) { $0.source.first! }
            .mapValues { $0.sorted { $0.source.count > $1.source.count } }
    }

    init(custom: [GlossaryEntry], channel: String, org: String, title: String) {
        let groups = BuiltinGlossary.groups(channel: channel, org: org, title: title)
        self.init(custom: custom, builtin: BuiltinGlossary.terms.filter { $0.group.map(groups.contains) ?? true })
    }

    /// 內建翻譯無法吃詞庫，所以翻譯前先把日文詞換成指定譯名。
    func apply(to text: String) -> String {
        // 只掃描一次，已換好的譯名不會再被其他短詞改掉。
        var result = "", rest = Substring(text), previous: Character?
        while let first = rest.first {
            let hit = index[first]?.first { term in
                rest.hasPrefix(term.source)
                    && (!term.isBuiltin || Self.isWhole(term.source, after: previous,
                                                        before: rest.dropFirst(term.source.count).first))
            }
            let length = hit?.source.count ?? 1
            result += hit?.target ?? String(first)
            previous = rest.prefix(length).last
            rest = rest.dropFirst(length)
        }
        return result
    }

    /// 片假名詞前後不可再接片假名，避免把「フレンド」裡的「フレン」換掉。
    private static func isWhole(_ word: String, after previous: Character?, before next: Character?) -> Bool {
        if let previous, previous.isKatakana, word.first?.isKatakana == true { return false }
        if let next, next.isKatakana, word.last?.isKatakana == true { return false }
        return true
    }

    /// 給 Gemini 的譯名表。有指定句子時只挑用得到的詞。
    /// 超過 limit 字就停止，依自訂、暱稱、成員、用語的順序保留。
    func prompt(for text: String? = nil, limit: Int = .max) -> String {
        func rank(_ term: BuiltinTerm) -> Int { term.group == nil ? 2 : term.category.hasSuffix("暱稱") ? 0 : 1 }
        let ordered = (0...2).flatMap { level in builtin.filter { rank($0) == level } }
        let pairs = custom.map { ($0.source, $0.target) } + ordered.map { ($0.source, $0.target) }
        var lines: [String] = [], size = 0
        for (source, target) in pairs where text?.contains(source) ?? true {
            let line = "\(source)→\(target)"
            size += line.count + 1
            if size > limit { break }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}

private extension Character {
    func isIn(_ range: ClosedRange<UInt32>) -> Bool { unicodeScalars.first.map { range.contains($0.value) } ?? false }
    var isHiragana: Bool { isIn(0x3041...0x309F) }
    /// 含長音符號，不含「・」。
    var isKatakana: Bool { isIn(0x30A1...0x30FA) || isIn(0x30FC...0x30FE) }
    var isKanji: Bool { isIn(0x4E00...0x9FFF) }
}
