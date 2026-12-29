import Foundation

/// Google 登入的網址與資料格式。實際登入流程在 GoogleAuth。
enum GoogleOAuth {
    static let scope = "https://www.googleapis.com/auth/youtube.readonly"
    static let suffix = ".apps.googleusercontent.com"

    static func isValid(clientID: String) -> Bool {
        clientID.hasSuffix(suffix) && clientID.count > suffix.count && !clientID.contains(where: \.isWhitespace)
    }

    /// iOS 用戶端固定用反轉的用戶端 ID 當作返回 App 的網址。
    static func scheme(clientID: String) -> String {
        "com.googleusercontent.apps." + clientID.dropLast(suffix.count)
    }
    static func redirect(clientID: String) -> String { scheme(clientID: clientID) + ":/oauth2redirect" }

    static func authorizeURL(clientID: String, challenge: String, state: String) -> URL? {
        var parts = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")
        parts?.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirect(clientID: clientID)),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: scope),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
        ]
        return parts?.url
    }

    static func code(from callback: URL, state: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            throw ServiceError(message: error == "access_denied" ? "你沒有同意授權" : "Google 登入失敗（\(error)）")
        }
        guard value("state") == state, let code = value("code"), !code.isEmpty else {
            throw ServiceError(message: "Google 登入回傳的資料不正確")
        }
        return code
    }

    static func form(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func escape(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        return Data(fields.sorted { $0.key < $1.key }.map { escape($0.key) + "=" + escape($0.value) }
            .joined(separator: "&").utf8)
    }

    struct Token: Decodable {
        let access_token: String
        let expires_in: Double
        var refresh_token: String?
    }
}
