import CoreFoundation
import Foundation

/// Passive reporting adapter. It never loads/resumes a native thread or starts
/// a turn. A helper app-server cannot observe another host's runtime state.
/// Discovery remains partial by design. Separately, the saved overview exposes
/// 250 recent sessions plus focused/pinned sessions and 3,000 turns per session;
/// pagination here does not remove or expand those database presentation bounds.
public struct CodexActivityCollector {
    private let configuration: AgentConfiguration
    private static let recentLimit = 25
    private static let sessionLimit = 90
    private static let turnLimit = 60
    private let pagination: CodexDiscoveryPagination
    typealias Request = (String, [String: Any]?) async throws -> [String: Any]

    private var ledger: CodexReadLedger? = nil
    /// Session IDs the database holds. The loaded list is only the newest few
    /// hundred, so it can't say whether an older task was saved.
    private var saved: Set<String> = []

    public init(configuration: AgentConfiguration) {
        self.configuration = configuration
        pagination = CodexDiscoveryPagination.shared(for: configuration.codexCommand)
    }
    init(configuration: AgentConfiguration, ledger: CodexReadLedger, saved: Set<String>) {
        self.init(configuration: configuration)
        self.ledger = ledger
        self.saved = saved
    }

    init(configuration: AgentConfiguration, pagination: CodexDiscoveryPagination, ledger: CodexReadLedger? = nil, saved: Set<String> = []) {
        self.ledger = ledger
        self.saved = saved
        self.configuration = configuration
        self.pagination = pagination
    }

    public func collect(now: Date = Date(), knownSessions: [ActivitySession] = []) async -> ActivityCollection {
        let deadline = Date().addingTimeInterval(40)
        do {
            let directory = BridgePaths.providerProbeDirectory
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let executable = try Self.reportingExecutable(configuration.codexCommand)
            let connection = try await CodexAppServerSession(
                executable: executable, currentDirectory: directory,
                clientName: "bridge-activity-reader", clientVersion: "activity/1"
            )
            defer { connection.close() }
            return await collect(now: now, knownSessions: knownSessions) { method, params in
                let remaining = deadline.timeIntervalSinceNow
                guard remaining > 0 else { throw ReadDeadline.exceeded }
                return try await connection.request(method, params: params, timeoutSeconds: max(1, min(10, Int(remaining))))
            }
        } catch {
            return ActivityCollection(sessions: [], health: ActivitySourceHealth(
                id: "codex-activity", status: "unavailable", checkedAt: now,
                message: "Codex history could not be read: \(TraceRedactor.redact(error.localizedDescription))"
            ))
        }
    }

