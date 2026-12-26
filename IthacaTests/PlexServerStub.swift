import Foundation
@testable import Ithaca

/// A signed-in `PlexService` connected to one fake server that answers from a
/// closure instead of the network, and logs what was asked.
@MainActor
struct PlexServerStub {
    typealias Handler = @Sendable (URL) -> String?

    let service: PlexService
    let serverID: String
    private let host: String

    /// `handler` returns the JSON body for a URL, or nil for a 404.
    init(handler: @escaping Handler) throws {
        let id = UUID().uuidString.lowercased()
        serverID = id
        host = "\(id).invalid"
        StubProtocol.register(handler, for: host)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        service = PlexService(sessionConfiguration: configuration)
        service.primaryAccountToken = "account-token"
        service.activeAccountToken = "account-token"
        service.activeHomeUser = nil
        service.primaryProfileID = "profile"
        service.homeBootstrapCompleted = true

        let server = try JSONDecoder().decode(PlexServer.self, from: Data(#"""
            {"name":"Stub","clientIdentifier":"\#(id)","provides":"server","owned":true,"presence":true,"connections":[]}
            """#.utf8))
        service.pool.adopt(
            server: server,
            baseURL: URL(string: "https://\(host)")!,
            token: "server-token",
            connection: nil
        )
    }

    func requests(to path: String) -> [URL] {
        StubProtocol.requests(to: host).filter { $0.path == path }
    }

    /// Waits for a request sent from a background task.
    func receives(_ path: String) async -> Bool {
        for _ in 0..<100 {
            if !requests(to: path).isEmpty { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
}

private final class StubProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: PlexServerStub.Handler] = [:]
    nonisolated(unsafe) private static var log: [URL] = []

    static func register(_ handler: @escaping PlexServerStub.Handler, for host: String) {
        lock.withLock { handlers[host] = handler }
    }

    static func requests(to host: String) -> [URL] {
        lock.withLock { log.filter { $0.host == host } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let handler = Self.lock.withLock {
            Self.log.append(url)
            return url.host.flatMap { Self.handlers[$0] }
        }
        let body = handler?(url)
        let response = HTTPURLResponse(
            url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
