
import Foundation
import AuthenticationServices
import WebKit
import SwiftUI
import UIKit

// In-app PSN sign-in to fetch the PSN Account ID automatically.
// Uses Sony's official Remote Play OAuth page (same flow Chiaki uses).
// The user types credentials only into Sony's page in the system auth
// session; this app never sees, logs or stores the password. Only the
// resulting 8-byte Account ID is kept, in the Keychain.
@MainActor
final class PSNLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = PSNLogin()
    private var session: ASWebAuthenticationSession?

    private let clientID = "ba495a24-818c-472b-b12d-ff231c1b5745"
    private let clientSecret = "mvaiZkRsAsI1IBkY"
    private let redirectURI = "https://remoteplay.dl.playstation.net/remoteplay/redirect"

    enum LoginError: LocalizedError {
        case cancelled, noCode, token, account, network
        var errorDescription: String? {
            switch self {
            case .cancelled: return "PSN sign-in was cancelled."
            case .noCode: return "Sony didn't return a sign-in code. Try again."
            case .token: return "Sony rejected the sign-in code. Try again."
            case .account: return "Couldn't read your PSN Account ID. Try again."
            case .network: return "Network error talking to Sony. Check Wi-Fi and try again."
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow } ?? ASPresentationAnchor()
    }

    /// Opens Sony's login, exchanges the code, returns 8-byte Account ID.
    func fetchAccountID() async throws -> Data {
        let code = try await authorize()
        let token = try await exchange(code: code)
        return try await accountID(token: token)
    }

    var authorizeURL: URL {
        var c = URLComponents(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/authorize")!
        c.queryItems = [
            .init(name: "service_entity", value: "urn:service-entity:psn"),
            .init(name: "response_type", value: "code"),
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "scope", value: "psn:clientapp"),
            .init(name: "request_locale", value: "en_US"),
            .init(name: "ui", value: "pr"),
            .init(name: "service_logo", value: "ps"),
            .init(name: "layout_type", value: "popup"),
            .init(name: "smcid", value: "remoteplay"),
            .init(name: "prompt", value: "always"),
            .init(name: "PlatformPrivacyWs1", value: "minimal"),
        ]
        return c.url!
    }

    private func authorize() async throws -> String {
        var c = URLComponents(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/authorize")!
        c.queryItems = [
            .init(name: "service_entity", value: "urn:service-entity:psn"),
            .init(name: "response_type", value: "code"),
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "scope", value: "psn:clientapp"),
            .init(name: "request_locale", value: "en_US"),
            .init(name: "ui", value: "pr"),
            .init(name: "service_logo", value: "ps"),
            .init(name: "layout_type", value: "popup"),
            .init(name: "smcid", value: "remoteplay"),
            .init(name: "prompt", value: "always"),
            .init(name: "PlatformPrivacyWs1", value: "minimal"),
        ]
        let url = c.url!
        return try await withCheckedThrowingContinuation { cont in
            // Callback is Sony's https redirect page; ASWebAuthenticationSession
            // can't intercept https, so use the https callback API (iOS 17.4+)
            // matching that host/path. Fallback scheme kept for older iOS:
            // session still shows Sony page; user can cancel.
            let s: ASWebAuthenticationSession
            if #available(iOS 17.4, *) {
                s = ASWebAuthenticationSession(url: url,
                    callback: .https(host: "remoteplay.dl.playstation.net", path: "/remoteplay/redirect")) { cb, err in
                    if let cb,
                       let code = URLComponents(url: cb, resolvingAgainstBaseURL: false)?
                           .queryItems?.first(where: { $0.name == "code" })?.value {
                        cont.resume(returning: code)
                    } else if let err = err as? ASWebAuthenticationSessionError,
                              err.code == .canceledLogin {
                        cont.resume(throwing: LoginError.cancelled)
                    } else {
                        cont.resume(throwing: LoginError.noCode)
                    }
                }
            } else {
                s = ASWebAuthenticationSession(url: url, callbackURLScheme: nil) { _, _ in
                    cont.resume(throwing: LoginError.noCode)
                }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = false
            self.session = s
            if !s.start() { cont.resume(throwing: LoginError.noCode) }
        }
    }

    private func basicAuth() -> String {
        "Basic " + Data("\(clientID):\(clientSecret)".utf8).base64EncodedString()
    }

    func fetchAccountID(code: String) async throws -> Data {
        let token = try await exchange(code: code)
        return try await accountID(token: token)
    }

    private func exchange(code: String) async throws -> String {
        var req = URLRequest(url: URL(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/token")!)
        req.httpMethod = "POST"
        req.setValue(basicAuth(), forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = "grant_type=authorization_code&code=\(code)&redirect_uri=\(redirectURI)&"
        req.httpBody = body.data(using: .utf8)
        let data: Data
        do { data = try await URLSession.shared.data(for: req).0 }
        catch { throw LoginError.network }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = obj["access_token"] as? String else { throw LoginError.token }
        return token
    }

    private func accountID(token: String) async throws -> Data {
        let esc = token.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? token
        var req = URLRequest(url: URL(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/token/\(esc)")!)
        req.setValue(basicAuth(), forHTTPHeaderField: "Authorization")
        let data: Data
        do { data = try await URLSession.shared.data(for: req).0 }
        catch { throw LoginError.network }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let uidStr = obj["user_id"] as? String,
              let uid = UInt64(uidStr) else { throw LoginError.account }
        // Chiaki/PS5 regist wants the 8 bytes little-endian
        // (upstream psn-account-id.py: user_id.to_bytes(8, "little")).
        // Big-endian here made the PS5 reject pairing (CE-110032-7).
        var le = uid.littleEndian
        return Data(bytes: &le, count: 8)
    }
}


/// In-app Sony sign-in page. Intercepts Sony's redirect to
/// remoteplay.dl.playstation.net/remoteplay/redirect?code=... and hands
/// the code back. Credentials are typed only into Sony's page.
struct PSNLoginWebView: UIViewRepresentable {
    var onCode: (String) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }
    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView()
        wv.navigationDelegate = context.coordinator
        wv.load(URLRequest(url: PSNLogin.shared.authorizeURL))
        return wv
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCode: (String) -> Void
        var done = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url,
               url.host == "remoteplay.dl.playstation.net",
               url.path.hasPrefix("/remoteplay/redirect"),
               let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                   .queryItems?.first(where: { $0.name == "code" })?.value,
               !done {
                done = true
                decisionHandler(.cancel)
                onCode(code)
                return
            }
            decisionHandler(.allow)
        }
    }
}

/// Full-screen Sony sign-in sheet with a close button.
struct PSNLoginSheet: View {
    var onCode: (String) -> Void
    var onCancel: () -> Void
    var body: some View {
        ZStack(alignment: .topTrailing) {
            PSNLoginWebView(onCode: onCode, onCancel: onCancel)
                .ignoresSafeArea()
            Button { onCancel() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.white, Color.black.opacity(0.55))
            }
            .padding(.top, 54).padding(.trailing, 18)
        }
    }
}