    // Separate request seam keeps protocol behavior testable without provider
    // calls, credentials, or launching any model execution.
    func collect(now: Date, knownSessions: [ActivitySession], request: Request) async -> ActivityCollection {
        let deadline = Date().addingTimeInterval(40)
        var progress = pagination.snapshot()
        defer { pagination.store(progress) }
        func fetch(_ method: String, _ params: [String: Any]?) async throws -> [String: Any] {
            guard Date() < deadline, !Task.isCancelled else { throw ReadDeadline.exceeded }
            return try await request(method, params)
        }
        var messages: [String] = []
        var accountUsage: ActivityAccountUsage?
        do { accountUsage = CodexActivityParser.account(try await fetch("account/usage/read", nil), now: now) }
        catch { messages.append("Account totals unavailable; local history has separate coverage.") }

        var metadata: [String: [String: Any]] = [:]
        var orderedIDs: [String] = []
        func include(_ object: [String: Any]) {
            guard let id = CodexActivityParser.string(object["id"]) else { return }
            if metadata[id] != nil {
                if object.count > 1 { metadata[id] = object }
                return
            }
            guard orderedIDs.count < Self.sessionLimit else { return }
            metadata[id] = object
            orderedIDs.append(id)
        }
        // The caller places its pinned session first. Open goals remain in the
        // refresh set even when an unrelated busy project fills the recent list.
        var knownSeen = Set<String>()
        let known = knownSessions.filter { $0.provider == .codex && knownSeen.insert($0.nativeID).inserted }
        let activeStates = Set(["active", "running", "inProgress", "in_progress"])
        var prioritySeen = Set<String>()
        let priority = (Array(known.prefix(1)) + known.filter { $0.goal?.isOpen == true || activeStates.contains($0.runtimeState) })
            .filter { prioritySeen.insert($0.nativeID).inserted }
        let selectedPriority = priority.count > 25
            ? Array(priority.prefix(1)) + Self.rotated(Array(priority.dropFirst()), offset: progress.priorityOffset, limit: 24)
            : priority
        if priority.count > 25 {
            progress.priorityOffset = (progress.priorityOffset + 24) % max(1, priority.count - 1)
            messages.append("More than 25 priority tasks are open; the first stays in focus while the others rotate between refreshes.")
        }
        for session in selectedPriority {
            include(["id": session.nativeID])
        }
        // Retain a few resumable reads even after the discovery cursor
        // passes them. Do not spin on invalid archives or partial last lines.
        let continuing = progress.backfills
        for id in continuing { include(["id": id]) }
        let selectedIDs = Set(selectedPriority.map(\.nativeID))
        let olderKnown = known.filter { !selectedIDs.contains($0.nativeID) }
        for session in Self.rotated(olderKnown, offset: progress.knownOffset, limit: 5) { include(["id": session.nativeID]) }
        if !olderKnown.isEmpty { progress.knownOffset = (progress.knownOffset + min(5, olderKnown.count)) % olderKnown.count }
        let deferred = Self.rotated(progress.deferredIDs, offset: progress.deferredOffset, limit: 8)
        for id in deferred { include(["id": id]) }
        if !progress.deferredIDs.isEmpty { progress.deferredOffset = (progress.deferredOffset + min(8, progress.deferredIDs.count)) % progress.deferredIDs.count }

        var supportsAttachments = false
        var globalHistoryPaged = false
        var ordinaryHead: [[String: Any]] = []
        var allProviders = true
        let interactiveKinds = ["cli", "vscode", "exec", "appServer", "unknown"]
        let allKinds = interactiveKinds + ["subAgent", "subAgentReview", "subAgentCompact", "subAgentThreadSpawn", "subAgentOther"]
        func listPage(cursor: String?, ancestor: String?, limit: Int,
                      attachedTo: String? = nil, ownersOnly: Bool = false) async throws -> (records: [[String: Any]], nextCursor: String?) {
            var params: [String: Any] = [
                "limit": limit, "sortKey": "updated_at", "sortDirection": "desc", "useStateDbOnly": true,
                // Request every known kind. Some modern clients still hide
                // spawned agents unless explicitly queried by ancestor.
                "sourceKinds": ownersOnly ? interactiveKinds : allKinds,
            ]
            // Omitting the provider filter means *the current provider only*.
            // [] is the protocol spelling of all locally recorded providers.
            if allProviders { params["modelProviders"] = [String]() }
            if let cursor { params["cursor"] = cursor }
            if let ancestor { params["ancestorThreadId"] = ancestor }
            if let attachedTo { params["attachedToThreadId"] = attachedTo }
            let result: [String: Any]
            do { result = try await fetch("thread/list", params) }
            catch {
                // Only retry a rejected first-page parameter. Never silently
                // reinterpret an invalid page or cursor in another scope.
                guard cursor == nil, ancestor == nil, attachedTo == nil, !ownersOnly,
                      error.localizedDescription.lowercased().contains("modelproviders") else { throw error }
                allProviders = false
                params.removeValue(forKey: "modelProviders")
                messages.append("This Codex client could not list all providers; only its default history was requested.")
                result = try await fetch("thread/list", params)
            }
            let page = try Self.readPage(result)
            guard page.records.count <= limit else {
                throw CodexAppServerSession.RPCError(message: "Native history exceeded the requested page size.")
            }
            return page
        }
        var listingSucceeded = false
        do {
            let first = try await listPage(cursor: nil, ancestor: nil, limit: Self.recentLimit)
            // Older servers silently ignore unknown filters. A modern list
            // advertises attachment ownership even for an unattached row
            // (null). Never mistake an unfiltered legacy page for side chats.
            supportsAttachments = first.records.contains { $0["attachedToThreadId"] != nil }
            globalHistoryPaged = first.nextCursor != nil
            ordinaryHead = first.records
            if progress.allProviders != allProviders {
                progress.resetListCursors()
                progress.allProviders = allProviders
            }
            for thread in first.records { include(thread) }
            listingSucceeded = true
            if first.nextCursor != nil {
                messages.append("Root history is paginated; older tasks rotate through a bounded discovery window.")
                if let cursor = progress.root.next ?? first.nextCursor, orderedIDs.count < Self.sessionLimit {
                    do {
                        // Reserve space for side chats, a rolling ancestor
                        // sweep and the focused goal trees even when the
                        // pinned, deferred and global pages hardly overlap.
                        let reserve = supportsAttachments ? 20 : 0
                        let older = try await listPage(cursor: cursor, ancestor: nil,
                            limit: min(Self.recentLimit, max(1, Self.sessionLimit - orderedIDs.count - reserve)))
                        for thread in older.records { include(thread) }
                        if !progress.root.advance(consumed: cursor, next: older.nextCursor) {
                            messages.append("Root-history cursor repeated; discovery will restart on the next refresh.")
                        }
                    } catch {
                        progress.root = .init()
                        messages.append("An older root-history page was unavailable or invalid; discovery will restart on the next refresh.")
                    }
                } else if progress.root.next == nil { progress.root.next = first.nextCursor }
            } else { progress.root = .init() }
        } catch { messages.append("Recent-task listing unavailable.") }

        // Side chats are hidden from both ordinary lists and ancestor queries.
        // Rotate a separate owner-only page so a long tail of spawned agents
        // cannot starve less-recent interactive parents. Cursors are scoped
        // to exactly one owner and never shared with the spawn tree.
        var attachmentOwners: [String: String] = [:]
        if supportsAttachments {
            let ownerLimit = 8
            // Back-pressure, not eviction: a full sweep queue defers the
            // next owner page. Never lose a deep tree's continuation cursor.
            // At most 24 queued plus one owner page (8 or an unpaged 25).
            if progress.attachments.isEmpty && progress.agentTrees.count <= 24 {
                do {
                    let records: [[String: Any]]
                    if globalHistoryPaged {
                        let cursor = progress.owners.next
                        let page = try await listPage(cursor: cursor, ancestor: nil, limit: ownerLimit, ownersOnly: true)
                        records = page.records
                        if let cursor {
                            if !progress.owners.advance(consumed: cursor, next: page.nextCursor) {
                                messages.append("Side-chat owner cursor repeated; discovery will restart.")
                            }
                        } else { progress.owners = .init(next: page.nextCursor) }
                    } else {
                        progress.owners = .init()
                        records = ordinaryHead
                    }
                    var seen = Set<String>()
                    let pendingTrees = Set(progress.agentTrees.map(\.owner))
                    for row in records where CodexActivityParser.string(row["parentThreadId"]) == nil &&
                                                 CodexActivityParser.string(row["attachedToThreadId"]) == nil {
                        guard let owner = CodexActivityParser.string(row["id"]), seen.insert(owner).inserted else { continue }
                        progress.attachments.append(.init(owner: owner))
                        if !pendingTrees.contains(owner) { progress.agentTrees.append(.init(owner: owner)) }
                    }
                } catch {
                    progress.owners = .init()
                    messages.append("The side-chat owner list was unavailable; discovery will restart.")
                }
            }
            var budget = min(8, Self.sessionLimit - orderedIDs.count)
            let pendingCount = min(ownerLimit, progress.attachments.count)
            for _ in 0..<pendingCount {
                guard budget > 0, Date() < deadline, !Task.isCancelled else { break }
                var item = progress.attachments.removeFirst()
                do {
                    let cursor = item.cursor.next
                    let page = try await listPage(cursor: cursor, ancestor: nil, limit: min(4, budget), attachedTo: item.owner)
                    guard page.records.allSatisfy({
                        CodexActivityParser.string($0["attachedToThreadId"]) == item.owner &&
                        CodexActivityParser.string($0["id"]) != item.owner
                    }) else {
                        messages.append("A side-chat page did not match its owner and was ignored.")
                        continue
                    }
                    for row in page.records {
                        guard let id = CodexActivityParser.string(row["id"]), metadata[id] == nil else { continue }
                        include(row)
                        attachmentOwners[id] = item.owner
                        budget -= 1
                    }
                    if let cursor {
                        if !item.cursor.advance(consumed: cursor, next: page.nextCursor) {
                            messages.append("A side-chat cursor repeated; the owner will be revisited.")
                        }
                    } else { item.cursor = .init(next: page.nextCursor) }
                    if item.cursor.next != nil { progress.attachments.append(item) }
                } catch {
                    messages.append("Some attached side chats could not be listed; saved observations were retained.")
                    if Self.endpointUnavailable(error) { break }
                }
            }
            if progress.owners.next != nil || !progress.attachments.isEmpty {
                messages.append("Attached side chats rotate through a bounded discovery window.")
            }
        } else if listingSucceeded && !orderedIDs.isEmpty {
            messages.append("This Codex listing did not expose side-chat ownership; attached history is unconfirmed.")
        }

        var goals: [String: ActivityGoal] = [:]
        var goalReads = Set<String>()
        var failedGoalReads = Set<String>()
        var goalEndpointUnavailable = false
        for id in orderedIDs {
            if goalEndpointUnavailable || Date() >= deadline { failedGoalReads.insert(id); continue }
            do {
                let value = try await fetch("thread/goal/get", ["threadId": id])
                goals[id] = try Self.readGoalResult(value, nativeID: id)
                goalReads.insert(id)
            } catch {
                failedGoalReads.insert(id)
                goalEndpointUnavailable = Self.endpointUnavailable(error)
            }
        }

        // Discover descendants at every depth for ongoing goals; if there is
        // no goal, include children of the two most recently observed roots.
        let goalRoots = orderedIDs.filter { id in
            goals[id]?.isOpen == true || (failedGoalReads.contains(id) && known.first(where: { $0.nativeID == id })?.goal?.isOpen == true)
        }
        let roots: [String]
        if goalRoots.isEmpty {
            roots = Array(orderedIDs.filter {
                CodexActivityParser.string(metadata[$0]?["parentThreadId"]) == nil &&
                CodexActivityParser.string(metadata[$0]?["attachedToThreadId"]) == nil
            }.prefix(2))
        }
        else {
            roots = Array(goalRoots.prefix(1)) + Self.rotated(Array(goalRoots.dropFirst()), offset: progress.goalOffset, limit: 2)
            if goalRoots.count > 3 { messages.append("Agent trees for additional open goals rotate between refreshes.") }
        }
        // The ordinary list can contain only interactive threads even when
        // all source kinds were requested. Sweep non-focused trees alongside
        // the live goal(s). Each gets at most one page per pass and rejoins
        // at the back of the queue until the server returns a final page.
        // Do not share cursor state with the goal's head-plus-history read.
        var backfilled = [String]()
        if supportsAttachments {
            let focused = Set(roots)
            progress.agentTrees.removeAll { focused.contains($0.owner) }
            let visits = min(4, progress.agentTrees.count)
            var budget = min(20, (Self.sessionLimit - orderedIDs.count) / 2)
            for index in 0..<visits {
                guard budget > 0, Date() < deadline, !Task.isCancelled else { break }
                var item = progress.agentTrees.removeFirst()
                let cursor = item.cursor.next
                let limit = max(1, budget / (visits - index))
                do {
                    let page = try await listPage(cursor: cursor, ancestor: item.owner, limit: limit)
                    for thread in page.records {
                        guard let id = CodexActivityParser.string(thread["id"]), id != item.owner, metadata[id] == nil else { continue }
                        include(thread)
                        backfilled.append(id)
                        budget -= 1
                    }
                    if let cursor {
                        if !item.cursor.advance(consumed: cursor, next: page.nextCursor) {
                            messages.append("An older agent-tree cursor repeated; the tree will be revisited.")
                        }
                    } else { item.cursor = .init(next: page.nextCursor) }
                    if item.cursor.next != nil { progress.agentTrees.append(item) }
                } catch {
                    messages.append("An older agent tree was unavailable; saved observations were retained.")
                    if Self.endpointUnavailable(error) { break }
                }
            }
            if progress.owners.next != nil || !progress.agentTrees.isEmpty {
                messages.append("Earlier agent trees rotate between refreshes; agent coverage is partial.")
            }
        }
        var visitedRotatingRoots = 0
        for (rootIndex, root) in roots.enumerated() where orderedIDs.count < Self.sessionLimit {
            if rootIndex > 0 { visitedRotatingRoots += 1 }
            var position = progress.descendants[root] ?? .init()
            let allowance = max(1, (Self.sessionLimit - orderedIDs.count) / (roots.count - rootIndex))
            let freshLimit = min(50, position.next == nil ? allowance : max(1, allowance / 2))
            do {
                let first = try await listPage(cursor: nil, ancestor: root, limit: freshLimit)
                for thread in first.records { include(thread) }
                if first.nextCursor != nil {
                    messages.append("Descendant history is paginated; older agents rotate between refreshes within the 90-task collection limit.")
                    let remaining = min(allowance - freshLimit, Self.sessionLimit - orderedIDs.count)
                    if let cursor = position.next ?? first.nextCursor, remaining > 0 {
                        let older = try await listPage(cursor: cursor, ancestor: root, limit: min(50, remaining))
                        for thread in older.records { include(thread) }
                        if !position.advance(consumed: cursor, next: older.nextCursor) {
                            messages.append("A descendant-history cursor repeated; that tree will restart on the next refresh.")
                        }
                    } else if position.next == nil { position.next = first.nextCursor }
                } else { position = .init() }
                progress.rememberDescendants(position, for: root)
            } catch {
                progress.rememberDescendants(.init(), for: root)
                messages.append("Some descendant-task pages are unavailable or invalid; saved observations were retained.")
                if Self.endpointUnavailable(error) { break }
            }
        }
        if goalRoots.count > 1 {
            progress.goalOffset = (progress.goalOffset + max(1, visitedRotatingRoots)) % (goalRoots.count - 1)
        }
        if orderedIDs.count >= Self.sessionLimit {
            messages.append("Discovery reached the 90-task refresh limit; unvisited pages and deferred tasks continue on later refreshes.")
        }

        var sessions: [ActivitySession] = []
        var transcriptPaths: [String: String] = [:]
        var failures = 0
        var turnsEndpointUnavailable = false
        var hydrated = Set<String>()
        var fingerprints: [String: String] = [:]
        var unchangedPaths: [String: String] = [:]
        // Open goals retain priority. Deferred discoveries and rotating known
        // tasks are hydrated before repeating unrelated fresh history, so a
        // stable recent page cannot permanently starve older model evidence.
        let descendants = orderedIDs.filter {
            guard let parent = CodexActivityParser.string(metadata[$0]?["parentThreadId"]) else { return false }
            return goalRoots.contains(parent)
        }
        var hydrationSeen = Set<String>()
        let priorityIDs = (known.first.map { [$0.nativeID] } ?? []) + continuing + goalRoots + deferred + descendants
        let hydrationIDs = (priorityIDs + backfilled + orderedIDs)
            .filter { metadata[$0] != nil && hydrationSeen.insert($0).inserted }
        for id in hydrationIDs.prefix(Self.sessionLimit) {
            if Task.isCancelled || Date() >= deadline {
                messages.append("Refresh time budget reached; remaining saved tasks will be available on a later refresh.")
                break
            }
            do {
                let response = try await fetch("thread/read", ["threadId": id, "includeTurns": false])
                guard let thread = response["thread"] as? [String: Any],
                      CodexActivityParser.string(thread["id"]) == id else { failures += 1; continue }
                if let expected = attachmentOwners[id],
                   CodexActivityParser.string(thread["attachedToThreadId"]) != expected {
                    failures += 1
                    messages.append("A side chat changed ownership during refresh; its saved observations were retained.")
                    continue
                }
                if ledger != nil, !goalReads.contains(id), !failedGoalReads.contains(id), !goalEndpointUnavailable {
                    do {
                        goals[id] = try Self.readGoalResult(try await fetch("thread/goal/get", ["threadId": id]), nativeID: id)
                        goalReads.insert(id)
                    } catch {
                        failedGoalReads.insert(id)
                        if Self.endpointUnavailable(error) { goalEndpointUnavailable = true }
                    }
                }
                // A saved task whose file, description and goal have not moved
                // has nothing new to read. Open goals are always read.
                if let ledger, goalReads.contains(id), goals[id]?.isOpen != true,
                   let fingerprint = CodexReadLedger.fingerprint(thread: thread, goal: goals[id]) {
                    if saved.contains("codex:\(id)"), ledger.isUnchanged(id, fingerprint: fingerprint) {
                        hydrated.insert(id)
                        if let path = CodexActivityParser.string(thread["path"]) { unchangedPaths["codex:\(id)"] = path }
                        continue
                    }
                    fingerprints[id] = fingerprint
                }
                var rawTurns: [[String: Any]] = []
                var nextCursor: String?
                var seenCursors = Set<String>()
                var historyComplete = false
                var warnings: [String] = []
                do {
                    if turnsEndpointUnavailable { throw ReadDeadline.unsupportedHistory }
                    repeat {
                        var params: [String: Any] = [
                            "threadId": id, "limit": min(20, Self.turnLimit - rawTurns.count),
                            "sortDirection": "desc", "itemsView": "summary",
                        ]
                        if let nextCursor { params["cursor"] = nextCursor }
                        let page = try await fetch("thread/turns/list", params)
                        let validated = try Self.readPage(page)
                        let records = validated.records
                        // We explicitly requested summary items. Older servers
                        // omit the discriminator; absence must not imply that
                        // an empty summary establishes zero prompts or tools.
                        rawTurns.append(contentsOf: records.prefix(Self.turnLimit - rawTurns.count).map { record in
                            var record = record
                            if record["itemsView"] == nil { record["itemsView"] = "summary" }
                            return record
                        })
                        nextCursor = validated.nextCursor
                        historyComplete = nextCursor == nil
                        if let nextCursor, !seenCursors.insert(nextCursor).inserted { break }
                        if records.isEmpty { break }
                    } while nextCursor != nil && rawTurns.count < Self.turnLimit
                } catch {
                    warnings.append("Turn history could not be fully loaded.")
                    if Self.endpointUnavailable(error) { turnsEndpointUnavailable = true }
                }
                if !historyComplete { warnings.append("Recent turn window only; session totals are partial.") }
                if goalEndpointUnavailable { failedGoalReads.insert(id) }
                if !goalReads.contains(id) && !failedGoalReads.contains(id) {
                    do {
                        goals[id] = try Self.readGoalResult(try await fetch("thread/goal/get", ["threadId": id]), nativeID: id)
                        goalReads.insert(id)
                    } catch {
                        failedGoalReads.insert(id)
                        if Self.endpointUnavailable(error) { goalEndpointUnavailable = true }
                    }
                }
                if failedGoalReads.contains(id) {
                    warnings.append("Goal state could not be refreshed.")
                    goals[id] = known.first { $0.nativeID == id }?.goal
                }
                if let path = CodexActivityParser.string(thread["path"]) { transcriptPaths[id] = path }
                if var session = CodexActivityParser.session(thread, turns: rawTurns, goal: goals[id],
                    telemetry: CodexActivityTranscript(), historyComplete: historyComplete, now: now, warnings: warnings) {
                    let listed = CodexModelBackend.reported(metadata[id]?["modelProvider"] ?? metadata[id]?["model_provider"])
                    if let read = session.codexBackend, let listed, read != listed {
                        session.codexBackend = .other
                        session.warnings.append("Conflicting model providers; excluded from Codex credit estimates.")
                    } else if session.codexBackend == nil {
                        session.codexBackend = listed ?? known.first { $0.nativeID == id }?.codexBackend
                    }
                    // An incomplete listing or goal read is tried again.
                    // So is work that is still going on.
                    if activeStates.contains(session.runtimeState) || warnings.contains(where: { $0.hasPrefix("Turn history") || $0.hasPrefix("Goal state") }) {
                        fingerprints[id] = nil
                        ledger?.forget(id)
                    }
                    sessions.append(session)
                    hydrated.insert(id)
                }
            } catch {
                failures += 1
                if Self.endpointUnavailable(error) { break }
            }
        }
        var queued = Set<String>()
        progress.deferredIDs = (progress.deferredIDs + orderedIDs)
            .filter { !hydrated.contains($0) && queued.insert($0).inserted }
        if progress.deferredIDs.count > 180 {
            progress.deferredIDs = Array(progress.deferredIDs.prefix(180))
            messages.append("Deferred-discovery capacity reached; history remains partial and later page cycles will revisit omitted tasks.")
        }
        // Complete inexpensive metadata discovery first. Heavy native logs must
        // not hide the goal's agent tree while its token details are imported.
        var pendingStepHistories = 0
        var nextBackfills: [String] = []
        for index in sessions.indices {
            if Date() >= deadline || Task.isCancelled {
                sessions[index].historyComplete = false
                sessions[index].warnings.append("Model and usage enrichment deferred by the refresh time budget.")
                pendingStepHistories += 1
                continue
            }
            let isGoal = sessions[index].goal?.isOpen == true
            let bytes = Self.transcriptWindow(path: transcriptPaths[sessions[index].nativeID],
                                              preferred: (isGoal ? 8 : (sessions[index].isChild ? 2 : 1)) * 1_024 * 1_024)
            let telemetry = CodexActivityTranscript.read(path: transcriptPaths[sessions[index].nativeID],
                deadline: min(deadline, Date().addingTimeInterval(isGoal || fingerprints[sessions[index].nativeID] != nil ? 1.5 : 0.3)), maximumBytes: UInt64(bytes))
            sessions[index] = CodexActivityParser.enrich(sessions[index], telemetry: telemetry)
            // Step identity must come from the file's own context, not its
            // moving tail or the thread's currently configured model. The
            // bounded reader resumes historical progress on later refreshes.
            let nativeID = sessions[index].nativeID
            let priority = isGoal || index == 0 || continuing.contains(nativeID)
            let steps = CodexModelStepReader.read(path: transcriptPaths[sessions[index].nativeID],
                deadline: min(deadline, Date().addingTimeInterval(priority ? 4 : 0.8)), priority: priority)
            let projectedTurnIDs = Set(sessions[index].turns.map(\.id))
            // An archive prefix alone doesn't prove the frame is intact.
            let path = transcriptPaths[nativeID]
            if (steps.finished || CodexRollout.resolve(path)?.hasSuffix(".zst") != true),
               let start = CodexStartContextReader.read(path: path, deadline: deadline) {
                sessions[index].startContext = sessions[index].startContext.map { $0.merging(start) } ?? start
            }
            sessions[index] = CodexActivityParser.enrichModelSteps(sessions[index], telemetry: steps, transcript: telemetry)
            // A valid server page does not prove the local archive was read.
            // A missing/replaced rollout must never authorize deleting turns.
            let rolloutTurnIDs = Set(steps.turns.keys.map { "codex:turn:" + $0 })
            if telemetry.scanTruncated || !steps.finished || steps.hitLimit ||
                projectedTurnIDs.isEmpty || projectedTurnIDs != rolloutTurnIDs {
                sessions[index].historyComplete = false
            }
            if !steps.finished || steps.hitLimit { pendingStepHistories += 1 }
            // Remember only a read that another pass could not improve on.
            if let fingerprint = fingerprints[nativeID], !telemetry.interrupted,
               !steps.hitDeadline, !steps.hitBudget, steps.finished || steps.hitLimit {
                ledger?.read(nativeID, fingerprint: fingerprint)
            }
            if (steps.hitDeadline || steps.hitBudget), steps.bytesRead > 0, !steps.hitLimit, nextBackfills.count < 3 {
                nextBackfills.append(nativeID)
            }
        }
        progress.backfills = nextBackfills
        if pendingStepHistories > 0 {
            messages.append("Model-step details are incomplete for \(pendingStepHistories) tasks. Counts are lower bounds; later refreshes can continue bounded scans.")
        }
        if failures > 0 { messages.append("\(failures) saved tasks could not be refreshed.") }
        if !failedGoalReads.isEmpty { messages.append("Some native goal states could not be read.") }
        messages.insert("Saved native tasks; live activity in other Codex hosts is not directly observed. Submission counts and tool metadata cover only observed records; human origin is unknown. Tool categories are inferred.", at: 0)
        let succeeded = listingSucceeded || !sessions.isEmpty || !unchangedPaths.isEmpty
        return ActivityCollection(sessions: sessions, health: ActivitySourceHealth(
            id: "codex-activity", status: succeeded ? "partial" : "unavailable", checkedAt: now,
            lastSuccessAt: succeeded ? now : nil, message: Array(Set(messages)).sorted().joined(separator: " ")
        ), accountUsage: accountUsage, sourceFiles: Dictionary((Array(unchangedPaths) + sessions.compactMap { session in
            transcriptPaths[session.nativeID].map { (key: session.id, value: $0) }
            // Observers follow only the logical live path, not a compressed
            // byte stream. Codex may restore it when a thread resumes.
        }).map { ($0.key, $0.value.hasSuffix(".jsonl.zst") ? String($0.value.dropLast(4)) : $0.value) },
        uniquingKeysWith: { first, _ in first }))
    }

