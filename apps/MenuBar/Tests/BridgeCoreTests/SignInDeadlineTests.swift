@testable import BridgeCore
import Foundation
import XCTest

final class SignInDeadlineTests: XCTestCase {
    func testASignInNobodyFinishesEnds() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-linker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("claude")
        try "#!/bin/sh\ncase \"$*\" in *login*) echo waiting; sleep 30 ;; *) exit 1 ;; esac\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        var configuration = try BridgeConfiguration.makeDefault()
        configuration.agents.claudeCommand = script.path
        let linker = AccountLinker(configuration: configuration.agents, currentDirectory: directory, signInDeadline: 1)

        let started = Date()
        var last: AccountLinkPhase?
        for await phase in await linker.link(.claude) { last = phase }
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
        guard case let .failed(reason)? = last else { return XCTFail("\(String(describing: last))") }
        XCTAssertTrue(reason.contains("timed out"), reason)
    }
}
