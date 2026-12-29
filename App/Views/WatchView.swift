import SwiftUI
import Translation

struct WatchView: View {
    let item: WatchItem
    @Environment(AppStore.self) private var store
    @State private var translator = LiveTranslator()
    @State private var time = 0.0
    @State private var duration = 0.0
    @State private var playerError: String?
    @State private var timeline: SubtitleTimeline?
    @State private var isMaking = false
    @State private var makeError: String?
    @State private var makeTask: Task<Void, Never>?
    @State private var languageRequest: TranslationSession.Configuration?

    private var video: Video { item.video }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width > proxy.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                player.frame(width: playerSize(proxy.size, wide).width, height: playerSize(proxy.size, wide).height)
                panel.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.paper)
        .navigationTitle(store.channelName(for: video))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .translationTask(languageRequest) { session in
            // 第一次使用時，系統會詢問是否下載日文與繁中語言資料。
            do {
                try await session.prepareTranslation()
                await translator.start(store: store)
            } catch { makeError = "需要先下載翻譯語言資料才能開始" }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if let saved = store.cachedSubtitles(video.id) { timeline = SubtitleTimeline(saved) }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            makeTask?.cancel()
            Task { await translator.stop() }
        }
    }

    private func playerSize(_ size: CGSize, _ wide: Bool) -> CGSize {
        let ratio = item.isShorts ? 9.0 / 16 : 16.0 / 9
        if wide {
            let width = min(size.width * 0.66, size.height * ratio)
            return CGSize(width: width, height: width / ratio)
        }
        let height = min(size.width / ratio, size.height * 0.58)
        return CGSize(width: item.isShorts ? height * ratio : size.width, height: height)
    }

    private var player: some View {
        YouTubePlayerView(videoID: video.id, onTime: { time = $0 }, onDuration: { duration = $0 }, onError: { code in
            playerError = [101, 150].contains(code) ? "這支影片不開放在其他 App 播放" : "影片無法播放（代碼 \(code)）"
        })
    }

    // MARK: 字幕區

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Theme.ink).frame(height: 2)
            VStack(alignment: .leading, spacing: 12) {
                if let playerError {
                    Text(playerError).foregroundStyle(Theme.live)
                    if let url = URL(string: "https://www.youtube.com/watch?v=\(video.id)") {
                        Link("在 YouTube 開啟", destination: url)
                    }
                }
                controls
                messages
            }
            .padding(16)
            Rectangle().fill(Theme.rule).frame(height: 1)
            if translator.isRunning || !translator.lines.isEmpty { liveSubtitles } else { videoSubtitle }
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button(translator.isRunning ? "停止翻譯" : "即時翻譯") {
                if translator.isRunning { Task { await translator.stop() } } else { beginLive() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isMaking)

            if canMakeSubtitles {
                Button(isMaking ? "產生中" : "產生整支字幕") { makeSubtitles() }
                    .buttonStyle(.bordered)
                    .disabled(isMaking || translator.isRunning)
            }
            Spacer(minLength: 0)
            if translator.phase == .listening { LevelMeter(level: translator.level) }
        }
        .controlSize(.large)
    }

    /// 直播沒有完整影片可以分析，只能用即時翻譯。
    private var canMakeSubtitles: Bool {
        !video.isLive && !video.isUpcoming && timeline == nil
            && !store.geminiKey.isEmpty && duration > 0 && duration <= GeminiClient.maxVideoMinutes * 60
    }

    @ViewBuilder
    private var messages: some View {
        switch translator.phase {
        case .preparing(let text): Text(text).font(.footnote).foregroundStyle(Theme.faded)
        case .failed(let text): Text(text).font(.footnote).foregroundStyle(Theme.live)
        case .idle, .listening: EmptyView()
        }
        if translator.phase == .listening, translator.isSilent {
            Text("收不到聲音。請確認影片正在播放；如果有在播放，到「設定」換另一種擷取範圍再試。")
                .font(.footnote).foregroundStyle(Theme.live)
        }
        if let notice = translator.notice { Text(notice).font(.footnote).foregroundStyle(Theme.faded) }
        if isMaking { Text("正在分析整支影片，可能需要幾分鐘。請留在這個畫面。").font(.footnote).foregroundStyle(Theme.faded) }
        if let makeError { Text(makeError).font(.footnote).foregroundStyle(Theme.live) }
    }

    private var liveSubtitles: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(translator.lines) { line in
                        subtitle(line, isLatest: translator.partial.isEmpty && line.id == translator.lines.last?.id)
                    }
                    if !translator.partial.isEmpty {
                        subtitle(SubtitleLine(start: 0, end: 0, source: translator.partial,
                                              target: translator.partialTarget), isLatest: true)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(16)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: translator.lines) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: translator.partial) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: translator.partialTarget) { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    @ViewBuilder
    private var videoSubtitle: some View {
        if let timeline {
            VStack {
                if let line = timeline.line(at: time) { subtitle(line, isLatest: true) }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        } else {
            Text(video.title == "貼上的影片" ? "按「即時翻譯」開始" : video.title)
                .font(.system(.headline, design: .serif)).foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(16)
        }
    }

    private func subtitle(_ line: SubtitleLine, isLatest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !line.target.isEmpty {
                Text(line.target)
                    .font(.system(size: isLatest ? store.fontSize : store.fontSize * 0.75, weight: .semibold))
                    .foregroundStyle(isLatest ? Theme.ink : Theme.faded)
            }
            // 譯文還沒出來前先顯示日文，避免空白。
            if store.showSource || line.target.isEmpty {
                Text(line.source).font(.callout).foregroundStyle(Theme.faded)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }

    // MARK: 動作

    private func beginLive() {
        makeError = nil
        if languageRequest == nil {
            languageRequest = .init(source: LiveTranslator.source, target: LiveTranslator.target,
                                    preferredStrategy: .lowLatency)
        } else {
            languageRequest?.invalidate()
        }
    }

    private func makeSubtitles() {
        isMaking = true
        makeError = nil
        makeTask = Task {
            defer { isMaking = false }
            do {
                let lines = try await store.gemini.subtitles(videoID: video.id, glossary: store.glossary)
                store.cache(lines, for: video.id)
                timeline = SubtitleTimeline(lines)
            } catch {
                if !Task.isCancelled { makeError = error.localizedDescription }
            }
        }
    }
}

struct LevelMeter: View {
    let level: Float
    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(0..<5, id: \.self) { index in
                Rectangle()
                    .fill(level > Float(index) * 0.12 + 0.002 ? Theme.live : Theme.rule)
                    .frame(width: 4, height: 8 + CGFloat(index) * 4)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(level > 0.002 ? "有收到聲音" : "沒有收到聲音")
    }
}
