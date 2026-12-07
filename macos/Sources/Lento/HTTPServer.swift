import Foundation
import Network

struct HTTPRequest: Sendable {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

final class HTTPResponder: @unchecked Sendable {
    private let connection: NWConnection
    private let lock = NSLock()
    private var started = false
    private var closed = false

    init(connection: NWConnection) {
        self.connection = connection
    }

    func respond(status: Int, contentType: String, body: Data) {
        guard claim() else { return }
        let head = Self.head(status: status, headers: [
            ("Content-Type", contentType),
            ("Content-Length", "\(body.count)")
        ])
        connection.send(content: head + body, completion: .contentProcessed { _ in })
        close()
    }

    func startStream(contentType: String) {
        guard claim() else { return }
        let head = Self.head(status: 200, headers: [
            ("Content-Type", contentType),
            ("Cache-Control", "no-cache")
        ])
        connection.send(content: head, completion: .contentProcessed { _ in })
    }

    func write(_ data: Data) {
        lock.lock()
        let open = started && !closed
        lock.unlock()
        guard open else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func close() {
        lock.lock()
        let wasClosed = closed
        closed = true
        lock.unlock()
        guard !wasClosed else { return }
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in
            connection.cancel()
        })
    }

    func sendInterim(_ status: Int) {
        lock.lock()
        let open = !started && !closed
        lock.unlock()
        guard open else { return }
        connection.send(content: Data("HTTP/1.1 \(status) \(Self.reason(status))\r\n\r\n".utf8), completion: .contentProcessed { _ in })
    }

    private func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !started, !closed else { return false }
        started = true
        return true
    }

    private static func head(status: Int, headers: [(String, String)]) -> Data {
        var lines = ["HTTP/1.1 \(status) \(reason(status))"]
        lines += headers.map { "\($0.0): \($0.1)" }
        lines.append("Connection: close")
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 100: "Continue"
        case 200: "OK"
        case 400: "Bad Request"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 411: "Length Required"
        case 413: "Payload Too Large"
        case 415: "Unsupported Media Type"
        case 431: "Request Header Fields Too Large"
        case 499: "Client Closed Request"
        case 500: "Internal Server Error"
        case 503: "Service Unavailable"
        default: "Status"
        }
    }
}

final class HTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest, HTTPResponder) async -> Void

    static let maxBodyBytes = 1 << 30

    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.lento.http")
    private let handler: Handler

    init(port: UInt16, handler: @escaping Handler, onState: @escaping @Sendable (NWListener.State) -> Void) throws {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            throw LentoError(message: "端口无效")
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpointPort)
        listener = try NWListener(using: parameters)
        self.handler = handler
        listener.stateUpdateHandler = onState
        listener.newConnectionHandler = { [queue, handler] connection in
            HTTPConnection(connection: connection, queue: queue, handler: handler).start()
        }
    }

    func start() {
        listener.start(queue: queue)
    }

    func stop() {
        listener.stateUpdateHandler = nil
        listener.newConnectionHandler = nil
        listener.cancel()
    }
}

private final class HTTPConnection: @unchecked Sendable {
    private enum Parse {
        case needMore
        case request(HTTPRequest)
        case reject(Int, String)
    }

    private struct Head {
        let method: String
        let path: String
        let headers: [String: String]
        let bodyStart: Int
        let contentLength: Int?
        let chunked: Bool

        func header(_ name: String) -> String? {
            headers[name]
        }
    }

    private static let maxHeadBytes = 64 * 1024
    private static let separator = Data("\r\n\r\n".utf8)
    private static let lineBreak = Data("\r\n".utf8)

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let handler: HTTPServer.Handler
    private let responder: HTTPResponder
    private var buffer = Data()
    private var head: Head?
    private var task: Task<Void, Never>?

    init(connection: NWConnection, queue: DispatchQueue, handler: @escaping HTTPServer.Handler) {
        self.connection = connection
        self.queue = queue
        self.handler = handler
        responder = HTTPResponder(connection: connection)
    }