    /// A short run can sit behind several megabytes of instructions, so a tail
    /// window would miss all of its tool calls. Read such files whole.
    static func transcriptWindow(path: String?, preferred: Int) -> Int {
        let whole = 8 * 1_024 * 1_024
        guard let path, let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int,
              size <= whole else { return preferred }
        return max(preferred, whole)
    }

    private enum ReadDeadline: String, LocalizedError {
        case exceeded = "Reporting refresh time budget reached."
        case unsupportedHistory = "Native turn history endpoint is unavailable."
        var errorDescription: String? { rawValue }
    }
    private static func rotated<T>(_ values: [T], offset: Int, limit: Int) -> [T] {
        guard !values.isEmpty, limit > 0 else { return [] }
        let start = max(0, offset) % values.count
        return (0 ..< min(limit, values.count)).map { values[(start + $0) % values.count] }
    }
    private static func endpointUnavailable(_ error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()
        return error is ReadDeadline || ["unknown method", "method not found", "unsupported", "not supported", "did not answer", "unrecognized request"]
            .contains { message.contains($0) }
    }
    private static func readGoalResult(_ result: [String: Any], nativeID: String) throws -> ActivityGoal? {
        if result["goal"] is NSNull { return nil }
        guard let value = CodexActivityParser.goal(result, nativeID: nativeID) else {
            throw CodexAppServerSession.RPCError(message: "Native goal response was missing required fields.")
        }
        return value
    }
    private static func readPage(_ result: [String: Any]) throws -> (records: [[String: Any]], nextCursor: String?) {
        guard let records = result["data"] as? [[String: Any]],
              records.allSatisfy({ CodexActivityParser.string($0["id"]).map { $0.utf8.count <= 4_096 } == true }) else {
            throw CodexAppServerSession.RPCError(message: "Native history response was missing required records or identities.")
        }
        let cursor = result["nextCursor"]
        guard cursor == nil || cursor is NSNull || CodexActivityParser.string(cursor).map({ $0.utf8.count <= 8_192 }) == true else {
            throw CodexAppServerSession.RPCError(message: "Native history response contained an invalid continuation cursor.")
        }
        return (records, CodexActivityParser.string(cursor))
    }
    static func reportingExecutable(_ command: String, desktopCandidates: [URL]? = nil) throws -> URL {
        // Desktop can write a newer history schema than a separately installed
        // npm CLI understands. Its own bundled reader preserves native lineage
        // (older readers can silently return zero descendants). Explicit user
        // executable configuration still takes precedence.
        if command == "codex" {
            let appRoots = [URL(fileURLWithPath: "/Applications", isDirectory: true),
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)]
            let candidates = desktopCandidates ?? appRoots.flatMap { root in
                ["ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                                 "Codex.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                                 "ChatGPT.app/Contents/Resources/codex",
                                 "Codex.app/Contents/Resources/codex"].map { root.appendingPathComponent($0) }
            }
            for candidate in candidates {
                if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            }
        }
        return try ExecutableLocator.resolve(command)
    }
}

