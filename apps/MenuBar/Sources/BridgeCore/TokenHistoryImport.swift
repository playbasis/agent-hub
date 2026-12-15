import Foundation

/// Earlier or outside token history a person chooses to add to the Token
/// History page: a billing export, an archive of transcripts that were later
/// deleted. It is a small, versioned file the person picks in Settings
/// (`docs/TOKEN-HISTORY-IMPORT.md`); the app never goes looking for one.
///
/// An import never changes what the app records. It is stored apart from the
/// activity data, drawn as its own labelled series, and removable at any time.
/// For a provider the app also records itself ("claude", "codex"), a day only
/// shows the amount by which the import exceeds what was recorded here, so the
/// two are never added together.
public struct TokenHistoryImport: Codable, Equatable, Sendable {
    public static let schema = "token-history-import/1"

    public struct Series: Codable, Equatable, Identifiable, Sendable {
        /// Lowercase letters, digits and hyphens. "claude", "codex" and "grok"
        /// name providers this app records itself.
        public var id: String
        /// What the page calls it.
        public var label: String
        /// Calendar day ("2026-03-14") to total tokens that day.
        public var days: [String: Int]
        /// Optional, per day: how the source itself split that day's tokens
        /// by model ("GPT-5.5" to tokens). A day may name less than its total;
        /// the rest stays unclassified. Absent in files that never had it.
        public var models: [String: [String: Int]]?

        public init(id: String, label: String, days: [String: Int], models: [String: [String: Int]]? = nil) {
            self.id = id; self.label = label; self.days = days; self.models = models
        }
    }

    public var schema: String
    /// Where the numbers came from, in the person's words.
    public var source: String
    public var importedAt: Date?
    public var series: [Series]

    public init(schema: String = TokenHistoryImport.schema, source: String, importedAt: Date? = nil, series: [Series]) {
        self.schema = schema; self.source = source; self.importedAt = importedAt; self.series = series
    }

    public var totalTokens: Int { series.reduce(0) { $0 + $1.days.values.reduce(0, +) } }

    // MARK: Limits

    public static let maximumBytes = 8 * 1_024 * 1_024
    public static let maximumSeries = 8
    public static let maximumDays = 20_000
    /// A day above this is a typo or a unit mix-up, not usage.
    public static let maximumDailyTokens = 10_000_000_000_000
    public static let localProviders: Set<String> = ["claude", "codex", "grok", "antigravity"]
    /// Model labels one day may name.
    public static let maximumModelsPerDay = 40

    public enum Failure: LocalizedError, Equatable {
        case tooLarge, notJSON, wrongSchema, noSeries, tooManySeries, tooManyDays
        case badSeriesID(String), duplicateSeries(String), badLabel(String), badDate(String), badTokens(String)
        case badModels(String)

        public var errorDescription: String? {
            switch self {
            case .tooLarge: return "That file is larger than 8 MB, so it isn't a token history import."
            case .notJSON: return "That file isn't valid JSON."
            case .wrongSchema: return "That file isn't a token history import (it should say \"\(TokenHistoryImport.schema)\")."
            case .noSeries: return "The file has no token history in it."
            case .tooManySeries: return "The file has more than \(TokenHistoryImport.maximumSeries) series."
            case .tooManyDays: return "The file has more than \(TokenHistoryImport.maximumDays.formatted()) days of data."
            case .badSeriesID(let id): return "\"\(id)\" can't be a series id. Use lowercase letters, digits and hyphens, up to 32 characters."
            case .duplicateSeries(let id): return "The series id \"\(id)\" appears twice."
            case .badLabel(let id): return "The series \"\(id)\" needs a short name to show."
            case .badDate(let text): return "\"\(text)\" isn't a calendar day written like 2026-03-14."
            case .badTokens(let day): return "The token count for \(day) isn't a sensible whole number."
            case .badModels(let day): return "The model split for \(day) doesn't fit that day: each model needs a short name and a whole count, and together they can't exceed the day's total."
            }
        }
    }

