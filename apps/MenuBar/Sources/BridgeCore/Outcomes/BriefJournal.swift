import Foundation

/// Dated copies of project briefs, kept so a brief can be shared as it stood
/// on a day instead of being reconstructed later. Append-only, local,
/// owner-only and bounded, like the outcome ledger; never part of `activity/1`.
public final class BriefJournal: @unchecked Sendable {
    public static let didChange = Notification.Name("BriefJournalDidChange")

    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var project: String
        public var name: String
        public var savedAt: Date
        /// The brief's first line of substance, for the list.
        public var headline: String
        public var markdown: String
        /// Optional, versioned project-overview facts frozen at save time.
        /// Older journal entries decode without this field.
        public var overviewSnapshot: OverviewSnapshot?
    }

    public enum Failure: LocalizedError, Equatable {
        case unreadable, full, empty
        public var errorDescription: String? {
            switch self {
            case .unreadable: return "The brief journal couldn't be read, so nothing new is saved until it can be."
            case .full: return "The brief journal is full."
            case .empty: return "There's no brief to save."
            }
        }
    }

    public static let maximumBytes = 8 * 1_024 * 1_024
    public static let maximumBriefBytes = 64 * 1_024

    public static let shared: BriefJournal = {
        let environment = ProcessInfo.processInfo.environment
        if environment["BRIDGE_UI_PREVIEW"] == "1" {
            return BriefJournal(url: environment["BRIDGE_BRIEF_JOURNAL"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil })
        }
        return BriefJournal(url: BridgePaths.applicationSupport.appendingPathComponent("brief-journal.jsonl"))
    }()

    private let url: URL?
    private let lock = NSLock()
    private var loaded = false
    private var unreadable = false
    private var bytes = 0
    private var all: [Entry] = []

    public init(url: URL?) { self.url = url }

    /// Newest first; one project's, or every project's when nil. A brief saved
    /// before the project was regrouped still counts as that project's:
    /// its saved path is matched as it is grouped now.
    public func entries(project: String? = nil, canonical: (String) -> String? = { ProjectIdentity.shared.canonical($0) }) -> [Entry] {
        lock.lock()
        loadIfNeeded()
        let snapshot = all
        lock.unlock()
        // Saves in the same second keep the order they were written in.
        return snapshot.enumerated().filter { project == nil || $0.element.project == project || canonical($0.element.project) == project }
            .sorted { ($0.element.savedAt, $0.offset) > ($1.element.savedAt, $1.offset) }.map(\.element)
    }

    public var readProblem: String? {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return unreadable ? Failure.unreadable.errorDescription : nil
    }

    /// Saves the brief as it stands now. On disk before it shows as saved.
    @discardableResult
    public func save(project: String, name: String, markdown: String, at date: Date = Date(), overviewSnapshot: OverviewSnapshot? = nil) throws -> Entry {
        let text = Self.capped(markdown.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !text.isEmpty else { throw Failure.empty }
        let entry = Entry(id: UUID().uuidString, project: project, name: name, savedAt: date, headline: Self.headline(text), markdown: text, overviewSnapshot: overviewSnapshot)
        lock.lock()
        loadIfNeeded()
        guard !unreadable else { lock.unlock(); throw Failure.unreadable }
        var line: Data
        do { line = try BridgeJSON.compactEncoder.encode(entry) } catch { lock.unlock(); throw error }
        line.append(10)
        guard bytes + line.count <= Self.maximumBytes else { lock.unlock(); throw Failure.full }
        if let url {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
                }
                let handle = try FileHandle(forUpdating: url)
                defer { try? handle.close() }
                // An earlier write cut short leaves a line with no ending; start
                // on a fresh line so this entry isn't joined to the fragment.
                let size = try handle.seekToEnd()
                if size > 0 {
                    try handle.seek(toOffset: size - 1)
                    if try handle.read(upToCount: 1) != Data([10]) { line.insert(10, at: 0) }
                    try handle.seekToEnd()
                }
                try handle.write(contentsOf: line)
            } catch { lock.unlock(); throw error }
        }
        all.append(entry); bytes += line.count
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        return entry
    }

    /// At most `maximumBriefBytes` of UTF-8, cut on a character boundary, with
    /// a closing line saying it was cut.
    static func capped(_ text: String) -> String {
        guard text.utf8.count > maximumBriefBytes else { return text }
        let note = "\n\n_Cut to fit the journal; copy the brief from the page for the full text._"
        var budget = maximumBriefBytes - note.utf8.count, out = ""
        for character in text {
            let size = character.utf8.count
            guard budget >= size else { break }
            out.append(character); budget -= size
        }
        return out + note
    }

    /// The first line under the brief's title that says something: the
    /// "What changed" summary when there is one.
    static func headline(_ markdown: String) -> String {
        let lines = markdown.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if let heading = lines.first(where: { $0.hasPrefix("## What changed: ") || $0.hasPrefix("## What became true: ") }),
           let colon = heading.range(of: ": ") {
            let summary = heading[colon.upperBound...]
            return String((summary.prefix(1).uppercased() + summary.dropFirst()).prefix(200))
        }
        let body = lines.first { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("_") } ?? ""
        return String(body.drop(while: { $0 == "-" || $0 == " " }).prefix(200))
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        guard let handle = try? FileHandle(forReadingFrom: url) else { unreadable = true; return }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.maximumBytes + 1), data.count <= Self.maximumBytes else { unreadable = true; return }
        bytes = data.count
        for line in data.split(separator: 10, omittingEmptySubsequences: true) {
            if let entry = try? BridgeJSON.decoder.decode(Entry.self, from: Data(line)) { all.append(entry) }
        }
    }
}
