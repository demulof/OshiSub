import AVFoundation
import Observation
import Speech
import Translation

/// 即時翻譯流程。聲音來源相同，可用 Gemini 直接翻譯語音，或在手機上辨識後翻譯。
@MainActor @Observable
final class LiveTranslator {
    enum Phase: Equatable {
        case idle, preparing(String), listening, failed(String)
    }

    private(set) var phase = Phase.idle
    private(set) var lines: [SubtitleLine] = []
    /// 還在說、尚未確定的日文。
    private(set) var partial = ""
    /// 正在說的內容的暫時翻譯，說完後會換成正式翻譯。
    private(set) var partialTarget = ""
    private(set) var level: Float = 0
    /// 有收到資料但全是靜音，代表系統沒有把播放器的聲音交給 App。
    private(set) var isSilent = false
    private(set) var notice: String?

    @ObservationIgnored private let capture = SystemAudioCapture()
    @ObservationIgnored private let router = AudioRouter()
    @ObservationIgnored private var voice: GeminiLiveClient?
    @ObservationIgnored private var voiceInput: AsyncStream<Data>.Continuation?
    @ObservationIgnored private var assembler = TranscriptAssembler()
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var input: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var queue = TranslationQueue()
    @ObservationIgnored private var wake: AsyncStream<Void>.Continuation?
    @ObservationIgnored private var settle: Task<Void, Never>?
    @ObservationIgnored private var isFinalizing = false
    @ObservationIgnored private var sentence = SentenceBuilder()
    @ObservationIgnored private var volatile = ""
    @ObservationIgnored private var refining = 0
    /// 已換成 Gemini 譯文的句子，內建翻譯晚到時不可蓋掉。
    @ObservationIgnored private var refined: Set<UUID> = []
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

    func start(store: AppStore, channel: String, title: String) async {
        guard !isRunning else { return }
        run += 1
        let current = run
        notice = nil
        partial = ""
        partialTarget = ""
        isSilent = false
        phase = .preparing("準備中")
        do {
            if store.engine == .voice {
                try startVoice(store: store, channel: channel, title: title)
            } else {
                try await startOnDevice(store: store, current: current)
            }
            guard run == current else { return }

            capture.onStop = { [weak self] message in
                Task { await self?.fail(message ?? "聲音擷取已停止") }
            }
            phase = .preparing("請在系統畫面同意擷取")
            let router = router
            try await capture.start(scope: store.scope) { router.push($0) }
            guard run == current else {
                await capture.stop()
                return
            }
            lastSound = Date()
            phase = .listening
        } catch is CancellationError {
            if run == current { await stop() }
        } catch {
            if run == current { await fail(error.localizedDescription) }
        }
    }

    // MARK: Gemini 語音：直接聽聲音翻譯

    private func startVoice(store: AppStore, channel: String, title: String) throws {
        let key = store.gemini.apiKey
        guard !key.isEmpty else { throw ServiceError(message: "使用 Gemini 語音前，請先到設定填入 Gemini 金鑰") }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1,
                                         interleaved: true) else {
            throw ServiceError(message: "找不到可用的聲音格式")
        }
        // 最多暫存 2 秒，網路變慢時捨棄舊聲音，不讓字幕越來越晚。
        let (chunks, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(20))
        voiceInput = continuation
        let chunker = PCMChunker(size: 3200) { continuation.yield($0) }
        router.use(AudioPipe(target: format, onLevel: levelHandler) { chunker.push($0) })

