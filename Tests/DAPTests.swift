import Foundation
import Network

private func spin(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return done()
}

private func framed(_ seq: Int) -> Data { ContentLengthPipe.frame(["seq": seq, "type": "event", "event": "e\(seq)", "body": ["text": "日本語"]])! }

private final class TestServer {
    let listener: NWListener
    let port: UInt16
    var connections: [NWConnection] = []
    var received = Data()
    let queue = DispatchQueue(label: "test-server")

    init?(greeting: Data?, echo: Bool) {
        guard let port = DAPSocket.freePort(), let listener = try? NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!) else { return nil }
        self.port = port
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.connections.append(connection)
            connection.start(queue: self.queue)
            if let greeting { connection.send(content: greeting, completion: .contentProcessed { _ in }) }
            self.read(connection, echo: echo)
        }
        listener.start(queue: queue)
    }

    private func read(_ connection: NWConnection, echo: Bool) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, _ in
            guard let self else { return }
            if let data {
                self.received.append(data)
                if echo {
                    var copy = self.received
                    for message in ContentLengthPipe.parse(&copy) {
                        let reply = ContentLengthPipe.frame(["seq": 99, "type": "response", "request_seq": message["seq"] ?? 0, "success": true])!
                        connection.send(content: reply, completion: .contentProcessed { _ in })
                    }
                    self.received = copy
                }
            }
            if !complete { self.read(connection, echo: echo) }
        }
    }

    func closeAll() { queue.async { self.connections.forEach { $0.cancel() } } }
    func stop() { listener.cancel(); closeAll() }
}

func dapTests() {
    suite("DAP: Content-Length") {
        let one = framed(1)
        let separator = one.range(of: Data("\r\n\r\n".utf8))!.lowerBound
        for cut in [5, separator - one.startIndex + 2, one.count - 3] {
            var buffer = Data(one.prefix(cut))
            check(ContentLengthPipe.parse(&buffer).count, 0, "途中まで（\(cut) バイト）では出さない")
            buffer.append(one.dropFirst(cut))
            let messages = ContentLengthPipe.parse(&buffer)
            check(messages.count, 1, "残りが届くと1件（\(cut) で分割）")
            check((messages.first?["body"] as? [String: Any])?["text"] as? String, "日本語", "本文の UTF-8")
            check(buffer.isEmpty, "使い切る")
        }

        let fourth = framed(4)
        var buffer = framed(1) + framed(2) + framed(3) + fourth.prefix(10)
        check(ContentLengthPipe.parse(&buffer).map { $0["seq"] as? Int ?? 0 }, [1, 2, 3], "1回の受信の3件を順に出す")
        check(buffer.count, 10, "途中の4件目は残す")
        buffer.append(fourth.dropFirst(10))
        check(ContentLengthPipe.parse(&buffer).count, 1, "4件目も出る")

        var bad = Data("X-Other: 1\r\n\r\n".utf8) + framed(5)
        check(ContentLengthPipe.parse(&bad).map { $0["seq"] as? Int ?? 0 }, [5], "Content-Length のないヘッダーは捨てて次へ")
        var wrong = Data("Content-Length: abc\r\n\r\n".utf8) + framed(6)
        check(ContentLengthPipe.parse(&wrong).map { $0["seq"] as? Int ?? 0 }, [6], "数でない長さは捨てて次へ")
    }

    suite("DAP: TCP") {
        guard let server = TestServer(greeting: framed(7), echo: true) else { return check(false, "テスト用のサーバーを作れません") }
        defer { server.stop() }
        let socket = DAPSocket(port: server.port, connectTimeout: 3, retryInterval: 0.05)
        var messages: [[String: Any]] = []
        var exited: Int32?
        socket.onMessage = { messages.append($0) }
        socket.onExit = { exited = $0 }
        check(socket.start([], directory: nil), "接続を始める")
        socket.send(["seq": 1, "type": "request", "command": "initialize"])
        check(spin(3) { messages.count >= 2 }, "接続直後のメッセージと、接続前に送った要求への応答を受け取る")
        check(messages.first?["seq"] as? Int, 7, "接続直後に相手から来たもの")
        check(messages.last?["request_seq"] as? Int, 1, "ready 前に送った要求も届いている")
        check(socket.isRunning, "接続中")

        server.closeAll()
        check(spin(3) { exited != nil }, "相手が切ると終わる")
        check(!socket.isRunning, "切断後は動いていない")
    }

    suite("DAP: 接続失敗とタイムアウト") {
        guard let port = DAPSocket.freePort() else { return check(false, "空きポートがありません") }
        let socket = DAPSocket(port: port, connectTimeout: 0.4, retryInterval: 0.05)
        var exited: Int32?
        var output = ""
        socket.onExit = { exited = $0 }
        socket.onOutput = { output += $0 }
        _ = socket.start([], directory: nil)
        check(spin(3) { exited != nil }, "誰も待っていないポートは諦める")
        check(exited, -1, "失敗の終了コード")
        check(output.contains("127.0.0.1:\(port)"), "理由を出す")

        let pending = DAPPending()
        var result: (Bool, String?)?
        pending.register(1, timeout: 0.2) { success, _, message in result = (success, message) }
        check(spin(2) { result != nil }, "応答がなければタイムアウト")
        check(result?.0, false)
        check(pending.isEmpty, "タイムアウトした要求は残らない")

        var answered = 0
        pending.register(2, timeout: 0.2) { success, _, _ in if success { answered += 1 } else { answered += 100 } }
        pending.resolve(2, success: true, body: [:], message: nil)
        _ = spin(0.4) { false }
        check(answered, 1, "応答した要求はタイムアウトしない")
    }
}
