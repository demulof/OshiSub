import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import UIKit

/// Google 登入。使用系統的登入視窗，密碼只在 Google 的頁面輸入；長期憑證只存在鑰匙圈。
@MainActor @Observable
final class GoogleAuth: NSObject {
    private(set) var isSignedIn = !Keychain.read("googleRefresh").isEmpty
    @ObservationIgnored private var access: (token: String, expires: Date)?
    @ObservationIgnored private var session: ASWebAuthenticationSession?

    func signIn(clientID: String) async throws {
        guard GoogleOAuth.isValid(clientID: clientID) else {
            throw ServiceError(message: "用戶端 ID 格式不正確，結尾應該是 \(GoogleOAuth.suffix)")
        }
        let verifier = Self.random(), state = Self.random()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        guard let url = GoogleOAuth.authorizeURL(clientID: clientID, challenge: challenge, state: state) else {
            throw ServiceError(message: "登入網址錯誤")
        }
        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url, callback: .customScheme(GoogleOAuth.scheme(clientID: clientID))) { @Sendable url, error in
                if let url { continuation.resume(returning: url) } else {
                    continuation.resume(throwing: error ?? CancellationError())
                }
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { continuation.resume(throwing: ServiceError(message: "無法開啟登入視窗")) }
        }
        session = nil
        let token = try await request([
            "client_id": clientID, "code": try GoogleOAuth.code(from: callback, state: state),
            "code_verifier": verifier, "grant_type": "authorization_code",
            "redirect_uri": GoogleOAuth.redirect(clientID: clientID),
        ])
        guard let refresh = token.refresh_token else { throw ServiceError(message: "Google 沒有提供長期登入憑證") }
        Keychain.write(refresh, for: "googleRefresh")
        remember(token)
        isSignedIn = true
    }

    func accessToken(clientID: String) async throws -> String {
        if let access, access.expires > Date() { return access.token }
        let token = try await request([
            "client_id": clientID, "refresh_token": Keychain.read("googleRefresh"), "grant_type": "refresh_token",
        ])
        remember(token)
        return token.access_token
    }

    /// 同時向 Google 撤銷授權。
    func signOut() async {
        let refresh = Keychain.read("googleRefresh")
        clear()
        guard !refresh.isEmpty, let url = URL(string: "https://oauth2.googleapis.com/revoke") else { return }
        var r = URLRequest(url: url, timeoutInterval: 10)
        r.httpMethod = "POST"
        r.httpBody = GoogleOAuth.form(["token": refresh])
        _ = try? await URLSession.shared.data(for: r)
    }

    private func clear() {
        Keychain.write("", for: "googleRefresh")
        access = nil
        isSignedIn = false
    }

    private func remember(_ token: GoogleOAuth.Token) {
        access = (token.access_token, Date().addingTimeInterval(token.expires_in - 60))
    }

    private func request(_ fields: [String: String]) async throws -> GoogleOAuth.Token {
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else { throw URLError(.badURL) }
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = GoogleOAuth.form(fields)
        let (data, response) = try await URLSession.shared.data(for: r)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let code = json?["error"] as? String ?? "未知"
            if code == "invalid_grant", fields["grant_type"] == "refresh_token" {
                clear()
                throw ServiceError(message: "Google 登入已過期，請到設定重新登入")
            }
            throw ServiceError(message: "Google 登入失敗（\(json?["error_description"] as? String ?? code)）")
        }
        return try JSONDecoder().decode(GoogleOAuth.Token.self, from: data)
    }

    private static func random() -> String {
        base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }
    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

extension GoogleAuth: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first?.keyWindow ?? ASPresentationAnchor()
    }
}