/// Discovery progress only: opaque cursors and native IDs, never transcripts,
/// messages, credentials or provider execution. Each configured client keeps a
/// bounded in-memory work queue; process restart safely begins a new page cycle.
final class CodexDiscoveryPagination: @unchecked Sendable {
    struct Cursor: Sendable {
        var next: String?
        private var consumedHashes: [Int] = []
        init(next: String? = nil) { self.next = next }

        mutating func advance(consumed: String, next: String?) -> Bool {
            let hash = consumed.hashValue
            if !consumedHashes.contains(hash) { consumedHashes.append(hash) }
            if consumedHashes.count > 16 { consumedHashes.removeFirst(consumedHashes.count - 16) }
            guard let next else { self = .init(); return true }
            guard !consumedHashes.contains(next.hashValue) else { self = .init(); return false }
            self.next = next
            return true
        }
    }
    struct Snapshot: Sendable {
        struct OwnerPage: Sendable {
            var owner: String
            var cursor = Cursor()
        }
        fileprivate var revision: UInt64 = 0
        var allProviders = true
        var owners = Cursor()
        var attachments: [OwnerPage] = []
        var agentTrees: [OwnerPage] = []
        var root = Cursor()
        var descendants: [String: Cursor] = [:]
        private var descendantOrder: [String] = []
        var priorityOffset = 0
        var knownOffset = 0
        var goalOffset = 0
        var deferredOffset = 0
        var deferredIDs: [String] = []
        var backfills: [String] = []
        init() {}

