import AVFoundation
import Observation
import Speech
import Translation

/// 即時翻譯流程：系統聲音 → 日文辨識（手機上）→ 繁中翻譯。
@MainActor @Observable
final class LiveTranslator {
    enum Phase: Equatable {
        case idle, preparing(String), listening, failed(String)
    }

    private(set) var phase = Phase.idle
    private(set) var lines: [SubtitleLine] = []
    /// 還在說、尚未確定的日文。
    private(set) var partial = ""
    private(set) var level: Float = 0
    /// 有收到資料但全是靜音，代表系統沒有把播放器的聲音交給 App。
    private(set) var isSilent = false
    private(set) var notice: String?

    @ObservationIgnored private let capture = SystemAudioCapture()
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var input: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var sentences: AsyncStream<UUID>.Continuation?
    @ObservationIgnored private var lastSound = Date()
    @ObservationIgnored private var run = 0

    var isRunning: Bool {
        switch phase {
        case .preparing, .listening: true
        case .idle, .failed: false
        }
    }

    static let source = Locale.Language(identifier: "ja")
    static let target = Locale.Language(identifier: "zh-Hant")

    func start(store: AppStore) async {
        guard !isRunning else { return }
        run += 1
        let current = run
        notice = nil
        partial = ""
        isSilent = false
        phase = .preparing("檢查日文辨識功能")
        do {
            guard SpeechTranscriber.isAvailable,
                  let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ja-JP")) else {
                throw ServiceError(message: "這支 iPhone 不支援日文即時辨識")
            }
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                                reportingOptions: [.volatileResults], attributeOptions: [])
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                phase = .preparing("下載日文辨識資料，第一次需要幾分鐘")
                try await request.downloadAndInstall()
            }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                throw ServiceError(message: "找不到可用的聲音格式")
            }
            guard run == current else { return }

            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(400))
            self.analyzer = analyzer
            input = continuation
            startTranslating(store: store)
            tasks.append(Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        self?.receive(String(result.text.characters), isFinal: result.isFinal)
                    }
                } catch {
                    if !Task.isCancelled { await self?.fail(error.localizedDescription) }
                }
            })
            try await analyzer.start(inputSequence: stream)

            let pipe = AudioPipe(target: format, continuation: continuation) { [weak self] value in
                Task { @MainActor in self?.updateLevel(value) }
            }
            capture.onStop = { [weak self] message in
                Task { await self?.fail(message ?? "聲音擷取已停止") }
            }
            phase = .preparing("請在系統畫面同意擷取")
            try await capture.start(scope: store.scope) { pipe.push($0) }
            guard run == current else {
                await capture.stop()
                return
            }
            lastSound = Date()
            phase = .listening
        } catch is CancellationError {
            await stop()
        } catch {
            await fail(error.localizedDescription)
        }
    }

    func stop() async {
        run += 1
        phase = .idle
        partial = ""
        level = 0
        isSilent = false
        input?.finish()
        input = nil
        sentences?.finish()
        sentences = nil
        tasks.forEach { $0.cancel() }
        tasks = []
        let old = analyzer
        analyzer = nil
        await capture.stop()
        await old?.cancelAndFinishNow()
    }

    func clear() { lines = [] }

    private func fail(_ message: String) async {
        await stop()
        phase = .failed(message)
    }

    private func updateLevel(_ value: Float) {
        level = value
        if value > 0.0005 { lastSound = Date() }
        isSilent = Date().timeIntervalSince(lastSound) > 8
    }

    private func receive(_ text: String, isFinal: Bool) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isFinal else {
            partial = text
            return
        }
        partial = ""
        guard !text.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        let line = SubtitleLine(start: now, end: now, source: text, target: "")
        lines.append(line)
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
        sentences?.yield(line.id)
    }

    /// 依序翻譯。來不及時只保留最新 4 句，讓字幕不會越落後越多。
    private func startTranslating(store: AppStore) {
        let (stream, continuation) = AsyncStream<UUID>.makeStream(bufferingPolicy: .bufferingNewest(4))
        sentences = continuation
        tasks.append(Task { [weak self] in
            let session = TranslationSession(installedSource: Self.source, target: Self.target)
            for await id in stream {
                guard let self, !Task.isCancelled else { return }
                await self.translate(id, session: session, store: store)
            }
        })
    }

    private func translate(_ id: UUID, session: TranslationSession, store: AppStore) async {
        guard let line = lines.first(where: { $0.id == id }) else { return }
        var result: String?
        if store.engine == .gemini {
            do {
                let context = lines.suffix(4).map(\.source).filter { $0 != line.source }
                result = try await store.gemini.translate(line.source, context: context, glossary: store.glossary)
                notice = nil
            } catch {
                notice = "Gemini 暫時不能用，已改用手機內建翻譯（\(error.localizedDescription)）"
            }
        }
        if result == nil {
            do {
                result = try await session.translate(Glossary.apply(store.glossary, to: line.source)).targetText
            } catch {
                notice = "翻譯失敗，請確認已下載日文與繁體中文語言資料"
            }
        }
        if let result, let index = lines.firstIndex(where: { $0.id == id }) { lines[index].target = result }
    }
}
