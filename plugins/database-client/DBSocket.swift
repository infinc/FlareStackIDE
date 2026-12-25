import CryptoKit
import Foundation
import Security

enum DBFailure: Error, Equatable, LocalizedError {
    case unreachable(String)
    case tlsRefused
    case untrusted(reason: String, fingerprint: String)
    case certificateChanged(fingerprint: String)
    case tls(String)
    case authentication(String)
    case unsupported(String)
    case malformed(String)
    case server(code: String, message: String)
    case timeout(String)
    case cancelled
    case closed
    case uncertain
    case local(String)

    var errorDescription: String? {
        switch self {
        case .unreachable(let text): return "サーバーに接続できませんでした: \(text)"
        case .tlsRefused: return "サーバーが TLS に対応していないため、パスワードを送る前に接続を止めました"
        case .untrusted(let reason, _): return "サーバーの証明書を確認できないため、接続を止めました: \(reason)"
        case .certificateChanged: return "サーバーの証明書が、登録したものから変わっています。接続を止めました"
        case .tls(let text): return "TLS で接続できませんでした: \(text)"
        case .authentication(let text): return "認証に失敗しました: \(text)"
        case .unsupported(let text): return text
        case .malformed(let text): return "サーバーから不正なデータが届いたため、切断しました: \(text)"
        case .server(let code, let message): return "\(message)（\(code)）"
        case .timeout(let stage): return "時間切れです: \(stage)"
        case .cancelled: return "取り消しました"
        case .closed: return "サーバーとの接続が切れました"
        case .uncertain: return "確定の途中で接続が切れました。反映されたかどうかは不明です。接続し直して、内容を確かめてください"
        case .local(let text): return text
        }
    }

    var fatal: Bool {
        switch self {
        case .server, .local: return false
        default: return true
        }
    }
}

struct DBTrust: Equatable {
    var authority: String?
    var pin: String?

    static func fingerprint(_ certificate: SecCertificate) -> String {
        SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    static func certificates(at path: String) throws -> [SecCertificate] {
        let data = try Data(contentsOf: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        if let one = SecCertificateCreateWithData(nil, data as CFData) { return [one] }
        let found = String(decoding: data, as: UTF8.self).components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst().compactMap { part -> SecCertificate? in
            let body = part.components(separatedBy: "-----END CERTIFICATE-----")[0].filter { !$0.isWhitespace }
            return Data(base64Encoded: body).flatMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        }
        guard !found.isEmpty else { throw DBFailure.local("CA ファイルに証明書がありません: \((path as NSString).lastPathComponent)") }
        return found
    }

    func judge(_ trust: SecTrust, host: String) -> DBFailure? {
        guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { return .tls("証明書がありません") }
        let mark = Self.fingerprint(leaf)
        if let pin { return pin == mark ? nil : .certificateChanged(fingerprint: mark) }
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
        if let authority, !authority.isEmpty {
            do {
                SecTrustSetAnchorCertificates(trust, try Self.certificates(at: authority) as CFArray)
                SecTrustSetAnchorCertificatesOnly(trust, true)
            } catch { return error as? DBFailure ?? .local(error.localizedDescription) }
        }
        var error: CFError?
        if SecTrustEvaluateWithError(trust, &error) { return nil }
        return .untrusted(reason: error.map { CFErrorCopyDescription($0) as String } ?? "", fingerprint: mark)
    }
}

protocol DBTransport: AnyObject {
    var secured: Bool { get }
    func write(_ bytes: [UInt8]) throws
    func read(max: Int) throws -> [UInt8]
    func startTLS() throws
    func fail(_ reason: DBFailure)
}

private final class DBBox<T> { var value: Result<T, Error>? }

final class DBSocket: NSObject, DBTransport, URLSessionStreamDelegate {
    private let host: String
    private let trust: DBTrust
    private let lock = NSLock()
    private var session: URLSession!
    private var task: URLSessionStreamTask!
    private var reason: DBFailure?
    private var waiting: [DispatchSemaphore] = []
    private var verified = false
    private var connected = false
    var onConnect: (() -> Void)?

    init(host: String, port: Int, trust: DBTrust) {
        self.host = host
        self.trust = trust
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        task = session.streamTask(withHostName: host, port: port)
        task.resume()
    }

    var secured: Bool { lock.withLock { verified } }

    func fail(_ reason: DBFailure) {
        let waiters = lock.withLock { () -> [DispatchSemaphore] in
            if self.reason == nil { self.reason = reason }
            defer { waiting = [] }
            return waiting
        }
        task.cancel()
        session.invalidateAndCancel()
        waiters.forEach { $0.signal() }
    }

    private func wait<T>(_ start: (@escaping (Result<T, Error>) -> Void) -> Void) throws -> T {
        let box = DBBox<T>(), done = DispatchSemaphore(value: 0)
        try lock.withLock {
            if let reason { throw reason }
            waiting.append(done)
        }
        start { [lock] result in
            lock.withLock { box.value = result }
            done.signal()
        }
        done.wait()
        let (value, reason) = lock.withLock { () -> (Result<T, Error>?, DBFailure?) in
            waiting.removeAll { $0 === done }
            return (box.value, self.reason)
        }
        if let reason { throw reason }
        do { return try value!.get() } catch {
            let failure = translate(error)
            fail(failure)
            throw failure
        }
    }

    private func translate(_ error: Error) -> DBFailure {
        if let failure = error as? DBFailure { return failure }
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return connected ? .closed : .unreachable(error.localizedDescription) }
        switch error.code {
        case NSURLErrorNetworkConnectionLost where connected: return .closed
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRequired, NSURLErrorClientCertificateRejected:
            return .tls(error.localizedDescription)
        default: return .unreachable(error.localizedDescription)
        }
    }

    func write(_ bytes: [UInt8]) throws {
        try wait { (done: @escaping (Result<Void, Error>) -> Void) in
            task.write(Data(bytes), timeout: 0) { error in done(error.map { .failure($0) } ?? .success(())) }
        }
    }

    func read(max: Int) throws -> [UInt8] {
        let data = try wait { (done: @escaping (Result<Data, Error>) -> Void) in
            task.readData(ofMinLength: 1, maxLength: max, timeout: 0) { data, _, error in
                if let data, !data.isEmpty { done(.success(data)) } else { done(.failure(error ?? DBFailure.closed)) }
            }
        }
        connected = true
        onConnect?()
        onConnect = nil
        return [UInt8](data)
    }

    func startTLS() throws {
        if let reason = lock.withLock({ reason }) { throw reason }
        task.startSecureConnection()
    }

    private func judge(_ challenge: URLAuthenticationChallenge, _ answer: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodClientCertificate { return answer(.performDefaultHandling, nil) }
        guard let server = challenge.protectionSpace.serverTrust else { return answer(.cancelAuthenticationChallenge, nil) }
        if let failure = trust.judge(server, host: host) {
            answer(.cancelAuthenticationChallenge, nil)
            return fail(failure)
        }
        lock.withLock { verified = true }
        answer(.useCredential, URLCredential(trust: server))
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) { judge(challenge, completionHandler) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) { judge(challenge, completionHandler) }
}
