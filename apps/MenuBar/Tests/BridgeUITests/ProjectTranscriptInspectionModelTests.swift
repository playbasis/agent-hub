import Darwin
import Foundation
import SwiftUI
import XCTest
@testable import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

private actor TranscriptReadGate {
    private var waiters: [Int: CheckedContinuation<ProjectTranscriptInspectionModel.Page, Never>] = [:]
    private var next = 0
    private let started: [XCTestExpectation]

    init(_ started: [XCTestExpectation]) { self.started = started }

    func read() async -> ProjectTranscriptInspectionModel.Page {
        let index = next
        next += 1
        return await withCheckedContinuation { register(index, $0) }
    }

    private func register(_ index: Int, _ continuation: CheckedContinuation<ProjectTranscriptInspectionModel.Page, Never>) {
        waiters[index] = continuation
        if started.indices.contains(index) { started[index].fulfill() }
    }

    func finish(_ index: Int, _ page: ProjectTranscriptInspectionModel.Page) {
        waiters.removeValue(forKey: index)?.resume(returning: page)
    }
}

private final class TranscriptProfileSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var profiles: [ProjectProfileStore.Loaded]
    init(_ profiles: [ProjectProfileStore.Loaded]) { self.profiles = profiles }
    func load() -> ProjectProfileStore.Loaded {
        lock.lock(); defer { lock.unlock() }
        return profiles.isEmpty ? .init(profiles: [:], problems: [:]) : profiles.removeFirst()
    }
}

final class ProjectTranscriptInspectionModelTests: XCTestCase {
    private typealias Model = ProjectTranscriptInspectionModel
    private typealias Inspector = ProjectMemoryTranscriptInspection
    private let session = UUID(uuidString: "00000000-0000-4000-8000-000000000082")!

    private func profile(project: String = "/pilot", memory: String = "pilot", digest: String? = nil) -> ProjectProfile {
        var profile = ProjectProfile(schema: ProjectProfile.schemaName, project: project, name: "Synthetic", production: [])
        profile.memoryProjectID = memory
        profile.transcriptApprovals = [.init(id: "local-notes", provider: .codex, sessionID: session,
            path: "/private/tmp/example.jsonl", firstRecordDigest: digest ?? String(repeating: "a", count: 64))]
        return profile
    }

    private func selection(_ profile: ProjectProfile) throws -> Model.Selection {
        try XCTUnwrap(.init(profile: profile, approvalID: "local-notes"))
    }

    private func reading(_ state: Inspector.State) -> Model.Page {
        .reading(.init(state: state, provider: nil, nativeSessionID: nil, mentions: [], unreadableRecords: 0, cursor: nil))
    }

    @MainActor
    func testReadRequiresCurrentSelectionAndDoesNotOverlap() async throws {
        let active = try selection(profile()), old = try selection(profile(project: "/old"))
        let begun = expectation(description: "read started"), gate = TranscriptReadGate([begun])
        let model = Model { _, _ in await gate.read() }
        XCTAssertNil(model.readNext(for: active), "Selecting a project is not a read request.")
        model.select(active)
        XCTAssertNil(model.readNext(for: old), "A stale action cannot change the selected project.")
        let work = try XCTUnwrap(model.readNext(for: active))
        await fulfillment(of: [begun], timeout: 2)
        XCTAssertNil(model.readNext(for: active), "Repeated activation cannot duplicate a read.")
        await gate.finish(0, reading(.caughtUp))
        await work.value
        XCTAssertEqual(model.page, reading(.caughtUp))
        XCTAssertFalse(model.pending)
    }

    @MainActor
    func testRevocationAndReadditionDiscardTheOldLifetime() async throws {
        let scope = try selection(profile())
        let started = expectation(description: "old read started")
        let newest = expectation(description: "new read started")
        let gate = TranscriptReadGate([started, newest])
        let model = Model { _, _ in await gate.read() }
        model.select(scope)
        let old = try XCTUnwrap(model.readNext(for: scope))
        await fulfillment(of: [started], timeout: 2)
        model.select(nil)
        XCTAssertFalse(model.pending)
        XCTAssertNil(model.page)
        model.select(scope)
        let current = try XCTUnwrap(model.readNext(for: scope))
        await fulfillment(of: [newest], timeout: 2)
        await gate.finish(1, reading(.awaitingLine))
        await current.value
        await gate.finish(0, reading(.caughtUp))
        await old.value
        XCTAssertEqual(model.page, reading(.awaitingLine))
    }

