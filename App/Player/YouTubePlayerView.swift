import SwiftUI
import WebKit

/// 官方 YouTube 嵌入播放器。
struct YouTubePlayerView: UIViewRepresentable {
    let videoID: String
    var onTime: (Double) -> Void
    var onDuration: (Double) -> Void
    var onPaused: (Bool) -> Void
    var onError: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(WeakHandler(context.coordinator), name: "player")
        let view = WKWebView(frame: .zero, configuration: config)
        view.scrollView.isScrollEnabled = false
        view.isOpaque = false
        view.backgroundColor = .black
        view.uiDelegate = context.coordinator
        load(view)
        context.coordinator.loadedID = videoID
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.loadedID != videoID {
            context.coordinator.loadedID = videoID
            load(view)
        }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeAllScriptMessageHandlers()
        view.loadHTMLString("", baseURL: nil)
    }

    private func load(_ view: WKWebView) {
        // YouTube 要求 App 用 bundle ID 表明身分。videoID 已檢查過，只含英數、- 與 _。
        let origin = "https://" + (Bundle.main.bundleIdentifier ?? "com.demulof.oshisub").lowercased()
        view.loadHTMLString(Self.html(videoID: videoID, origin: origin), baseURL: URL(string: origin))
    }

    private static func html(videoID: String, origin: String) -> String {
        """
        <!doctype html><html lang="zh-Hant"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body,#p{margin:0;width:100%;height:100%;background:#000;border:0;overflow:hidden}</style>
        </head><body><div id="p"></div>
        <script>
        const send = (kind, value) => webkit.messageHandlers.player.postMessage({kind, value});
        let player;
        function onYouTubeIframeAPIReady() {
          player = new YT.Player('p', {
            videoId: '\(videoID)',
            // fs: 0 隱藏 YouTube 自己的全螢幕鈕，因為它會蓋掉字幕；改用 App 的全螢幕。
            playerVars: {playsinline: 1, autoplay: 1, rel: 0, fs: 0, origin: '\(origin)'},
            events: {
              onReady: () => {
                send('duration', player.getDuration() || 0);
                setInterval(() => send('time', player.getCurrentTime() || 0), 250);
              },
              onStateChange: e => {
                send('duration', player.getDuration() || 0);
                send('paused', e.data === 2 ? 1 : 0);
              },
              onError: e => send('error', e.data)
            }
          });
        }
        </script>
        <script src="https://www.youtube.com/iframe_api"></script>
        </body></html>
        """
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKUIDelegate {
        var parent: YouTubePlayerView
        var loadedID = ""
        init(_ parent: YouTubePlayerView) { self.parent = parent }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let kind = body["kind"] as? String,
                  let value = (body["value"] as? NSNumber)?.doubleValue else { return }
            switch kind {
            case "time": parent.onTime(value)
            case "duration": parent.onDuration(value)
            case "paused": parent.onPaused(value == 1)
            case "error": parent.onError(Int(value))
            default: break
            }
        }

        /// 播放器裡的「在 YouTube 觀看」等連結，交給系統開啟。
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, url.scheme == "https" { UIApplication.shared.open(url) }
            return nil
        }
    }

    /// 避免 WKWebView 與 Coordinator 互相保留而無法釋放。
    private final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: Coordinator?
        init(_ target: Coordinator) { self.target = target }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(controller, didReceive: message)
        }
    }
}
