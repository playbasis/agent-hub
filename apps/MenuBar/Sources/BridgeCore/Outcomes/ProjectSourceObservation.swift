import Foundation
import CryptoKit
import Darwin
import CoreFoundation

/// A bounded, read-only observation of an operator-selected JSON receipt.
/// It is a candidate for review, not a deployment, approval or import decision.
public struct ProjectSourceObservation: Equatable, Sendable {
    /// A source's calendar day is not an instant. Keep it separate so the UI
    /// never invents midnight or shifts the day into a different time zone.
    public enum ObservedDate: Equatable, Sendable {
        case day(year: Int, month: Int, day: Int)
        case timestamp(Date)

        static func parse(_ text: String) -> Self? {
            if text.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil {
                let parts = text.split(separator: "-").compactMap { Int($0) }
                guard parts.count == 3 else { return nil }
                let year = parts[0], month = parts[1], day = parts[2]
                guard (1...9999).contains(year), (1...12).contains(month) else { return nil }
                let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
                let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
                guard (1...lengths[month - 1]).contains(day) else { return nil }
                return .day(year: year, month: month, day: day)
            }
            // Do not guess a zone for a clock time with no explicit offset.
            guard text.range(of: #"(?:Z|[+-][0-9]{2}:?[0-9]{2})$"#, options: .regularExpression) != nil,
                  let date = ProjectProfile.date(text, in: TimeZone(secondsFromGMT: 0)!) else { return nil }
            return .timestamp(date)
        }
    }

    public let source: String
    public let sourceDigest: String
    public let observed: ObservedDate
    public let values: [String: String]
    private var recoveryReport: ProjectRecoveryRehearsal.Report? = nil

    public enum Failure: Error, Equatable {
        case invalidConfiguration, unavailable, tooLarge, malformed, missingObservationDate, missingField
    }

    public struct Review: Equatable, Sendable {
        public enum State: Equatable, Sendable { case unchanged, changed, unavailable }
        public struct Difference: Equatable, Sendable {
            public let label: String
            public let expected: String
            public let observed: String
        }
        public let name: String
        public let path: String
        public let state: State
        public let observed: ObservedDate?
        public let digest: String?
        public let differences: [Difference]
        public let message: String
        public var configuredPinMatched: Bool? = nil
        public var recovery: ProjectRecoveryRehearsal.Readback? = nil
    }

    /// Re-reading a receipt never writes or replaces the saved reference.
    public static func review(_ observer: ProjectProfile.SourceObserver, asOf: Date = Date()) -> Review {
        let selected = ProjectRecoveryRehearsal.accepts(observer)
        do {
            if let pin = observer.sourceDigest {
                guard pin.utf8.count == 64 && pin.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw Failure.invalidConfiguration }
            }
            let observation = try read(path: observer.path, dateField: observer.dateField, fields: observer.fields.map(\.key),
                                       strictPath: selected || observer.sourceDigest != nil, readRecovery: selected, asOf: asOf)
            var differences = observer.fields.compactMap { field -> Review.Difference? in
                guard let value = observation.values[field.key], value != field.expected else { return nil }
                return .init(label: field.label, expected: field.expected, observed: value)
            }
            let pinMatched = observer.sourceDigest.map { $0 == observation.sourceDigest }
            if pinMatched == false {
                differences.append(.init(label: "Saved file fingerprint", expected: "Pinned local bytes", observed: "Different file bytes"))
            }
            let recovery: ProjectRecoveryRehearsal.Readback? = selected ?
                (differences.isEmpty ? observation.recoveryReport.map { .reported($0) } ?? .unavailable : .unavailable) : nil
            return .init(name: observer.name, path: observer.path, state: differences.isEmpty ? .unchanged : .changed,
                         observed: observation.observed, digest: observation.sourceDigest, differences: differences,
                         message: differences.isEmpty ? "Configured fields match. This is not a live service check." : "Source differs from the saved reference; review before updating the profile.",
                         configuredPinMatched: pinMatched, recovery: recovery)
        } catch {
            return .init(name: observer.name, path: observer.path, state: .unavailable, observed: nil, digest: nil,
                         differences: [], message: "Source could not be read or its expected fields changed. The saved reference is unchanged.",
                         recovery: selected ? .unavailable : nil)
        }
    }

    /// Explicit top-level fields; no arbitrary receipt content is exported.
    public static func read(path: String, dateField: String, fields: [String]) throws -> Self {
        try read(path: path, dateField: dateField, fields: fields, strictPath: false, readRecovery: false, asOf: Date())
    }

    private static func read(path: String, dateField: String, fields: [String], strictPath: Bool,
                             readRecovery: Bool, asOf: Date) throws -> Self {
        guard path.hasPrefix("/"), !path.contains("\0"), !dateField.isEmpty, !fields.isEmpty, fields.count <= 16,
              Set(fields).count == fields.count, fields.allSatisfy({ !$0.isEmpty && $0.count <= 80 }),
              URL(fileURLWithPath: path).pathExtension.lowercased() == "json" else { throw Failure.invalidConfiguration }
        let data: Data
        if strictPath {
            guard let checked = ProjectMemoryReviewedChanges.stableBytes(path: path) else { throw Failure.unavailable }
            data = checked
        } else { data = try observationBytes(path) }
        guard let json = try? JSONSerialization.jsonObject(with: data), let object = json as? [String: Any] else { throw Failure.malformed }
        guard let raw = object[dateField] as? String, let date = ObservedDate.parse(raw) else { throw Failure.missingObservationDate }
        var values: [String: String] = [:]
        for key in fields {
            guard let value = object[key] else { throw Failure.missingField }
            if value is NSNull { values[key] = "unknown" }
            else if let string = value as? String, string.count <= 500 { values[key] = string }
            else if let number = value as? NSNumber {
                values[key] = CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
            } else { throw Failure.malformed }
        }
        var observation = Self(source: path, sourceDigest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                               observed: date, values: values)
        if readRecovery { observation.recoveryReport = ProjectRecoveryRehearsal.interpret(object, bytes: data, asOf: asOf) }
        return observation
    }

    private static func observationBytes(_ path: String) throws -> Data {
        // Legacy scalar observations accept a system-path alias (e.g. /var);
        // narrowly typed and pinned paths use the stricter stableBytes.
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var attrs = stat(), after = stat(), named = stat()
        guard fstat(fd, &attrs) == 0, (attrs.st_mode & S_IFMT) == S_IFREG, attrs.st_size >= 0 else { throw Failure.unavailable }
        guard attrs.st_size <= 1_048_576 else { throw Failure.tooLarge }
        guard let data = try? handle.read(upToCount: 1_048_577) else { throw Failure.unavailable }
        guard data.count <= 1_048_576 else { throw Failure.tooLarge }
        guard data.count == Int(attrs.st_size), fstat(fd, &after) == 0, lstat(path, &named) == 0,
              after.st_dev == named.st_dev, after.st_ino == named.st_ino, after.st_size == attrs.st_size,
              after.st_ctimespec.tv_sec == attrs.st_ctimespec.tv_sec, after.st_ctimespec.tv_nsec == attrs.st_ctimespec.tv_nsec,
              after.st_mtimespec.tv_sec == attrs.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == attrs.st_mtimespec.tv_nsec else {
            throw Failure.unavailable
        }
        return data
    }
}