        mutating func resetListCursors() {
            root = .init()
            owners = .init()
            attachments.removeAll()
            agentTrees.removeAll()
            descendants.removeAll()
            descendantOrder.removeAll()
        }

        mutating func rememberDescendants(_ cursor: Cursor, for id: String) {
            descendantOrder.removeAll { $0 == id }
            if cursor.next == nil { descendants.removeValue(forKey: id); return }
            descendants[id] = cursor
            descendantOrder.append(id)
            while descendantOrder.count > 32 {
                descendants.removeValue(forKey: descendantOrder.removeFirst())
            }
        }
    }
    private let lock = NSLock()
    private var progress = Snapshot()
    func snapshot() -> Snapshot { lock.lock(); defer { lock.unlock() }; return progress }
    func store(_ value: Snapshot) {
        lock.lock(); defer { lock.unlock() }
        // Overlapping app readers must not rewind a newer page cycle. The
        // reporting service normally coalesces them; this is a final safeguard.
        guard value.revision == progress.revision else { return }
        progress = value
        progress.revision &+= 1
    }

    private final class Pool: @unchecked Sendable {
        let lock = NSLock()
        var clients: [String: CodexDiscoveryPagination] = [:]
        var order: [String] = []
    }
    private static let pool = Pool()
    static func shared(for command: String) -> CodexDiscoveryPagination {
        let key = String(command.prefix(4_096))
        pool.lock.lock(); defer { pool.lock.unlock() }
        if let value = pool.clients[key] {
            pool.order.removeAll { $0 == key }; pool.order.append(key)
            return value
        }
        while pool.clients.count >= 16, let oldest = pool.order.first {
            pool.clients.removeValue(forKey: oldest); pool.order.removeFirst()
        }
        let value = CodexDiscoveryPagination()
        pool.clients[key] = value; pool.order.append(key)
        return value
    }
}

enum CodexActivityParser {
    static func string(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty else { return nil }
        return value
    }
    static func number(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber,
              CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite else { return nil }
        return value.doubleValue >= 0 ? value.doubleValue : nil
    }
    static func integer(_ value: Any?) -> Int? {
        guard let value = number(value), value < Double(Int.max), value.rounded(.towardZero) == value else { return nil }
        return Int(value)
    }
    static func duration(_ value: Any?) -> Double? {
        guard let value = number(value), value <= 253_402_300_799 else { return nil }
        return value
    }
    static func date(_ value: Any?) -> Date? {
        // Foundation accepts dates far beyond a usable calendar range. Such
        // values must not reach integer goal IDs or duration arithmetic.
        let maximum = 253_402_300_799.0 // End of year 9999.
        if let value = number(value), value <= maximum { return Date(timeIntervalSince1970: value) }
        guard let value = value as? String else { return nil }
        guard let date = ISO8601.date(value),
              (0...maximum).contains(date.timeIntervalSince1970) else { return nil }
        return date
    }
    static func account(_ result: [String: Any], now: Date) -> ActivityAccountUsage? {
        guard let summary = result["summary"] as? [String: Any] else { return nil }
        return ActivityAccountUsage(observedAt: now, lifetimeTokens: integer(summary["lifetimeTokens"]),
            peakDailyTokens: integer(summary["peakDailyTokens"]), longestRunningTurnSeconds: integer(summary["longestRunningTurnSec"]),
            currentStreakDays: integer(summary["currentStreakDays"]), longestStreakDays: integer(summary["longestStreakDays"]),
            daily: (result["dailyUsageBuckets"] as? [[String: Any]] ?? []).compactMap {
                guard let day = string($0["startDate"]), let tokens = integer($0["tokens"]) else { return nil }
                return ActivityAccountDay(date: day, tokens: tokens)
            }.sorted { $0.date < $1.date })
    }
    static func goal(_ result: [String: Any], nativeID: String) -> ActivityGoal? {
        guard let goal = result["goal"] as? [String: Any],
              let objective = string(goal["objective"]), let created = date(goal["createdAt"]),
              let updated = date(goal["updatedAt"]), let status = string(goal["status"]) else { return nil }
        return ActivityGoal(id: "codex:goal:\(nativeID):\(Int(created.timeIntervalSince1970))", sessionID: "codex:\(nativeID)",
            objective: TraceRedactor.redact(objective, maximumCharacters: 2_000), status: status, createdAt: created, updatedAt: updated,
            providerTimeSeconds: duration(goal["timeUsedSeconds"]), tokensUsed: integer(goal["tokensUsed"]), tokenBudget: integer(goal["tokenBudget"]))
    }
    static func session(_ thread: [String: Any], turns rawTurns: [[String: Any]], goal: ActivityGoal?, telemetry: CodexActivityTranscript,
                        historyComplete: Bool, now: Date, warnings: [String] = []) -> ActivitySession? {
        guard let id = string(thread["id"]), let created = date(thread["createdAt"]), let updated = date(thread["updatedAt"]) else { return nil }
        var warnings = warnings
        let source = thread["source"] as? [String: Any]
        let subagent = (source?["subAgent"] ?? source?["subagent"]) as? [String: Any]
        let spawn = subagent?["thread_spawn"] as? [String: Any]
        let parent = string(thread["parentThreadId"]) ?? string(spawn?["parent_thread_id"])
        if string(thread["attachedToThreadId"]) != nil {
            warnings.append("Attached side chat. Attachment alone does not indicate a spawned agent.")
        }
        let agentLabel = string(spawn?["agent_path"]).map { URL(fileURLWithPath: $0).lastPathComponent.replacingOccurrences(of: "_", with: " ") }
        if string(thread["forkedFromId"]) != nil { warnings.append("Forked conversation: inherited turns share their original evidence IDs.") }
        let state = (thread["status"] as? [String: Any]).flatMap { string($0["type"]) } ?? string(thread["status"]) ?? "unknown"
        if state == "notLoaded" { warnings.append("Not loaded in the reporting helper; activity in the native app is unknown.") }
        var seen = Set<String>()
        let turns = rawTurns.compactMap { turn($0, telemetry: telemetry) }.filter { seen.insert($0.id).inserted }
            .sorted { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }
        var value = ActivitySession(id: "codex:\(id)", provider: .codex, nativeID: id,
            title: TraceRedactor.redact(string(thread["name"]) ?? agentLabel ?? string(thread["agentNickname"]) ?? goal.map { String($0.objective.prefix(100)) } ?? "Codex \(id.prefix(8))", maximumCharacters: 180),
            projectPath: string(thread["cwd"]), createdAt: created, updatedAt: updated, observedAt: now, runtimeState: state,
            parentSessionID: parent.map { "codex:\($0)" },
            models: Array(Set(turns.compactMap(\.model))).sorted(), efforts: Array(Set(turns.compactMap(\.effort))).sorted(),
            goal: goal, turns: turns, historyComplete: historyComplete, source: "codex-app-server/1", warnings: warnings)
        // Codex notes the repository a thread started in. Only its normalised name is kept: a remote can carry a token.
        value.repositoryOrigin = RepositoryOrigin.normalize(string((thread["gitInfo"] as? [String: Any])?["originUrl"]))
        value.codexBackend = CodexModelBackend.reported(thread["modelProvider"] ?? thread["model_provider"])
        return value
    }
    static func turn(_ raw: [String: Any], telemetry: CodexActivityTranscript = CodexActivityTranscript()) -> ActivityTurn? {
        guard let id = string(raw["id"]) else { return nil }
        let native = telemetry.turns[id]
        let items = raw["items"] as? [[String: Any]] ?? []
        let full = string(raw["itemsView"]) == nil || string(raw["itemsView"]) == "full"
        var seen = Set<String>(), tools = 0, prompts = 0
        var categories: [String: Int] = [:]
        var artifacts: [ActivityArtifact] = []
        var skills: [ActivitySkillUse] = []
        let toolTypes = Set(["commandExecution", "fileChange", "mcpToolCall", "dynamicToolCall", "collabAgentToolCall", "webSearch", "imageView", "imageGeneration", "sleep"])
        for (index, item) in items.enumerated() {
            let itemID = string(item["id"]) ?? "index:\(index)"
            guard seen.insert(itemID).inserted else { continue }
            let type = string(item["type"]) ?? "unknown"
            if type == "userMessage" { prompts += 1 }
            if toolTypes.contains(type) { tools += 1 }
            if let category = category(item) { categories[category, default: 0] += 1 }
            skills += skillUses(item, itemID: itemID) { nil }
            if type == "fileChange" {
                for (offset, change) in (item["changes"] as? [[String: Any]] ?? []).enumerated() {
                    guard let path = string(change["path"]) else { continue }
                    artifacts.append(ActivityArtifact(id: "codex:item:\(itemID):\(offset)", path: TraceRedactor.redact(path, maximumCharacters: 1_024),
                        kind: (change["kind"] as? [String: Any]).flatMap { string($0["type"]) } ?? string(change["kind"]) ?? "file",
                        status: string(item["status"]) ?? "observed"))
                }
            } else if type == "imageGeneration", let path = string(item["savedPath"]) {
                artifacts.append(ActivityArtifact(id: "codex:item:\(itemID)", path: TraceRedactor.redact(path, maximumCharacters: 1_024), kind: "image", status: string(item["status"]) ?? "observed"))
            }
        }
        let start = date(raw["startedAt"]) ?? native?.startedAt
        let end = date(raw["completedAt"]) ?? native?.completedAt
        let duration = number(raw["durationMs"]).flatMap { Self.duration($0 / 1_000) }
            ?? (start != nil && end != nil && end! >= start! ? end!.timeIntervalSince(start!) : nil)
        if !full, let native {
            categories = native.observedCategories
            artifacts = native.artifacts.values.sorted { $0.id < $1.id }
        }
        // Full item views establish a measured list; transcript records add
        // timestamps for the same item IDs.
        let nativeSkills = native.map { Array($0.skills.values) } ?? []
        let skillList: [ActivitySkillUse]? = full || native?.beganInWindow == true ? skills.mergingSkillUses(nativeSkills) : (nativeSkills.isEmpty ? nil : nativeSkills.mergingSkillUses([]))
        var value = ActivityTurn(id: "codex:turn:\(id)", startedAt: start, completedAt: end, durationSeconds: duration,
            status: string(raw["status"]) ?? "unknown",
            promptCount: full ? prompts : [prompts > 0 ? prompts : nil, native?.observedPromptCount].compactMap { $0 }.max(), humanPromptCount: nil,
            toolCount: full ? tools : native?.observedToolCount, model: native?.model, effort: native?.effort,
            usage: native?.usage ?? TokenUsage(), categories: categories, artifacts: artifacts, skills: skillList)
        if let failure = native?.failure { value.status = "failed"; value.failure = failure }
        value.usageIsPartial = telemetry.usageIsPartial(for: id, status: value.status)
        return value
    }
    static func enrich(_ value: ActivitySession, telemetry: CodexActivityTranscript) -> ActivitySession {
        var session = value
        session.warnings.append(contentsOf: telemetry.warnings)
        for index in session.turns.indices {
            let id = String(session.turns[index].id.dropFirst("codex:turn:".count))
            guard let native = telemetry.turns[id] else { continue }
            session.turns[index].model = native.model
            session.turns[index].effort = native.effort
            if let failure = native.failure { session.turns[index].status = "failed"; session.turns[index].failure = failure }
            session.turns[index].usage = native.usage
            session.turns[index].usageIsPartial = telemetry.usageIsPartial(for: id, status: session.turns[index].status)
            if native.beganInWindow {
                session.turns[index].promptCount = [session.turns[index].promptCount, native.observedPromptCount].compactMap { $0 }.max()
                session.turns[index].toolCount = native.observedToolCount
            }
            session.turns[index].categories = native.observedCategories
            session.turns[index].artifacts = native.artifacts.values.sorted { $0.id < $1.id }
            let nativeSkills = Array(native.skills.values)
            if let known = session.turns[index].skills { session.turns[index].skills = known.mergingSkillUses(nativeSkills) }
            else if native.beganInWindow || !nativeSkills.isEmpty { session.turns[index].skills = nativeSkills.mergingSkillUses([]) }
        }
        session.models = Array(Set(session.turns.compactMap(\.model))).sorted()
        session.efforts = Array(Set(session.turns.compactMap(\.effort))).sorted()
        if session.turns.contains(where: { $0.usageIsPartial == true }) {
            session.warnings.append("Some turn usage is a lower bound from incomplete transcript coverage.")
        }
        return session
    }
    /// Codex loads a skill by reading its SKILL.md. Only the skill folder and
    /// path are kept; the command line is discarded after classification.
    /// The timestamp is parsed only when a skill was found: most items aren't.
    static func skillUses(_ item: [String: Any], itemID: String, timestamp: () -> Date?) -> [ActivitySkillUse] {
        let type = string(item["type"]).map { $0.prefix(1).lowercased() + $0.dropFirst() }
        var references: [(name: String, path: String, trigger: ActivitySkillUse.Trigger)] = []
        if type == "commandExecution" {
            let command = item["command"] as? String ?? (item["command"] as? [String])?.joined(separator: " ") ?? ""
            let found = SkillReference.references(inCommand: command)
            references = found.reads.map { ($0.name, $0.path, .read) } + found.edits.map { ($0.name, $0.path, .edit) }
        } else if type == "fileChange" {
            let paths = (item["changes"] as? [[String: Any]] ?? []).compactMap { string($0["path"]) }
            references = SkillReference.edits(inPaths: paths).map { ($0.name, $0.path, .edit) }
        }
        guard !references.isEmpty else { return [] }
        let time = timestamp()
        return references.enumerated().map { offset, reference in
            ActivitySkillUse(id: "codex:item:\(itemID):skill:\(offset)", name: reference.name, trigger: reference.trigger,
                             path: TraceRedactor.redact(reference.path, maximumCharacters: 1_024), timestamp: time)
        }
    }