    // MARK: Validation

    /// Reads and checks a file's bytes. Anything unexpected is refused with a
    /// reason, never repaired or partly accepted.
    public static func validated(_ data: Data, now: Date = Date()) throws -> TokenHistoryImport {
        guard data.count <= maximumBytes else { throw Failure.tooLarge }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.notJSON }
        guard root["schema"] as? String == schema else { throw Failure.wrongSchema }
        guard let rawSeries = root["series"] as? [[String: Any]], !rawSeries.isEmpty else { throw Failure.noSeries }
        guard rawSeries.count <= maximumSeries else { throw Failure.tooManySeries }

        let calendar = Calendar(identifier: .gregorian)
        let latest = now.addingTimeInterval(3 * 86_400)
        var seen = Set<String>()
        var totalDays = 0
        var result: [Series] = []
        for entry in rawSeries {
            let id = (entry["id"] as? String) ?? ""
            guard isValidID(id) else { throw Failure.badSeriesID(String(id.prefix(40))) }
            guard seen.insert(id).inserted else { throw Failure.duplicateSeries(id) }
            let label = clean(entry["label"] as? String, limit: 40)
            guard !label.isEmpty else { throw Failure.badLabel(id) }
            guard let rawDays = entry["days"] as? [String: Any] else { throw Failure.noSeries }
            totalDays += rawDays.count
            guard totalDays <= maximumDays else { throw Failure.tooManyDays }
            var days: [String: Int] = [:]
            for (day, value) in rawDays {
                guard let date = parse(day, calendar: calendar), date <= latest else { throw Failure.badDate(String(day.prefix(24))) }
                // JSON numbers only, whole, non-negative, in range. A boolean is not a count.
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let tokens = Int(exactly: number.int64Value), Double(tokens) == number.doubleValue,
                      tokens >= 0, tokens <= maximumDailyTokens else { throw Failure.badTokens(day) }
                if tokens > 0 { days[day] = tokens }
            }
            var models: [String: [String: Int]]?
            if let raw = entry["models"] {
                guard let rawModels = raw as? [String: Any] else { throw Failure.badModels(id) }
                var checked: [String: [String: Int]] = [:]
                for (day, value) in rawModels {
                    // A split must belong to a day this series counts, and
                    // can't name more than that day's total.
                    guard let split = value as? [String: Any], split.count <= maximumModelsPerDay,
                          let total = days[day] ?? (rawDays[day] != nil ? 0 : nil) else { throw Failure.badModels(String(day.prefix(24))) }
                    var named: [String: Int] = [:]
                    var sum = 0
                    for (name, count) in split {
                        let label = clean(name, limit: 40)
                        guard !label.isEmpty, label == name, named[label] == nil,
                              let number = count as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                              let tokens = Int(exactly: number.int64Value), Double(tokens) == number.doubleValue,
                              tokens >= 0, tokens <= maximumDailyTokens else { throw Failure.badModels(day) }
                        sum += tokens
                        if tokens > 0 { named[label] = tokens }
                    }
                    guard sum <= total else { throw Failure.badModels(day) }
                    if !named.isEmpty { checked[day] = named }
                }
                models = checked.isEmpty ? nil : checked
            }
            result.append(Series(id: id, label: label, days: days, models: models))
        }
        guard result.contains(where: { !$0.days.isEmpty }) else { throw Failure.noSeries }
        let source = clean(root["source"] as? String, limit: 80)
        return TokenHistoryImport(source: source.isEmpty ? "Imported file" : source, importedAt: nil, series: result)
    }

    static func isValidID(_ id: String) -> Bool {
        guard (1 ... 32).contains(id.count) else { return false }
        return id.unicodeScalars.allSatisfy { ($0.value >= 97 && $0.value <= 122) || ($0.value >= 48 && $0.value <= 57) || $0 == "-" }
    }

    /// Plain text only: no control characters, one line, trimmed, bounded.
    static func clean(_ text: String?, limit: Int) -> String {
        guard let text else { return "" }
        let scalars = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != "\u{2028}" && $0 != "\u{2029}" }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit).description
    }

    /// Strictly "YYYY-MM-DD", a real calendar day from 2015 on.
    static func parse(_ text: String, calendar: Calendar) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard text.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]), y >= 2015, y <= 2100 else { return nil }
        var components = DateComponents(); components.year = y; components.month = m; components.day = d
        var utc = calendar; utc.timeZone = TimeZone(identifier: "UTC") ?? .current
        guard let date = utc.date(from: components), utc.dateComponents([.year, .month, .day], from: date) == components else { return nil }
        return date
    }

    /// The calendar day as that day's start in `timeZone`, so "2026-03-14"
    /// stays March 14 for the reader wherever they are.
    static func dayStart(_ text: String, timeZone: TimeZone) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