        assembler = TranscriptAssembler()
        let client = GeminiLiveClient(
            apiKey: key,
            instruction: LiveProtocol.instruction(channel: channel, title: title, glossary: store.glossary))
        voice = client
        client.onEvent = { [weak self] in self?.receive($0) }
        client.onGiveUp = { [weak self] message in
            Task { await self?.fallBack(store: store, reason: message) }
        }
        client.start(chunks: chunks)
    }

    private func receive(_ event: LiveProtocol.Event) {
        if !event.source.isEmpty || !event.target.isEmpty {
            assembler.add(source: event.source, target: event.target)
            while let sentence = assembler.take(force: false) { append(sentence) }
            // 停頓 2.5 秒才收尾，避免最後半句一直掛著。
            settle?.cancel()
            settle = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
                self?.flushVoice()
            }
        }
        // 一輪結束不代表句子說完，沒有句尾標點就繼續接下去。
        if event.turnEnded, SentenceBuilder.isComplete(assembler.target) { flushVoice() }
        partial = assembler.source
        partialTarget = assembler.target
    }

    private func flushVoice() {
        if let sentence = assembler.take(force: true) { append(sentence) }
        partial = assembler.source
        partialTarget = assembler.target
    }

    private func append(_ sentence: TranscriptAssembler.Sentence) {
        let now = Date().timeIntervalSince1970
        add(SubtitleLine(start: now, end: now, source: sentence.source, target: sentence.target))
    }

    /// Gemini 語音連不上時改用手機內建功能，字幕不中斷。
    private func fallBack(store: AppStore, reason: String) async {
        guard isRunning else { return }
        let current = run
        stopVoice()
        partial = ""
        partialTarget = ""
        do {
            try await startOnDevice(store: store, current: current)
            guard run == current else { return }
            phase = .listening
            notice = "Gemini 語音無法使用，已改用手機內建翻譯（\(reason)）"
        } catch { if run == current { await fail(error.localizedDescription) } }
    }

    private func stopVoice() {
        voice?.stop()
        voice = nil
        voiceInput?.finish()
        voiceInput = nil
        router.use(nil)
        assembler = TranscriptAssembler()
        settle?.cancel()
        settle = nil
    }

    // MARK: 手機內建：先辨識成日文，再翻譯

    private func startOnDevice(store: AppStore, current: Int) async throws {
        phase = .preparing("檢查日文辨識功能")
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ja-JP")) else {
            throw ServiceError(message: "這支 iPhone 不支援日文即時辨識")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            // 少了 fastResults，第一個字就要等 4 秒以上。
                                            reportingOptions: [.volatileResults, .fastResults],
                                            attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            phase = .preparing("下載日文辨識資料，第一次需要幾分鐘")
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw ServiceError(message: "找不到可用的聲音格式")
        }
        let analyzer = SpeechAnalyzer(
            modules: [transcriber],
            options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        phase = .preparing("載入日文辨識資料")
        try await analyzer.prepareToAnalyze(in: format)
        guard run == current else { return }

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
        router.use(AudioPipe(target: format, onLevel: levelHandler) {
            continuation.yield(AnalyzerInput(buffer: $0))
        })
    }

    private var levelHandler: @Sendable (Float) -> Void {
        { [weak self] value in Task { @MainActor in self?.updateLevel(value) } }
    }

    private func add(_ line: SubtitleLine) {
        lines.append(line)
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
    }

    func stop() async {
        run += 1
        phase = .idle
        partial = ""
        partialTarget = ""
        level = 0
        isSilent = false
        stopVoice()
        input?.finish()
        input = nil
        wake?.finish()
        wake = nil
        queue = TranslationQueue()
        sentence = SentenceBuilder()
        volatile = ""
        isFinalizing = false
        refining = 0
        refined = []
        tasks.forEach { $0.cancel() }
        tasks = []
        let old = analyzer
        analyzer = nil
        await capture.stop()
        await old?.cancelAndFinishNow()
    }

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
        if isFinal {
            volatile = ""
            if let sentence = sentence.add(text) { commit(sentence) }
        } else {
            guard text != volatile else { return }
            volatile = text
        }
        showOpenSentence()
        scheduleCommit()
    }

    /// 顯示還沒說完的整句：已確定的前半段，加上正在辨識的後半段。
    private func showOpenSentence() {
        partial = sentence.held + volatile
        if partial.isEmpty { partialTarget = "" }
        queue.setPartial(partial)
        wake?.yield()
    }

    private func commit(_ text: String) {
        let now = Date().timeIntervalSince1970
        // 先沿用暫時翻譯，避免整句確定的瞬間中文消失。
        let line = SubtitleLine(start: now, end: now, source: text, target: partialTarget)
        partialTarget = ""
        add(line)
        queue.add(line.id)
        wake?.yield()
    }

    /// 2.5 秒沒有新內容才當作說完。中途的短暫停頓不斷句，避免一句話被切碎。
    /// 用文字而不是音量判斷，因為遊戲實況一直有背景音樂。
    private func scheduleCommit() {
        settle?.cancel()
        guard !partial.isEmpty else { return }
        settle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.finishSentence()
        }
    }

    private func finishSentence() {
        guard !volatile.isEmpty else {
            if let sentence = sentence.flush() { commit(sentence) }
            showOpenSentence()
            return
        }
        // 後半段還沒確定，先請系統確定；結果送回來後會再次計時收尾。
        guard !isFinalizing, let analyzer else { return }
        isFinalizing = true
        // 獨立執行，不受後續新文字取消，否則會中斷整個辨識。
        Task { [weak self] in
            try? await analyzer.finalize(through: nil)
            self?.isFinalizing = false
        }
    }

    private func startTranslating(store: AppStore) {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        wake = continuation
        tasks.append(Task { [weak self] in
            let session = TranslationSession(installedSource: Self.source, target: Self.target,
                                             preferredStrategy: .lowLatency)
            for await _ in stream {
                while let job = self?.nextJob() {
                    guard !Task.isCancelled else { return }
                    await self?.perform(job, session: session, store: store)
                }
            }
        })
    }

    private func nextJob() -> TranslationQueue.Job? { queue.next() }

    /// 一律先用手機內建翻譯，立刻有中文可看。
    private func perform(_ job: TranslationQueue.Job, session: TranslationSession, store: AppStore) async {
        let source: String
        switch job {
        case .partial(let text): source = text
        case .line(let id):
            guard let line = lines.first(where: { $0.id == id }) else { return }
            source = line.source
            if store.engine == .gemini { refine(line, store: store) }
        }
        do {
            let result = try await session.translate(Glossary.apply(store.glossary, to: source)).targetText
            switch job {
            case .partial(let text):
                // 翻譯期間可能已經說完，只在還是同一段話時更新。
                if !partial.isEmpty, partial.hasPrefix(text.prefix(3)) { partialTarget = result }
            case .line(let id):
                if !refined.contains(id) { setTarget(result, for: id) }
            }
        } catch {
            if !Task.isCancelled { notice = "翻譯失敗，請確認已下載日文與繁體中文語言資料" }
        }
    }

    /// Gemini 在背景重翻，完成後取代內建翻譯。同時最多 3 句，忙不過來就保留內建翻譯。
    private func refine(_ line: SubtitleLine, store: AppStore) {
        guard refining < 3 else { return }
        refining += 1
        let current = run
        let index = lines.firstIndex { $0.id == line.id } ?? lines.count
        let context = lines[..<index].suffix(4).map(\.source)
        let client = store.gemini, glossary = store.glossary
        Task { [weak self] in
            do {
                let result = try await client.translate(line.source, context: context, glossary: glossary)
                guard let self, self.run == current else { return }
                self.refining -= 1
                self.notice = nil
                self.refined.insert(line.id)
                self.setTarget(result, for: line.id)
            } catch {
                guard let self, self.run == current else { return }
                self.refining -= 1
                self.notice = "Gemini 暫時不能用，目前顯示手機內建翻譯（\(error.localizedDescription)）"
            }
        }
    }

    private func setTarget(_ text: String, for id: UUID) {
        if let index = lines.firstIndex(where: { $0.id == id }) { lines[index].target = text }
    }
}