    static func category(_ item: [String: Any]) -> String? {
        switch string(item["type"]) {
        case "fileChange": return "implementation"
        case "webSearch": return "research"
        case "enteredReviewMode": return "review"
        case "collabAgentToolCall": return "coordination"
        case "mcpToolCall", "dynamicToolCall": return string(item["tool"] ?? item["name"]).flatMap(ToolCatalog.category) ?? "other"
        case "imageView": return "inspection"
        case "imageGeneration": return "implementation"
        case "sleep": return "coordination"
        case "commandExecution":
            // Examined only to say what the command was for, never kept.
            if let arguments = item["command"] as? [String] {
                return CommandClassifier.category(arguments: arguments) ?? "other tools"
            }
            return CommandClassifier.category(command: string(item["command"]) ?? "") ?? "other tools"
        default: return nil
        }
    }
}

/// Reads only the known rollout returned by app-server. No credential files,
/// prompt text, tool arguments, outputs, or hidden reasoning enter this model.
struct CodexActivityTranscript {
    struct Turn {
        var model: String?
        var effort: String?
        var failure: ActivityTurnFailure?
        var startedAt: Date?
        var completedAt: Date?
        var usage = TokenUsage()
        var beganInWindow = false
        var completedInWindow = false
        var usageHasGaps = false
        var promptIDs = Set<String>()
        var toolIDs = Set<String>()
        var itemIDs = Set<String>()
        /// Tool calls recorded only as response items, by call ID, with their category.
        var wrapperCalls: [String: String] = [:]
        var categories: [String: Int] = [:]
        var artifacts: [String: ActivityArtifact] = [:]
        var skills: [String: ActivitySkillUse] = [:]
        // Older native history modes omit message/tool events. An empty set
        // cannot establish an authoritative zero without a full API item view.
        var observedPromptCount: Int? { beganInWindow && !promptIDs.isEmpty ? promptIDs.count : nil }
        var observedToolCount: Int? {
            let count = toolIDs.isEmpty ? wrapperCalls.count : toolIDs.count
            return beganInWindow && count > 0 ? count : nil
        }
        /// Some Codex versions record a tool run only as an `exec` wrapper.
        /// Used only when the turn has no item records, so nothing counts twice.
        var observedCategories: [String: Int] {
            guard toolIDs.isEmpty else { return categories }
            return wrapperCalls.values.reduce(into: categories) { $0[$1, default: 0] += 1 }
        }
    }
    var turns: [String: Turn] = [:]
    var warnings: [String] = []
    /// A time budget or I/O failure, unlike a property of the file, can end differently next time.
    var interrupted = false
    /// A budget stop, malformed relevant record, oversized line, or I/O error
    /// makes completeness unprovable, even if some closed turns were seen.
    var scanTruncated = false
    private var currentTurn: String?
    private var observedUsageTotals = Set<Int>()
    private var previousTotal: Int?

