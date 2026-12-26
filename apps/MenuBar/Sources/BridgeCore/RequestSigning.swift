import CryptoKit
import Foundation

/// Proves a client holds the bridge token without sending it. While the Hub is
/// closed any local program can listen on its port; a signature it captures is
/// good only for that one request, for a short time.
public enum RequestSigning {
    static let scheme = "Bridge-HMAC "
    static let lifetime: TimeInterval = 60

    public static func authorization(token: String, method: String, target: String, body: Data,
                                     now: Date = Date(), nonce: String = UUID().uuidString) -> String {
        let time = String(Int(now.timeIntervalSince1970))
        return scheme + [time, nonce, code(token, [method.uppercased(), target, time, nonce, digest(body)])].joined(separator: ".")
    }

    /// Claude Code sends hook headers itself and can't sign, so hooks carry a
    /// token of their own that the server accepts for hook events and nothing else.
    public static func hookToken(_ token: String) -> String { code(token, ["claude-hooks"]) }

    private static func code(_ token: String, _ parts: [String]) -> String {
        let message = Data((["bridge/1"] + parts).joined(separator: "\n").utf8)
        return HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: Data(token.utf8)))
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Server side. Remembers signatures until they expire, so none works twice.
    final class Verifier: @unchecked Sendable {
        private let lock = NSLock()
        private var used: [String: Date] = [:]

        func accepts(_ header: String, token: String, request: HTTPRequest, now: Date = Date()) -> Bool {
            guard header.hasPrefix(scheme), header.utf8.count < 256 else { return false }
            let parts = header.dropFirst(scheme.count).split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, let time = TimeInterval(parts[0]),
                  abs(now.timeIntervalSince1970 - time) <= lifetime else { return false }
            let expected = code(token, [request.method.uppercased(), request.target, parts[0], parts[1], digest(request.body)])
            guard constantTimeEqual(parts[2], expected) else { return false }
            lock.lock(); defer { lock.unlock() }
            used = used.filter { $0.value > now }
            return used.updateValue(now.addingTimeInterval(2 * lifetime), forKey: parts[2]) == nil
        }
    }
}

func constantTimeEqual(_ left: String, _ right: String) -> Bool {
    let a = Array(left.utf8)
    let b = Array(right.utf8)
    var difference = UInt(a.count ^ b.count)
    let count = max(a.count, b.count)
    for index in 0 ..< count {
        let x = index < a.count ? a[index] : 0
        let y = index < b.count ? b[index] : 0
        difference |= UInt(x ^ y)
    }
    return difference == 0
}