    func start() {
        connection.stateUpdateHandler = { [self] state in
            switch state {
            case .failed, .cancelled:
                task?.cancel()
                connection.stateUpdateHandler = nil
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, isComplete, error in
            if let data {
                buffer.append(data)
            }
            if error != nil {
                connection.cancel()
                return
            }
            switch parse() {
            case .needMore:
                if isComplete {
                    connection.cancel()
                } else {
                    receive()
                }
            case let .reject(status, message):
                LocalAPIError(status: status, message: message).send(to: responder)
            case let .request(request):
                buffer = Data()
                task = Task { [handler, responder] in
                    await handler(request, responder)
                }
                watchForDisconnect()
            }
        }
    }

    private func watchForDisconnect() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            if error != nil || (isComplete && (data?.isEmpty ?? true)) {
                task?.cancel()
                return
            }
            watchForDisconnect()
        }
    }

    private func parse() -> Parse {
        if head == nil {
            guard let range = buffer.range(of: Self.separator) else {
                return buffer.count > Self.maxHeadBytes ? .reject(431, "Request headers are too large.") : .needMore
            }
            switch parseHead(Data(buffer[buffer.startIndex..<range.lowerBound]), bodyStart: range.upperBound - buffer.startIndex) {
            case let .success(parsed):
                head = parsed
                if let length = parsed.contentLength, length > HTTPServer.maxBodyBytes {
                    return .reject(413, "The request body is larger than 1 GB.")
                }
                if parsed.header("expect")?.lowercased() == "100-continue" {
                    responder.sendInterim(100)
                }
            case let .failure(rejection):
                return .reject(rejection.status, rejection.message)
            }
        }
        guard let head else { return .needMore }
        let available = buffer.count - head.bodyStart
        if available > HTTPServer.maxBodyBytes + 64 * 1024 {
            return .reject(413, "The request body is larger than 1 GB.")
        }
        let body: Data
        if head.chunked {
            switch Self.decodeChunked(buffer, from: buffer.startIndex + head.bodyStart) {
            case .none:
                return .needMore
            case .some(.none):
                return .reject(400, "The chunked request body is malformed.")
            case let .some(.some(decoded)):
                body = decoded
            }
        } else {
            let length = head.contentLength ?? 0
            guard available >= length else { return .needMore }
            let start = buffer.startIndex + head.bodyStart
            body = Data(buffer[start..<(start + length)])
        }
        return .request(HTTPRequest(method: head.method, path: head.path, headers: head.headers, body: body))
    }

    private func parseHead(_ data: Data, bodyStart: Int) -> Result<Head, LocalAPIError> {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return .failure(LocalAPIError(status: 400, message: "The request headers are not readable."))
        }
        var lines = text.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else {
            return .failure(LocalAPIError(status: 400, message: "The request line is malformed."))
        }
        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else {
                return .failure(LocalAPIError(status: 400, message: "A request header is malformed."))
            }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { "\($0), \(value)" } ?? value
        }
        let chunked = headers["transfer-encoding"]?.lowercased().contains("chunked") == true
        var contentLength: Int?
        if !chunked, let raw = headers["content-length"] {
            guard let length = Int(raw), length >= 0 else {
                return .failure(LocalAPIError(status: 400, message: "Content-Length is invalid."))
            }
            contentLength = length
        }
        let target = String(requestLine[1])
        let path = String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        return .success(Head(
            method: String(requestLine[0]).uppercased(),
            path: path,
            headers: headers,
            bodyStart: bodyStart,
            contentLength: contentLength,
            chunked: chunked
        ))
    }

    private static func decodeChunked(_ data: Data, from start: Int) -> Data?? {
        var body = Data()
        var cursor = start
        while true {
            guard let lineEnd = data.range(of: lineBreak, in: cursor..<data.endIndex) else { return .none }
            let sizeField = String(decoding: data[cursor..<lineEnd.lowerBound], as: UTF8.self)
                .split(separator: ";", maxSplits: 1).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard let size = Int(sizeField, radix: 16), size >= 0 else { return .some(.none) }
            cursor = lineEnd.upperBound
            if size == 0 {
                if data.count - (cursor - data.startIndex) >= 2, data[cursor..<(cursor + 2)] == lineBreak {
                    return .some(body)
                }
                return data.range(of: separator, in: (cursor - 2)..<data.endIndex) == nil ? .none : .some(body)
            }
            guard data.endIndex - cursor >= size + 2 else { return .none }
            body.append(data[cursor..<(cursor + size)])
            cursor += size
            guard data[cursor..<(cursor + 2)] == lineBreak else { return .some(.none) }
            cursor += 2
            if body.count > HTTPServer.maxBodyBytes { return .some(.none) }
        }
    }
}