/// Where the one active import lives: a copy in Application Support, so the
/// original file can be moved or deleted. Not part of `activity/1`, never sent
/// anywhere, and never read by anything but the Token History page.
public final class TokenHistoryImportStore: @unchecked Sendable {
    public static let didChange = Notification.Name("TokenHistoryImportStoreDidChange")

    /// Previews keep it in memory unless BRIDGE_TOKEN_IMPORT names a scratch file.
    public static let shared: TokenHistoryImportStore = {
        let environment = TestIsolation.storageEnvironment()
        if environment["BRIDGE_UI_PREVIEW"] == "1" {
            return TokenHistoryImportStore(url: environment["BRIDGE_TOKEN_IMPORT"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil })
        }
        return TokenHistoryImportStore(url: BridgePaths.applicationSupport.appendingPathComponent("token-history-import.json"))
    }()

    private let url: URL?
    private let lock = NSLock()
    private var cached: TokenHistoryImport?
    private var loaded = false

    /// `url` nil keeps the import in memory (tests, previews).
    public init(url: URL?) { self.url = url }

    public func current() -> TokenHistoryImport? {
        lock.lock(); defer { lock.unlock() }
        if !loaded {
            loaded = true
            if let url, let data = try? Self.boundedData(url),
               var checked = try? TokenHistoryImport.validated(data),
               let stored = try? BridgeJSON.decoder.decode(TokenHistoryImport.self, from: data) {
                checked.importedAt = stored.importedAt
                cached = checked
            }
        }
        return cached
    }

    /// Checks the chosen file, then keeps a copy. Throws a plain-words reason
    /// and changes nothing when the file isn't acceptable.
    @discardableResult
    public func importFile(at source: URL, now: Date = Date()) throws -> TokenHistoryImport {
        var value = try TokenHistoryImport.validated(Self.boundedData(source), now: now)
        value.importedAt = now
        try store(value)
        return value
    }

    public func remove() throws {
        lock.lock()
        if let url, unlink(url.path) != 0 && errno != ENOENT {
            lock.unlock()
            throw CocoaError(.fileWriteUnknown)
        }
        cached = nil; loaded = true
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private static func boundedData(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw TokenHistoryImport.Failure.notJSON }
        let file = try LiveTailFile.stat(url)
        guard file.size <= UInt64(TokenHistoryImport.maximumBytes) else { throw TokenHistoryImport.Failure.tooLarge }
        let data = try LiveTailFile.read(url, expecting: file.identity, offset: 0, count: Int(file.size) + 1)
        guard data.count == Int(file.size) else { throw TokenHistoryImport.Failure.notJSON }
        return data
    }

    private func store(_ value: TokenHistoryImport) throws {
        lock.lock()
        defer { lock.unlock() }
        if let url {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let temporary = directory.appendingPathComponent(".token-import-" + UUID().uuidString)
            defer { _ = unlink(temporary.path) }
            try CreditHistoryExport.write(BridgeJSON.compactEncoder.encode(value), to: temporary)
            guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        cached = value; loaded = true
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }
}
