import AVFoundation

/// 把擷取到的聲音轉成指定格式，並量測音量。只在擷取佇列上使用。
final class AudioPipe: @unchecked Sendable {
    private let target: AVAudioFormat
    private let onOutput: @Sendable (AVAudioPCMBuffer) -> Void
    private let onLevel: @Sendable (Float) -> Void
    private var converter: AVAudioConverter?
    private var lastReport = Date.distantPast
    private var peak: Float = 0

    init(target: AVAudioFormat, onLevel: @escaping @Sendable (Float) -> Void,
         onOutput: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        self.target = target
        self.onOutput = onOutput
        self.onLevel = onLevel
    }

    func push(_ buffer: AVAudioPCMBuffer) {
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
            converter?.primeMethod = .none
            // 預設只取左聲道，要混合左右聲道才不會漏掉偏一邊的聲音。
            converter?.downmix = true
        }
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, out.frameLength > 0 else { return }
        report(out)
        onOutput(out)
    }

    private func report(_ buffer: AVAudioPCMBuffer) {
        let count = Int(buffer.frameLength)
        if let samples = buffer.floatChannelData?[0] {
            for i in stride(from: 0, to: count, by: 4) { peak = max(peak, abs(samples[i])) }
        } else if let samples = buffer.int16ChannelData?[0] {
            for i in stride(from: 0, to: count, by: 4) { peak = max(peak, abs(Float(samples[i])) / 32768) }
        }
        guard Date().timeIntervalSince(lastReport) > 0.2 else { return }
        lastReport = Date()
        onLevel(peak)
        peak = 0
    }
}

/// 擷取只啟動一次，辨識方式可以中途更換，不必再請使用者同意一次。
final class AudioRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var pipe: AudioPipe?

    func use(_ pipe: AudioPipe?) {
        lock.lock()
        defer { lock.unlock() }
        self.pipe = pipe
    }

    func push(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let current = pipe
        lock.unlock()
        current?.push(buffer)
    }
}

/// 把 16 位元聲音切成固定大小的段落。只在擷取佇列上使用。
final class PCMChunker: @unchecked Sendable {
    private let size: Int
    private var pending = Data()
    private let onChunk: @Sendable (Data) -> Void

    init(size: Int, onChunk: @escaping @Sendable (Data) -> Void) {
        self.size = size
        self.onChunk = onChunk
    }

    func push(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.int16ChannelData?[0] else { return }
        pending.append(Data(bytes: samples, count: Int(buffer.frameLength) * 2))
        while pending.count >= size {
            onChunk(Data(pending.prefix(size)))
            pending = Data(pending.dropFirst(size))
        }
    }
}