    // Ignore bulky model messages, tool output, and hidden reasoning before
    // JSON decoding. Only reporting events, per-turn context, and user-message
    // IDs are relevant.
    private static let relevantMarkers: [Data] = [
        "\"turn_context\"", "\"task_started\"", "\"task_complete\"", "\"token_count\"", "\"CommandExecution\"", "\"FileChange\"",
        "\"McpToolCall\"", "\"DynamicToolCall\"", "\"CollabAgentToolCall\"", "\"WebSearch\"", "\"ImageGeneration\"", "\"ImageView\"",
        "\"Sleep\"", "\"EnteredReviewMode\"", "\"custom_tool_call\"", "\"function_call\"", "\"role\":\"user\"", "\"role\": \"user\"",
    ].map { Data($0.utf8) }

    /// Parsed transcripts keyed by path, size, modification date and byte
    /// window. The Hub refreshes every minute while it is open; an unchanged
    /// file then costs one `stat` instead of a full re-read. Only scans that
    /// finished inside their time budget are kept, since a budget stop depends
    /// on timing rather than on the file.
    private static let cache = TranscriptCache()

    static func read(path: String?, deadline: Date = Date().addingTimeInterval(10), maximumBytes: UInt64 = 8 * 1_024 * 1_024) -> CodexActivityTranscript {
        var result = CodexActivityTranscript()
        guard let file = try? CodexRollout(path, deadline: deadline) else {
            result.scanTruncated = true; result.interrupted = true
            result.warnings.append("Per-turn model and usage transcript is unavailable."); return result
        }
        let key = TranscriptCache.Key(path: file.path, size: file.size,
            modified: Date(timeIntervalSince1970: TimeInterval(file.stamp.modified.tv_sec)),
            maximumBytes: maximumBytes, stamp: file.stamp)
        if let cached = cache.value(for: key) { return cached }
        var hitDeadline = false, failed = false
        do {
            let length = file.size
            let start = length > maximumBytes ? length - maximumBytes : 0
            try file.seek(toOffset: start)
            var buffer = Data(), skipFirst = start > 0, oversized = false
            if start > 0 { result.warnings.append("Large transcript: model and token coverage is limited to its most recent \(maximumBytes / 1_024 / 1_024) MiB.") }
            while let chunk = try file.read(upToCount: 65_536), !chunk.isEmpty {
                if Date() >= deadline || Task.isCancelled {
                    result.warnings.append("Transcript scan reached the refresh time budget; usage coverage is partial.")
                    result.scanTruncated = true
                    hitDeadline = true
                    break
                }
                buffer.append(chunk)
                // Walk complete lines with a cursor and drop them once per
                // chunk; removing each line from the front would move the
                // rest of the buffer every time.
                var cursor = buffer.startIndex
                while let newline = buffer[cursor...].firstIndex(of: 10) {
                    let line = buffer[cursor ..< newline]
                    cursor = buffer.index(after: newline)
                    if skipFirst || oversized { skipFirst = false; oversized = false; continue }
                    if relevantMarkers.contains(where: { line.range(of: $0) != nil }) {
                        if let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { result.consume(object) }
                        else { result.scanTruncated = true }
                    }
                }
                if cursor > buffer.startIndex { buffer.removeSubrange(buffer.startIndex ..< cursor) }
                if buffer.count > 2 * 1_024 * 1_024 {
                    buffer.removeAll(keepingCapacity: true); oversized = true; result.scanTruncated = true
                }
            }
            // A trailing partial JSONL line belongs to the next refresh.
            if !buffer.isEmpty { result.scanTruncated = true }
        } catch CodexRollout.Failure.interrupted {
            hitDeadline = true
            result.scanTruncated = true
            result.warnings.append("Transcript scan reached the refresh time budget; usage coverage is partial.")
        } catch {
            failed = true
            result.scanTruncated = true
            result.warnings.append("Native transcript could not be completely read.")
        }
        if file.compressed && (hitDeadline || failed || !file.isCurrent()) {
            return CodexActivityTranscript(warnings: ["Compressed history could not be fully checked; saved evidence is retained."], interrupted: true, scanTruncated: true)
        }
        result.interrupted = hitDeadline || failed || !file.isCurrent()
        if !result.interrupted { cache.store(result, for: key) }
        return result
    }

    func usageIsPartial(for turnID: String, status: String) -> Bool? {
        guard let turn = turns[turnID], turn.usage.provenance != .unavailable else { return nil }
        let isClosed = ["completed", "failed", "interrupted"].contains(status)
        return scanTruncated || turn.usageHasGaps || !turn.beganInWindow || !turn.completedInWindow
            || turn.startedAt == nil || turn.completedAt == nil || !isClosed
    }

    mutating func consume(_ root: [String: Any]) {
        guard let payload = root["payload"] as? [String: Any] else { return }
        let type = root["type"] as? String
        if type == "turn_context", let id = CodexActivityParser.string(payload["turn_id"]) {
            currentTurn = id
            var turn = turns[id] ?? Turn()
            turn.model = CodexActivityParser.string(payload["model"]) ?? turn.model
            let settings = (payload["collaboration_mode"] as? [String: Any])?["settings"] as? [String: Any]
            turn.effort = CodexActivityParser.string(payload["effort"]) ?? CodexActivityParser.string(settings?["reasoning_effort"]) ?? turn.effort
            turns[id] = turn
        } else if type == "event_msg" {
            switch payload["type"] as? String {
            case "task_started":
                guard let id = CodexActivityParser.string(payload["turn_id"]) else { return }
                currentTurn = id
                var turn = turns[id] ?? Turn()
                turn.startedAt = CodexActivityParser.date(payload["started_at"]) ?? turn.startedAt
                turn.beganInWindow = true
                turns[id] = turn
            case "task_complete":
                guard let id = CodexActivityParser.string(payload["turn_id"]) ?? currentTurn else { return }
                var turn = turns[id] ?? Turn()
                turn.startedAt = CodexActivityParser.date(payload["started_at"]) ?? turn.startedAt
                turn.completedAt = CodexActivityParser.date(payload["completed_at"]) ?? turn.completedAt
                turn.completedInWindow = true
                turn.failure = ActivityTurnFailure.reported(payload["error"])
                turns[id] = turn
                currentTurn = nil
            case "item_completed":
                guard let id = CodexActivityParser.string(payload["turn_id"]) ?? currentTurn,
                      let item = payload["item"] as? [String: Any] else { return }
                recordItem(item, turnID: id, timestamp: root["timestamp"])
            case "token_count":
                guard let id = currentTurn, let info = payload["info"] as? [String: Any] else { return }
                guard let last = info["last_token_usage"] as? [String: Any],
                      let cumulative = info["total_token_usage"] as? [String: Any],
                      let total = CodexActivityParser.integer(cumulative["total_tokens"]) else {
                    var turn = turns[id] ?? Turn(); turn.usageHasGaps = true; turns[id] = turn
                    return
                }
                // A repeated cumulative total cannot represent additional
                // consumption, even if resumed history fills in new metadata
                // or changes timestamps. Never add the same increment twice.
                guard observedUsageTotals.insert(total).inserted else { return }
                if let previousTotal, total < previousTotal {
                    let warning = "Cumulative token counter reset; ambiguous later measurements were excluded."
                    if !warnings.contains(warning) { warnings.append(warning) }
                    var turn = turns[id] ?? Turn(); turn.usageHasGaps = true; turns[id] = turn
                    return
                }
                var turn = turns[id] ?? Turn()
                let parsed = Self.usage(last)
                let advance = previousTotal.map { total - $0 }
                previousTotal = total
                guard let lastTotal = parsed.total, lastTotal <= total,
                      advance.map({ lastTotal <= $0 }) ?? true else {
                    // An impossible increment must not inflate totals. Keep
                    // earlier receipts and explicitly mark missing coverage.
                    turn.usageHasGaps = true
                    turns[id] = turn
                    return
                }
                if let advance, advance != lastTotal { turn.usageHasGaps = true }
                turn.usage = Self.add(turn.usage, parsed)
                turns[id] = turn
            default: break
            }
        } else if type == "response_item", ["custom_tool_call", "function_call"].contains(payload["type"] as? String),
                  let name = payload["name"] as? String, let id = currentTurn,
                  let callID = CodexActivityParser.string(payload["call_id"]) {
            var turn = turns[id] ?? Turn()
            turn.wrapperCalls[callID] = name == "exec" ? ToolCatalog.wrapperCategory(payload["input"] as? String ?? "")
                : ToolCatalog.category(name) ?? "other"
            turns[id] = turn
        } else if type == "response_item", payload["type"] as? String == "message",
                  payload["role"] as? String == "user", let id = currentTurn,
                  let itemID = CodexActivityParser.string(payload["id"]) {
            var turn = turns[id] ?? Turn()
            turn.promptIDs.insert(itemID)
            turns[id] = turn
        }
    }