    @MainActor
    func testSourceFailuresRequireReviewInsteadOfStartingOver() async throws {
        let scope = try selection(profile())
        let model = Model { _, _ in
            .reading(.init(state: .changed, provider: nil, nativeSessionID: nil, mentions: [], unreadableRecords: 0, cursor: nil))
        }
        model.select(scope)
        await model.readNext(for: scope)?.value
        XCTAssertEqual(model.page, reading(.changed))
        XCTAssertTrue(model.notes.isEmpty)
        XCTAssertNil(model.readNext(for: scope))
        model.select(try selection(profile(digest: String(repeating: "b", count: 64))))
        XCTAssertNil(model.page)
    }

    func testPersistentProfileRecheckedOnBothSidesOfRead() async throws {
        let profile = profile(), scope = try selection(profile)
        let authorized = ProjectProfileStore.Loaded(profiles: [profile.project: profile], problems: [:])
        let empty = ProjectProfileStore.Loaded(profiles: [:], problems: [:])
        let revoke = TranscriptProfileSequence([authorized, empty])
        let changed = TranscriptProfileSequence([.init(profiles: [profile.project: self.profile(memory: "another")], problems: [:])])
        let during = await Model.read(scope, nil, load: { revoke.load() })
        let before = await Model.read(scope, nil, load: { changed.load() })
        XCTAssertEqual(during, .approvalUnavailable)
        XCTAssertEqual(before, .approvalUnavailable)
    }

    @MainActor
    func testApprovedFileToPanelPreservesLatestBatchAndUsesTheCursor() async throws {
        let physical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(physical) }
        let directory = URL(fileURLWithPath: String(cString: physical), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("retained.jsonl")
        let header = #"{"type":"session_meta","payload":{"id":"\#(session.uuidString)"}}"#
        let quote = #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"They said the move was approved."}]}}"#
        let proposal = #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"We should check the revision."}]}}"#
        let first = Data((header + "\n" + quote + "\n").utf8)
        try first.write(to: file)
        var input = profile()
        input.transcriptApprovals = [.init(id: "local-notes", provider: .codex, sessionID: session, path: file.path,
                                          firstRecordDigest: TraceCrypto.digest(header))]
        let approved = ProjectProfileStore.Loaded(profiles: [input.project: input], problems: [:])
        let scope = try selection(input)
        let model = Model { scope, cursor in await Model.read(scope, cursor, load: { approved }) }
        model.select(scope)
        await model.readNext(for: scope)?.value
        XCTAssertEqual(model.notes.map(\.hint), [.quotation])
        XCTAssertEqual(model.notes.map(\.line), [2])
        await model.readNext(for: scope)?.value
        XCTAssertEqual(model.notes.map(\.line), [2], "An empty continuation must not erase what the user was reading.")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((proposal + "\n").utf8))
        try handle.close()
        await model.readNext(for: scope)?.value
        XCTAssertEqual(model.notes.map(\.hint), [.proposal])
        XCTAssertEqual(model.notes.map(\.line), [3])
        try first.write(to: file)
        await model.readNext(for: scope)?.value
        XCTAssertEqual(model.page, reading(.changed))
        XCTAssertTrue(model.notes.isEmpty)
        XCTAssertNil(model.readNext(for: scope), "A changed file cannot silently restart at line one.")
    }

    @MainActor
    func testExpandedControlsRenderAtNarrowAndWideWidthsWithoutReadingSource() throws {
        var input = profile()
        input.transcriptApprovals = [
            .init(id: "codex-" + String(repeating: "a", count: 68), provider: .codex, sessionID: session,
                  path: "/private/tmp/never-open-layout-codex.jsonl", firstRecordDigest: String(repeating: "a", count: 64)),
            .init(id: "claude-demo", provider: .claude, sessionID: session,
                  path: "/private/tmp/never-open-layout-claude.jsonl", firstRecordDigest: String(repeating: "b", count: 64))
        ]
        for width in [CGFloat(300), CGFloat(620)] {
            let renderer = ImageRenderer(content: ProjectTranscriptInspectionSection(profile: input, initiallyExpanded: true)
                .frame(width: width, alignment: .leading)
                .environment(\.colorScheme, .dark))
            renderer.proposedSize = ProposedViewSize(width: width, height: nil)
            let image = try XCTUnwrap(renderer.nsImage)
            XCTAssertEqual(image.size.width, width, accuracy: 1)
            XCTAssertGreaterThan(image.size.height, 56, "Expanded layout includes its picker and action.")
            XCTAssertLessThan(image.size.height, 230, "Layout must not wrap long approval IDs into a tall block.")
        }
    }
}
