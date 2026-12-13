import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct CrawlError: LocalizedError, Sendable {
    let status: Int
    let message: String
    var errorDescription: String? { message }
    var transient: Bool { status == 0 || status == 408 || status == 429 || status >= 500 }
}

actor Backend {
    let base: URL
    let key: String
    private var session: Session?
    private var refreshing: Task<Session, Error>?
    private let http: URLSession

    init(base: URL, publishableKey: String) {
        self.base = base
        key = publishableKey
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 18
        configuration.urlCache = nil
        http = URLSession(configuration: configuration)
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { reader in
            let box = try reader.singleValueContainer()
            let raw = try box.decode(String.self)
            guard let value = CrawlDate.decode(raw) else {
                throw DecodingError.dataCorruptedError(in: box, debugDescription: "Invalid timestamp")
            }
            return value
        }
        return decoder
    }

    func restore(_ restored: Session?) { session = restored }
    func currentSession() -> Session? { session }
    func signOut() {
        refreshing?.cancel()
        refreshing = nil
        session = nil
    }

    func requestCode(email: String, create: Bool) async throws {
        _ = try await request(path: "auth/v1/otp", body: ["email": .string(email), "create_user": .bool(create)])
    }
    func signIn(email: String, password: String) async throws -> Session {
        let data = try await request(path: "auth/v1/token", query: [.init(name: "grant_type", value: "password")],
                                     body: ["email": .string(email), "password": .string(password)])
        let value = try Self.decoder().decode(Session.self, from: data)
        session = value
        return value
    }
    func verify(email: String, code: String) async throws -> Session {
        let input = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if let link = URLComponents(string: input), link.scheme == "https", link.host == base.host,
           link.path == "/auth/v1/verify",
           let hash = link.queryItems?.first(where: { $0.name == "token" })?.value, !hash.isEmpty,
           let type = link.queryItems?.first(where: { $0.name == "type" })?.value,
           ["signup", "magiclink", "email"].contains(type) {
            let data = try await request(path: "auth/v1/verify", body: ["token_hash": .string(hash), "type": .string(type)])
            let value = try Self.decoder().decode(Session.self, from: data)
            guard value.user.email?.lowercased() == email.lowercased() else {
                throw CrawlError(status: 400, message: "Use the email link sent to the address you entered.")
            }
            session = value
            return value
        }
        guard (6...10).contains(input.count), input.allSatisfy({ $0.isNumber }) else {
            throw CrawlError(status: 400, message: "Enter your code or paste the original sign-in link from your email.")
        }
        let data = try await request(path: "auth/v1/verify",
                                     body: ["email": .string(email), "token": .string(input), "type": .string("email")])
        let value = try Self.decoder().decode(Session.self, from: data)
        session = value
        return value
    }
    func consumeLink(_ hash: String, type: String) async throws -> Session {
        let data = try await request(path: "auth/v1/verify", body: ["token_hash": .string(hash), "type": .string(type)])
        let value = try Self.decoder().decode(Session.self, from: data)
        session = value
        return value
    }
    private func token() async throws -> String {
        guard let session else { throw CrawlError(status: 401, message: "Sign in to the crawl.") }
        if !session.needsRefresh { return session.accessToken }
        if let existing = refreshing { return try await existing.value.accessToken }
        let task = Task { [self] in
            let bytes = try await request(path: "auth/v1/token", query: [.init(name: "grant_type", value: "refresh_token")],
                                          body: ["refresh_token": .string(session.refreshToken)])
            return try Self.decoder().decode(Session.self, from: bytes)
        }
        refreshing = task
        defer { refreshing = nil }
        let updated = try await task.value
        try Task.checkCancellation()
        guard self.session?.user.id == updated.user.id else { throw CancellationError() }
        self.session = updated
        return updated.accessToken
    }

    func call<T: Decodable & Sendable>(_ op: String, slug: String, body: Payload = [:],
                                        endpoint: String = "crawl_event") async throws -> T {
        let access = try await token()
        let payload = body.merging(["slug": .string(slug)]) { _, new in new }
        let args: Payload = endpoint == "claim_crawl_organiser" ? ["body": .object(payload)]
            : ["op": .string(op), "body": .object(payload)]
        let data = try await request(path: "rest/v1/rpc/\(endpoint)", body: args, bearer: access)
        if let failed = try? Self.decoder().decode(ActionResult.self, from: data), let error = failed.error {
            throw CrawlError(status: 400, message: error)
        }
        return try Self.decoder().decode(T.self, from: data)
    }

    func deleteAccount() async throws {
        let access = try await token()
        _ = try await request(path: "functions/v1/xmas-delete-account", body: [:], bearer: access)
    }

    func upload(bucket: String, year: String, id: String = "", data: Data) async throws {
        let access = try await token()
        _ = try await request(path: "functions/v1/xmas-upload", query: [
            .init(name: "bucket", value: bucket), .init(name: "year", value: year), .init(name: "id", value: id)
        ], bytes: data, bearer: access, headers: ["Content-Type":"image/jpeg"])
    }
    func deletePhoto(path: String) async throws {
        let access = try await token()
        _ = try await request(path: "storage/v1/object/crawl-photos", method: "DELETE",
                              body: ["prefixes": .array([.string(path)])], bearer: access)
    }

    func media(bucket: String, path: String) async throws -> Data {
        let access = try await token()
        return try await request(path: "storage/v1/object/authenticated/\(bucket)/\(path)", method: "GET", bearer: access)
    }

    private func request(path: String, method: String = "POST", query: [URLQueryItem] = [],
                         body: Payload? = nil, bytes: Data? = nil, bearer: String? = nil,
                         headers: [String:String] = [:]) async throws -> Data {
        var url = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { url?.queryItems = query }
        guard let target = url?.url else { throw CrawlError(status: 400, message: "The server address is invalid.") }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "apikey")
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let bytes { request.httpBody = bytes }
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        do {
            let (data, result) = try await http.data(for: request)
            let status = (result as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                struct ResponseError: Decodable {
                    let message: String?
                    let msg: String?
                    let errorDescription: String?
                }
                let problem = try? Self.decoder().decode(ResponseError.self, from: data)
                throw CrawlError(status: status, message: problem?.message ?? problem?.msg ?? problem?.errorDescription ?? "Couldn’t reach the crawl.")
            }
            return data
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw CrawlError(status: 0, message: "Connection unavailable. Try again when you’re online.")
        }
    }

    func events(crawlId: String) async throws -> AsyncStream<Void> {
        let access = try await token()
        var url = URLComponents(url: base, resolvingAgainstBaseURL: false)
        url?.scheme = "wss"
        url?.path = "/realtime/v1/websocket"
        url?.queryItems = [.init(name: "apikey", value: key), .init(name: "vsn", value: "1.0.0")]
        guard let target = url?.url else { throw CrawlError(status: 400, message: "Realtime unavailable.") }
        let socket = http.webSocketTask(with: target)
        let topic = "realtime:xmas:\(crawlId)"
        return AsyncStream { stream in
            socket.resume()
            let listening = Task {
                defer { stream.finish() }
                do {
                    let filter: JSON = .object(["event": .string("*"), "schema": .string("public"),
                        "table": .string("event_changes"), "filter": .string("crawl_id=eq.\(crawlId)")])
                    let config: JSON = .object(["postgres_changes": .array([filter])])
                    let join = try Self.socketMessage(topic: topic, event: "phx_join", ref: "1",
                        payload: ["config": config, "access_token": .string(access)])
                    try await socket.send(.string(join))
                    while !Task.isCancelled {
                        let message = try await socket.receive()
                        guard case .string(let raw) = message,
                              let body = try? JSONDecoder().decode([String: JSON].self, from: Data(raw.utf8)),
                              case .string(let event) = body["event"] else { continue }
                        if event == "postgres_changes" { stream.yield(()) }
                        if event == "phx_error" || event == "phx_close" { break }
                    }
                } catch { }
            }
            let heartbeats = Task {
                var reference = 2
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .seconds(25))
                        let message = try Self.socketMessage(topic: "phoenix", event: "heartbeat", ref: String(reference))
                        try await socket.send(.string(message))
                        reference += 1
                    } catch { break }
                }
            }
            stream.onTermination = { _ in
                listening.cancel()
                heartbeats.cancel()
                socket.cancel(with: .goingAway, reason: nil)
            }
        }
    }
    private static func socketMessage(topic: String, event: String, ref: String, payload: Payload = [:]) throws -> String {
        let data = try JSONEncoder().encode(["topic": .string(topic), "event": .string(event), "ref": .string(ref), "payload": .object(payload)] as Payload)
        return String(decoding: data, as: UTF8.self)
    }
}
