import CoreFoundation
import Foundation

/// A narrow readback of the recorded local, synthetic maintenance rehearsal.
/// It cannot represent production recovery, RPO, rollout readiness, or a
/// new observation made by the Hub.
public enum ProjectRecoveryRehearsal {
    static let scope = "local synthetic backup restore; no live access"
    public struct Report: Equatable, Sendable {
        public let observedAt: Date
        public let recordedSteps: Int
        public let protectedWitnesses: Int
        public let cleanupReported: Bool
    }
    public enum Readback: Equatable, Sendable {
        case unavailable
        case reported(Report)
    }

    /// Match the whole configured selector/scope, never a display title, a
    /// file name, or a generic status field.
    static func accepts(_ observer: ProjectProfile.SourceObserver) -> Bool {
        guard observer.dateField == "finishedAt", observer.fields.count == 3,
              Set(observer.fields.map(\.key)) == ["scope", "status", "cleanupVerified"] else { return false }
        let values = Dictionary(uniqueKeysWithValues: observer.fields.map { ($0.key, $0.expected) })
        return values == ["scope": scope, "status": "passed", "cleanupVerified": "true"]
    }

    // These are the fixed recorded step strings of the retained format, not
    // a free-text inference of successful execution.
    static let knownSteps: Set<String> = [
        "source-checkout-verified", "synthetic-source-seeded", "migration-checksums-verified",
        "isolated-restore-verified", "write-witness-verified", "read-witness-verified"
    ]
    static let protectedKeys: Set<String> = [
        "editorial_draft", "editorial_revision", "import_ack", "feed_record", "feed_revision"
    ]

    static func interpret(_ object: [String: Any], bytes: Data, asOf: Date) -> Report? {
        guard object["scope"] as? String == scope, object["status"] as? String == "passed",
              bool(object["cleanupVerified"]) == true,
              let started = instant(object["startedAt"]), let finished = instant(object["finishedAt"]),
              started <= finished, finished <= asOf,
              let steps = object["steps"] as? [String], steps.count == knownSteps.count, Set(steps) == knownSteps,
              let protected = object["restoreProtectedBefore"] as? [String: [String: Any]], Set(protected.keys) == protectedKeys,
              protected.values.allSatisfy({ marker in
                  count(marker["count"]) != nil && (marker["sha256"] as? String).map { hex($0, count: 64) } == true
              }),
              let contract = object["schemaContract"] as? String, hex(contract, count: 64),
              let backup = object["syntheticBackup"] as? [String: Any],
              let digest = backup["sha256"] as? String, hex(digest, count: 64),
              let backupSize = count(backup["bytes"]), backupSize > 0,
              let images = object["images"] as? [String: String], images.count == 2, Set(images.values).count == 2,
              let read = probe(object["read"], contract: contract, images: images),
              let write = probe(object["write"], contract: contract, images: images), read != write else { return nil }
        guard hasDistinctJSONKeys(bytes) else { return nil }
        return Report(observedAt: finished, recordedSteps: steps.count, protectedWitnesses: protected.count, cleanupReported: true)
    }

    private static func probe(_ raw: Any?, contract: String, images: [String: String]) -> String? {
        guard let object = raw as? [String: Any], bool(object["portsPublished"]) == false,
              let health = object["health"] as? [String: Any], health["dataset"] as? String == "practice",
              health["status"] as? String == "ok", health["schemaContractSha256"] as? String == contract,
              let release = health["releaseSha"] as? String, hex(release, count: 40),
              let config = object["containerImageConfigId"] as? String, config.hasPrefix("sha256:"),
              hex(String(config.dropFirst(7)), count: 64), images[release] == config,
              let witness = object["witness"] as? [String: Any], !witness.isEmpty else { return nil }
        // Never expose or interpret the witness payload (in particular the
        // local "laterWriteRecovered" flag) as a production recovery result.
        return release
    }

    private static func bool(_ raw: Any?) -> Bool? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }
    private static func count(_ raw: Any?) -> Int64? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              let count = Int64(exactly: value.doubleValue), count >= 0 else { return nil }
        return count
    }
    private static func hex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func instant(_ raw: Any?) -> Date? {
        guard let text = raw as? String,
              text.range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,9})?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])\z"#,
                         options: .regularExpression) != nil,
              ISO8601.fastDate(String(text.prefix(19)) + "Z") != nil else { return nil }
        return ISO8601.date(text)
    }

    /// Foundation has already checked JSON syntax. Walk only its structure
    /// to reject duplicate keys (including escaped spellings) rather than
    /// letting a last-value-wins parser choose the evidence on our behalf.
    static func hasDistinctJSONKeys(_ bytes: Data) -> Bool {
        var structure = ReceiptKeyCheck(bytes)
        return structure.distinctKeys()
    }

    private struct ReceiptKeyCheck {
        let bytes: [UInt8]
        var index = 0
        var tokens = 0
        init(_ data: Data) { bytes = Array(data) }

        mutating func distinctKeys() -> Bool {
            guard value(depth: 0) else { return false }
            spaces()
            return index == bytes.count
        }
        mutating func value(depth: Int) -> Bool {
            tokens += 1
            spaces()
            guard depth <= 32, tokens <= 8_192, index < bytes.count else { return false }
            switch bytes[index] {
            case 123: // {
                index += 1
                var seen = Set<String>()
                if eat(125) { return true }
                repeat {
                    spaces()
                    guard let raw = stringRange(), raw.count <= 1_024,
                          let key = (try? JSONSerialization.jsonObject(with: Data(bytes[raw]), options: .fragmentsAllowed)) as? String,
                          seen.insert(key).inserted, eat(58), value(depth: depth + 1) else { return false }
                    if eat(125) { return true }
                } while eat(44)
                return false
            case 91: // [
                index += 1
                if eat(93) { return true }
                repeat {
                    guard value(depth: depth + 1) else { return false }
                    if eat(93) { return true }
                } while eat(44)
                return false
            case 34: return stringRange() != nil
            default:
                // A scalar token was already validated by JSONSerialization.
                let start = index
                while index < bytes.count, ![9, 10, 13, 32, 44, 93, 125].contains(bytes[index]) { index += 1 }
                return index > start
            }
        }
        mutating func stringRange() -> Range<Int>? {
            let start = index
            guard index < bytes.count, bytes[index] == 34 else { return nil }
            index += 1
            while index < bytes.count {
                let byte = bytes[index]
                index += 1
                if byte == 34 { return start..<index }
                if byte == 92 { index += 1 } // escaped delimiter
            }
            return nil
        }
        mutating func eat(_ token: UInt8) -> Bool {
            spaces()
            guard index < bytes.count, bytes[index] == token else { return false }
            index += 1
            return true
        }
        mutating func spaces() {
            while index < bytes.count, [9, 10, 13, 32].contains(bytes[index]) { index += 1 }
        }
    }
}
