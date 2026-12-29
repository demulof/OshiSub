import Foundation

enum YouTubeLink {
    /// 從 YouTube 網址（一般、直播、Shorts、短網址）或 11 碼影片 ID 取出影片 ID。
    static func videoID(from input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if isID(text) { return text }
        let full = text.contains("://") ? text : "https://" + text
        guard let parts = URLComponents(string: full),
              let host = parts.host?.lowercased() else { return nil }
        let path = parts.path.split(separator: "/").map(String.init)

        if host == "youtu.be" { return path.first.flatMap { isID($0) ? $0 : nil } }
        guard host == "youtube.com" || host.hasSuffix(".youtube.com") else { return nil }
        if let v = parts.queryItems?.first(where: { $0.name == "v" })?.value, isID(v) { return v }
        if path.count >= 2, ["live", "shorts", "embed"].contains(path[0]), isID(path[1]) { return path[1] }
        return nil
    }

    static func isShorts(_ input: String) -> Bool { input.contains("/shorts/") }

    private static func isID(_ s: String) -> Bool {
        s.count == 11 && s.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_")
        }
    }
}