    private mutating func recordItem(_ raw: [String: Any], turnID: String, timestamp: Any? = nil) {
        guard let itemID = CodexActivityParser.string(raw["id"]), let rawType = CodexActivityParser.string(raw["type"]) else { return }
        let type = rawType.prefix(1).lowercased() + rawType.dropFirst()
        let tools = Set(["commandExecution", "fileChange", "mcpToolCall", "dynamicToolCall", "collabAgentToolCall", "webSearch", "imageView", "imageGeneration", "sleep"])
        guard tools.contains(type) || type == "enteredReviewMode" else { return }
        var turn = turns[turnID] ?? Turn()
        guard turn.itemIDs.insert(itemID).inserted else { return }
        if tools.contains(type) { turn.toolIDs.insert(itemID) }
        var item: [String: Any] = ["id": itemID, "type": type]
        // Commands are examined only to infer a category, then discarded.
        item["command"] = raw["command"]
        item["tool"] = raw["tool"] ?? raw["name"]
        if let category = CodexActivityParser.category(item) { turn.categories[category, default: 0] += 1 }
        for use in CodexActivityParser.skillUses(raw, itemID: itemID, timestamp: { CodexActivityParser.date(timestamp) }) { turn.skills[use.id] = use }
        let status = CodexActivityParser.string(raw["status"])?.lowercased() ?? "observed"
        if type == "fileChange" {
            for (offset, change) in (raw["changes"] as? [[String: Any]] ?? []).enumerated() {
                guard let path = CodexActivityParser.string(change["path"]) else { continue }
                let artifactID = "codex:item:\(itemID):\(offset)"
                turn.artifacts[artifactID] = ActivityArtifact(id: artifactID, path: TraceRedactor.redact(path, maximumCharacters: 1_024), status: status)
            }
        } else if type == "imageGeneration", let path = CodexActivityParser.string(raw["saved_path"] ?? raw["savedPath"]) {
            let artifactID = "codex:item:\(itemID)"
            turn.artifacts[artifactID] = ActivityArtifact(id: artifactID, path: TraceRedactor.redact(path, maximumCharacters: 1_024), kind: "image", status: status)
        }
        turns[turnID] = turn
    }

    static func usage(_ value: [String: Any]) -> TokenUsage {
        let input = CodexActivityParser.integer(value["input_tokens"])
        let output = CodexActivityParser.integer(value["output_tokens"])
        let reported = CodexActivityParser.integer(value["total_tokens"])
        let derived: Int?
        if let input, let output {
            let (total, overflow) = input.addingReportingOverflow(output)
            derived = overflow ? nil : total
        } else { derived = nil }
        return TokenUsage(input: input, output: output, cachedInput: CodexActivityParser.integer(value["cached_input_tokens"]),
            cacheWriteInput: CodexActivityParser.integer(value["cache_write_input_tokens"]), reasoning: CodexActivityParser.integer(value["reasoning_output_tokens"]),
            total: reported ?? derived, provenance: reported == nil ? .derived : .providerReported)
    }
    private static func add(_ a: TokenUsage, _ b: TokenUsage) -> TokenUsage {
        if a.provenance == .unavailable { return b }
        func sum(_ a: Int?, _ b: Int?) -> Int? {
            guard let a, let b else { return nil }
            let (value, overflow) = a.addingReportingOverflow(b)
            return overflow ? nil : value
        }
        return TokenUsage(input: sum(a.input, b.input), output: sum(a.output, b.output), cachedInput: sum(a.cachedInput, b.cachedInput),
            cacheWriteInput: sum(a.cacheWriteInput, b.cacheWriteInput), reasoning: sum(a.reasoning, b.reasoning), total: sum(a.total, b.total),
            provenance: a.provenance == .derived || b.provenance == .derived ? .derived : .providerReported)
    }
}

/// Bounded, thread-safe memo for `CodexActivityTranscript.read`.
final class TranscriptCache: @unchecked Sendable {
    struct Key: Hashable {
        var path: String
        var size: UInt64
        var modified: Date
        var maximumBytes: UInt64
        var stamp: CodexRollout.Stamp? = nil
    }
    struct Diagnostics: Equatable {
        var entryCount: Int
        /// A conservative retention weight, not a measurement of process RSS.
        var estimatedCostBytes: UInt64
        var maximumEntryCount: Int
        var maximumEstimatedCostBytes: UInt64
    }
    private struct Entry {
        var key: Key
        var value: CodexActivityTranscript
        var cost: UInt64
    }
    private let lock = NSLock()
    /// One parsed window per path. Changing file metadata or read-window size
    /// replaces its prior variant rather than keeping another large parse.
    private var entries: [String: Entry] = [:]
    private var leastRecentFirst: [String] = []
    private var estimatedCostBytes: UInt64 = 0
    private let limit: Int
    private let maximumEstimatedCostBytes: UInt64

    init(limit: Int = 256, maximumEstimatedCostBytes: UInt64 = 48 * 1_024 * 1_024) {
        self.limit = max(0, limit)
        self.maximumEstimatedCostBytes = maximumEstimatedCostBytes
    }

    func value(for key: Key) -> CodexActivityTranscript? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries[key.path], entry.key == key else { return nil }
        touch(key.path)
        return entry.value
    }

    func store(_ value: CodexActivityTranscript, for key: Key) {
        let cost = Self.retentionWeight(value, key: key)
        lock.lock(); defer { lock.unlock() }
        remove(key.path)
        // A single oversized parse remains usable by its caller but is not
        // cached. It must not flush unrelated useful entries either.
        guard limit > 0, cost <= maximumEstimatedCostBytes else { return }
        while entries.count >= limit || cost > maximumEstimatedCostBytes - estimatedCostBytes {
            guard let oldest = leastRecentFirst.first else { break }
            remove(oldest)
        }
        entries[key.path] = Entry(key: key, value: value, cost: cost)
        leastRecentFirst.append(key.path)
        estimatedCostBytes += cost
    }

    func diagnostics() -> Diagnostics {
        lock.lock(); defer { lock.unlock() }
        return Diagnostics(entryCount: entries.count, estimatedCostBytes: estimatedCostBytes,
            maximumEntryCount: limit, maximumEstimatedCostBytes: maximumEstimatedCostBytes)
    }

    /// Called only while locked. The small count cap keeps order maintenance
    /// bounded; no historical capacity-sized purge is needed.
    private func touch(_ path: String) {
        if let index = leastRecentFirst.firstIndex(of: path) { leastRecentFirst.remove(at: index) }
        leastRecentFirst.append(path)
    }

    private func remove(_ path: String) {
        guard let removed = entries.removeValue(forKey: path) else { return }
        estimatedCostBytes -= removed.cost
        if let index = leastRecentFirst.firstIndex(of: path) { leastRecentFirst.remove(at: index) }
    }

    /// Weighs what is kept, not what was read: model and tool output is dropped
    /// while parsing, and counting it left room for only a handful of the files
    /// each refresh reads. Not an allocator or resident-memory measurement.
    private static func retentionWeight(_ value: CodexActivityTranscript, key: Key) -> UInt64 {
        var parsed: UInt64 = 4_096
        func add(_ count: Int, bytesEach: UInt64 = 1) {
            let product = UInt64(max(0, count)).multipliedReportingOverflow(by: bytesEach)
            let sum = parsed.addingReportingOverflow(product.partialValue)
            parsed = product.overflow || sum.overflow ? .max : sum.partialValue
        }
        add(key.path.utf8.count)
        for warning in value.warnings { add(warning.utf8.count); add(1, bytesEach: 48) }
        for (id, turn) in value.turns {
            add(1, bytesEach: UInt64(MemoryLayout<CodexActivityTranscript.Turn>.stride) + 128)
            add(id.utf8.count); add(turn.model?.utf8.count ?? 0); add(turn.effort?.utf8.count ?? 0)
            for identifiers in [turn.promptIDs, turn.toolIDs, turn.itemIDs] {
                add(identifiers.count, bytesEach: 64)
                for identifier in identifiers { add(identifier.utf8.count) }
            }
            add(turn.categories.count, bytesEach: 64)
            for category in turn.categories.keys { add(category.utf8.count) }
            for (artifactID, artifact) in turn.artifacts {
                add(1, bytesEach: 256)
                for text in [artifactID, artifact.id, artifact.path, artifact.kind, artifact.status] { add(text.utf8.count) }
            }
            for (useID, use) in turn.skills {
                add(1, bytesEach: 192)
                for text in [useID, use.name, use.path ?? ""] { add(text.utf8.count) }
            }
        }
        return max(16 * 1_024, parsed)
    }
}
