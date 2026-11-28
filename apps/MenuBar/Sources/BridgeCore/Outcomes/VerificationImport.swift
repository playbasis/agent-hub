import Foundation

/// The one way a check result enters the ledger: a structured file you choose,
/// read strictly. Nothing is run, nothing is guessed, and a file that is not in
/// the documented shape is refused with the reason rather than repaired.
public enum VerificationImport {
    public static let schema = "verification-result/1"
    public static let maximumBytes = 64 * 1_024

    public struct Failure: LocalizedError, Equatable {
        public var message: String
        public var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    private struct Document: Decodable {
        struct Check: Decodable { var name: String; var identity: String }
        struct Criterion: Decodable { var version: Int; var digest: String }
        var schema: String
        var targetID: String
        var check: Check
        var artifact: String
        var environment: String
        var criterion: Criterion
        var result: String
        var assertionsExecuted: Int?
        var exitCode: Int?
        var ranAt: Date

        enum CodingKeys: String, CodingKey {
            case schema, check, artifact, environment, criterion, result
            case targetID = "target_id", assertionsExecuted = "assertions_executed", exitCode = "exit_code", ranAt = "ran_at"
        }
    }

    private static let allowedKeys: [String: Set<String>] = [
        "": ["schema", "target_id", "check", "artifact", "environment", "criterion", "result", "assertions_executed", "exit_code", "ran_at"],
        "check": ["name", "identity"],
        "criterion": ["version", "digest"],
    ]

    /// Builds the receipt a file describes, bound to `targetID`, without saving it.
    /// What the file says it ran is kept as stated; whether that matches the target is
    /// decided later by the judge, so a result for another build is recorded and shown
    /// as such rather than dropped.
    public static func receipt(from data: Data, claimID: String, targetID: String, inputName: String, sourcePath: String?,
                               importer: String, now: Date = Date()) throws -> VerificationReceipt {
        guard data.count <= maximumBytes else { throw Failure("The result file is larger than \(maximumBytes / 1_024) KB, so it isn't a structured check result.") }
        guard let object = try? JSONSerialization.jsonObject(with: data), let top = object as? [String: Any] else {
            throw Failure("The result file isn't a JSON object.")
        }
        for (path, allowed) in allowedKeys {
            let found: [String: Any]? = path.isEmpty ? top : (top[path] as? [String: Any])
            guard let section = found else { continue }
            if let extra = section.keys.filter({ !allowed.contains($0) }).sorted().first {
                throw Failure("The result file has a field this version doesn't read (\(path.isEmpty ? extra : path + "." + extra)); it was not imported.")
            }
        }
        let document: Document
        do { document = try BridgeJSON.decoder.decode(Document.self, from: data) } catch {
            throw Failure("The result file is missing a required field or has one of the wrong type: \(describe(error))")
        }
        guard document.schema == schema else { throw Failure("The result file's schema is \(document.schema); this reads \(schema).") }
        // The file names the target it was produced for; it is never re-bound to whichever target is selected.
        guard VerificationTarget.isScopeID(document.targetID) else {
            throw Failure("The result file's target_id is missing or malformed. Copy the target details from the claim and have the check write them into the result.")
        }
        guard document.targetID == targetID else {
            throw Failure("This result was produced for target \(document.targetID), but the target in force for this claim is \(targetID), so it wasn't imported. It may belong to another claim or to a build you've since moved away from; set that target again, or run the check against this one.")
        }
        guard let result = VerificationReceipt.Result(rawValue: document.result) else {
            throw Failure("The result has to be “passed” or “failed”, not “\(document.result.prefix(40))”.")
        }
        guard VerificationFormat.isPlausible(document.ranAt) else { throw Failure("The finish time is outside the supported range.") }
        if let count = document.assertionsExecuted, count < 0 || count > 100_000_000 { throw Failure("The assertion count is out of range.") }
        let subject = VerificationSubject(criterionVersion: document.criterion.version, criterionDigest: document.criterion.digest,
                                          artifact: document.artifact, environment: document.environment,
                                          check: VerificationCheck(name: document.check.name, identity: document.check.identity))
        guard VerificationFormat.isArtifact(document.artifact) else {
            throw Failure("The build has to be written as kind:value, such as commit:a1b2c3d or tree:sha256:…, not a word like “latest”.")
        }
        guard VerificationFormat.isEnvironment(document.environment) else { throw Failure("The environment is missing or a placeholder.") }
        guard subject.check.isWellFormed else { throw Failure("The check needs a name and a stable test identity.") }
        guard subject.isWellFormed else { throw Failure("The standard's version or digest is missing or malformed.") }
        let name = String(inputName.prefix(200))
        guard VerificationFormat.isLabel(name, maximum: 200) else { throw Failure("The file name can't be recorded.") }
        let provenance = VerificationReceipt.Provenance(importer: importer, inputName: name, inputSHA256: VerificationFormat.sha256(data),
                                                        sourcePath: sourcePath.map { String($0.prefix(1_000)) })
        let receipt = VerificationReceipt(claimID: claimID, targetID: targetID, subject: subject, result: result,
                                          assertionsExecuted: document.assertionsExecuted, exitCode: document.exitCode,
                                          ranAt: VerificationFormat.wholeMilliseconds(document.ranAt),
                                          recordedAt: VerificationFormat.wholeMilliseconds(now), provenance: provenance)
        return receipt
    }

    /// Reads one regular file you named and records it against the claim's target now in force.
    @discardableResult
    public static func importFile(at url: URL, into ledger: OutcomeLedger, claimID: String, importer: String, now: Date = Date()) throws -> VerificationReceipt {
        guard let latest = ledger.verificationTargets(claimID: claimID).max(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) else {
            throw Failure("Set a verification target for this claim before importing a result.")
        }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { throw Failure("Choose a regular file, not a folder or a link.") }
        guard (values?.fileSize ?? 0) <= maximumBytes else { throw Failure("The result file is larger than \(maximumBytes / 1_024) KB.") }
        let data = try Data(contentsOf: url)
        let receipt = try receipt(from: data, claimID: claimID, targetID: latest.id, inputName: url.lastPathComponent,
                                  sourcePath: url.standardizedFileURL.path, importer: importer, now: now)
        return try ledger.addVerificationReceipt(receipt, now: now)
    }

    private static func describe(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return "unreadable" }
        switch decoding {
        case .keyNotFound(let key, _): return "“\(key.stringValue)” is missing."
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? "wrong type." : "“\(path)” has the wrong type or format."
        @unknown default: return "unreadable"
        }
    }
}
