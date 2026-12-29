#if os(Linux)
import Foundation
import FoundationNetworking
// 只給 Linux 上的測試編譯用，iPhone 版用系統內建的方法。
extension URLSession {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        throw URLError(.notConnectedToInternet)
    }
}
#endif
