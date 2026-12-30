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
    @State private var isFullScreen = false
    @State private var isPaused = false
    @State private var languageRequest: TranslationSession.Configuration?

    private var video: Video { item.video }
    private var title: String { video.title == "貼上的影片" ? "" : video.title }
    private var overlaysCaption: Bool { store.placement == .overlay }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width > proxy.size.height
            let size = playerSize(proxy.size, wide)
            // 直向與橫向共用同一個 VStack，轉向時播放器不會重新載入。
            VStack(spacing: 0) {
                player.frame(width: size.width, height: size.height)
                Group { if wide { if !overlaysCaption { captionStrip } } else { panel } }
                    .frame(maxWidth: .infinity, maxHeight: wide && overlaysCaption ? 0 : .infinity)
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) {
                if wide && overlaysCaption { floatingCaption(maxWidth: size.width * 0.8) }
            }
            .overlay(alignment: .topTrailing) {
                // 放在播放器右側的空白處。
                if wide {
                    sideControls.frame(width: max(44, (proxy.size.width - size.width) / 2))
                }
            }
            .onChange(of: wide, initial: true) { isFullScreen = wide }
        }
        .ignoresSafeArea(.container, edges: isFullScreen ? .all : [])
        .background(isFullScreen ? Color.black : Theme.paper)
        .toolbar(isFullScreen ? .hidden : .visible, for: .navigationBar)
        .statusBarHidden(isFullScreen)
        .persistentSystemOverlays(isFullScreen ? .hidden : .automatic)
        .navigationTitle(store.channelName(for: video))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .translationTask(languageRequest) { session in
            // 第一次使用時，系統會詢問是否下載日文與繁中語言資料。
            do {
                try await session.prepareTranslation()
                await translator.start(store: store, glossary: store.activeGlossary(for: video), channel: store.channelName(for: video), title: title)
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
            // 兩側各留 52 點放按鈕，下方留給字幕。
            let width = min(size.width - 104, (size.height - (overlaysCaption ? 0 : captionHeight)) * ratio)
            return CGSize(width: width, height: width / ratio)
        }
        let height = min(size.width / ratio, size.height * 0.58)
        return CGSize(width: item.isShorts ? height * ratio : size.width, height: height)
    }

    private var player: some View {
        YouTubePlayerView(videoID: video.id, onTime: { time = $0 }, onDuration: { duration = $0 },
                          onPaused: { isPaused = $0 }, onError: { code in
            playerError = [101, 150].contains(code) ? "這支影片不開放在其他 App 播放" : "影片無法播放（代碼 \(code)）"
        })
    }

    // MARK: 全螢幕

    /// 橫向空間有限，中文字幕最大 24，固定保留兩行。
    private var captionSize: Double { min(store.fontSize, 24) }
    private var captionHeight: Double { captionSize * 2.7 + 8 }

    private var caption: String {
        if translator.isRunning || !translator.lines.isEmpty {
            if !translator.partialTarget.isEmpty { return Caption.tail(translator.partialTarget, limit: 40) }
            // 停止說話 6 秒後收起字幕，不讓舊句子一直留在畫面上。
            guard let line = translator.lines.last(where: { !$0.target.isEmpty }),
                  Date().timeIntervalSince1970 - line.end < 6 else { return "" }
            return Caption.tail(line.target, limit: 40)
        }
        return timeline?.line(at: time)?.target ?? ""
    }

    private var captionStrip: some View {
        Text(caption)
            .font(.system(size: captionSize, weight: .semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .truncationMode(.head)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 24)
    }

    /// 比照 YouTube 字幕：灰底半透明、白字。不攔截觸控，暫停時收起，播放器的按鈕都能正常使用。
    @ViewBuilder
    private func floatingCaption(maxWidth: Double) -> some View {
        if !caption.isEmpty, !isPaused {
            Text(caption)
                .font(.system(size: captionSize))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.head)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color(white: 0.12).opacity(0.72), in: RoundedRectangle(cornerRadius: 4))
                .frame(maxWidth: maxWidth)
                .padding(.bottom, 28)
                .allowsHitTesting(false)
        }
    }

    private var sideControls: some View {
        VStack(spacing: 12) {
            Button { rotate(.portrait) } label: {
                Image(systemName: "arrow.down.right.and.arrow.up.left").frame(width: 44, height: 44)
            }
            .accessibilityLabel("離開全螢幕")
            Button { toggleLive() } label: {
                Image(systemName: translator.isRunning ? "captions.bubble.fill" : "captions.bubble")
                    .foregroundStyle(translator.isRunning ? Theme.live : .white)
                    .frame(width: 44, height: 44)
            }
            .disabled(isMaking)
            .accessibilityLabel(translator.isRunning ? "停止翻譯" : "即時翻譯")
        }
        .font(.title3)
        .foregroundStyle(.white)
        .padding(.top, 20)
    }

    /// 即使 iPhone 開了直向鎖定，也能用按鈕切換。
    private func rotate(_ orientation: UIInterfaceOrientationMask) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: orientation)) { _ in }
    }

    private func toggleLive() {
        if translator.isRunning { Task { await translator.stop() } } else { beginLive() }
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
            Button(translator.isRunning ? "停止翻譯" : "即時翻譯", action: toggleLive)
            .buttonStyle(.borderedProminent)
            .disabled(isMaking)

            if canMakeSubtitles {
                Button(isMaking ? "產生中" : "產生整支字幕") { makeSubtitles() }
                    .buttonStyle(.bordered)
                    .disabled(isMaking || translator.isRunning)
            }
            Spacer(minLength: 0)
            if translator.phase == .listening { LevelMeter(level: translator.level) }
            Button { rotate(.landscapeRight) } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 28, height: 28)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("全螢幕加字幕")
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
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(translator.lines) { line in
                            pastLine(line, isLatest: line.id == translator.lines.last?.id)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(16)
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: translator.lines) { proxy.scrollTo("end", anchor: .bottom) }
            }
            Rectangle().fill(Theme.rule).frame(height: 1)
            openSentence
        }
    }

    /// 已說完的句子。大小固定，之後只會更新譯文。
    private func pastLine(_ line: SubtitleLine, isLatest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(line.target.isEmpty ? "…" : line.target)
                .font(.system(size: store.fontSize * 0.8, weight: .semibold))
                .foregroundStyle(isLatest ? Theme.ink : Theme.faded)
            if store.showSource { Text(line.source).font(.footnote).foregroundStyle(Theme.faded) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }

    /// 正在說的句子。固定保留三行中文、兩行日文的高度，內容更新時畫面不會上下跳動。
    private var openSentence: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(translator.partialTarget)
                .font(.system(size: store.fontSize, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(3, reservesSpace: true)
                .minimumScaleFactor(0.7)
            if store.showSource {
                Text(translator.partial)
                    .font(.footnote)
                    .foregroundStyle(Theme.faded)
                    .lineLimit(2, reservesSpace: true)
                    .truncationMode(.head)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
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
            Text(title.isEmpty ? "按「即時翻譯」開始" : title)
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
                let lines = try await store.gemini.subtitles(videoID: video.id, glossary: store.activeGlossary(for: video))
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
