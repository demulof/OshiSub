import Foundation

/// 同時檢查多個頻道。
///
/// 注意：子工作不可以回傳 (String, …) 這類 tuple。Swift 6.4 最佳化編譯會弄壞結果並閃退
/// （swiftlang/swift#93208），所以子工作不回傳值，結果一律寫進 Work。
enum ChannelScanner {
    struct Result: Sendable {
        var ids: [String] = []
        /// 沒有直播分頁的頻道。
        var missing: [String] = []
    }

    private final class Work: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: ArraySlice<String>
        private var result = Result()
        private var error: Error?

        init(_ channels: [String]) { waiting = channels[...] }

        func next() -> String? {
            lock.lock()
            defer { lock.unlock() }
            return error == nil ? waiting.popFirst() : nil
        }
        func finish(_ channel: String, _ found: [String]?) {
            lock.lock()
            defer { lock.unlock() }
            if let found { result.ids += found } else { result.missing.append(channel) }
        }
        func fail(_ new: Error) {
            lock.lock()
            defer { lock.unlock() }
            if error == nil { error = new }
        }
        func outcome() throws -> Result {
            lock.lock()
            defer { lock.unlock() }
            if let error { throw error }
            return result
        }
    }

    /// fetch 回傳 nil 代表頻道沒有直播分頁。任何一個頻道出錯就停止，並丟出錯誤。
    static func scan(_ channels: [String], workers: Int = 8,
                     fetch: @escaping @Sendable (String) async throws -> [String]?) async throws -> Result {
        let work = Work(channels)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<workers {
                group.addTask { await run(work, fetch: fetch) }
            }
            await group.waitForAll()
        }
        try Task.checkCancellation()
        return try work.outcome()
    }

    private static func run(_ work: Work, fetch: @Sendable (String) async throws -> [String]?) async {
        while !Task.isCancelled, let channel = work.next() {
            do {
                let found = try await fetch(channel)
                work.finish(channel, found)
            } catch {
                work.fail(error)
            }
        }
    }
}
