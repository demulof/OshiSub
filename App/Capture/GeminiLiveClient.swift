import Foundation

/// 與 Gemini Live Translate 的連線。斷線或到達時間上限時自動重連。
@MainActor
final class GeminiLiveClient {
    var onEvent: ((LiveProtocol.Event) -> Void)?
    /// 重試多次仍失敗，例如金鑰錯誤或用量用完。
    var onGiveUp: ((String) -> Void)?

    private let apiKey: String
    private let instruction: String
    private var socket: URLSessionWebSocketTask?
    private var isReady = false
    private var tasks: [Task<Void, Never>] = []

    init(apiKey: String, instruction: String) {
        self.apiKey = apiKey
        self.instruction = instruction
    }

    /// chunks 每段是 100 毫秒的 16kHz 單聲道聲音。
    func start(chunks: AsyncStream<Data>) {
        tasks.append(Task { [weak self] in await self?.keepConnected() })
        tasks.append(Task { [weak self] in
            for await chunk in chunks {
                guard let self, !Task.isCancelled else { return }
                // 重連期間的聲音直接略過，不累積延遲。
                guard self.isReady, let socket = self.socket else { continue }
                try? await socket.send(.string(LiveProtocol.audio(chunk)))
            }
        })
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        isReady = false
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
    }

    private func keepConnected() async {
        var failures = 0
        while !Task.isCancelled {
            let message = await runSession()
            if Task.isCancelled { return }
            failures = message.wasReady ? 1 : failures + 1
            if failures >= 4 {
                onGiveUp?(message.text)
                return
            }
            // 正常工作過的連線馬上重連，連不上的逐次拉長間隔。
            if !message.wasReady { try? await Task.sleep(for: .seconds(failures * 2)) }
        }
    }

    private func runSession() async -> (wasReady: Bool, text: String) {
        guard let url = LiveProtocol.url(apiKey: apiKey) else { return (false, "連線網址錯誤") }
        let socket = URLSession.shared.webSocketTask(with: url)
        socket.maximumMessageSize = 8 * 1024 * 1024
        self.socket = socket
        var wasReady = false
        defer {
            isReady = false
            socket.cancel(with: .normalClosure, reason: nil)
        }
        socket.resume()
        do {
            try await socket.send(.string(LiveProtocol.setup(instruction: instruction)))
            while !Task.isCancelled {
                let event = await Self.decode(try await socket.receive())
                if event.isReady {
                    isReady = true
                    wasReady = true
                }
                onEvent?(event)
                if event.goAway { return (wasReady, "連線時間已到") }
            }
            return (wasReady, "")
        } catch {
            let reason = socket.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
            return (wasReady, reason.isEmpty ? error.localizedDescription : reason)
        }
    }

    /// 訊息含語音資料，體積較大，放在背景解析。
    private nonisolated static func decode(_ message: URLSessionWebSocketTask.Message) async -> LiveProtocol.Event {
        switch message {
        case .data(let data): LiveProtocol.parse(data)
        case .string(let text): LiveProtocol.parse(Data(text.utf8))
        @unknown default: LiveProtocol.Event()
        }
    }
}
