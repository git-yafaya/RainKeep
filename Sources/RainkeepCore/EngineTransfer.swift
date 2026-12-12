// 通过 URLSession 委托接收数据块，将任务取消传递给网络请求。
import Foundation

// 探测和传输各自沿用上一跳的请求。跨源后即使再跳回原站，也不补回已移除的浏览器凭据。
class EngineRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private var request: URLRequest

    init(_ request: URLRequest) {
        self.request = request
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest next: URLRequest) async -> URLRequest? {
        guard let source = request.url, let target = next.url, Naming.isWebURL(target), target.host?.isEmpty == false else { return nil }
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        let from = source.scheme?.lowercased(), to = target.scheme?.lowercased()
        let sameEndpoint = from == to && port(source) == port(target)
        // 仅放行同主机默认端口的 HTTPS 升级，降级和自定义端口跳转仍移除凭据。
        let upgrade = from == "http" && port(source) == 80 && to == "https" && port(target) == 443
        if source.host?.lowercased() != target.host?.lowercased() || !(sameEndpoint || upgrade) {
            request.httpShouldHandleCookies = false
            // macOS 上给 allHTTPHeaderFields 赋值会合并旧值，必须逐项删除。
            for (field, _) in request.allHTTPHeaderFields ?? [:] {
                switch field.lowercased() {
                case "user-agent", "accept-encoding", "range", "if-range": continue
                default: request.setValue(nil, forHTTPHeaderField: field)
                }
            }
        }
        request.url = target
        return request
    }
}

// 每个请求独占一个委托，同一任务的回调按响应、数据、完成的顺序交付。
final class EngineTransfer: EngineRedirect, URLSessionDataDelegate, @unchecked Sendable {
    typealias Check = @Sendable (URLResponse) throws -> Void
    typealias Receive = @Sendable (Data) throws -> Bool

    private let check: Check
    private let receive: Receive
    private let completion: CheckedContinuation<Void, any Error>
    private var failure: (any Error)?
    private var reachedSplitBoundary = false

    private init(_ request: URLRequest, check: @escaping Check, receive: @escaping Receive,
                 completion: CheckedContinuation<Void, any Error>) {
        self.check = check
        self.receive = receive
        self.completion = completion
        super.init(request)
    }

    static func run(_ request: URLRequest, session: URLSession, check: @escaping Check,
                    receive: @escaping Receive) async throws {
        try Task.checkCancellation()
        let task = session.dataTask(with: request)
        let lock = NSLock()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    task.delegate = EngineTransfer(request, check: check, receive: receive, completion: continuation)
                    task.resume()
                    if Task.isCancelled { task.cancel() }
                }
            }
        } onCancel: {
            // 启动前取消由上面的检查处理，避免错过任务的完成回调。
            lock.withLock { if task.delegate is EngineTransfer { task.cancel() } }
        }
        try Task.checkCancellation()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        do {
            try check(response)
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil, !reachedSplitBoundary else { return }
        do {
            reachedSplitBoundary = try receive(data)
            if reachedSplitBoundary { dataTask.cancel() }
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if reachedSplitBoundary, (error as? URLError)?.code == .cancelled { completion.resume() }
        else if let error = failure ?? error { completion.resume(throwing: error) }
        else { completion.resume() }
    }
}
