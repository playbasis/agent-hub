import Foundation
import XCTest
@testable import BridgeCore

extension XCTestCase {
    func prepareIsolatedProbeDirectory() throws {
        guard TestIsolation.isRunning, BridgePaths.providerProbeDirectory.path.hasPrefix(TestIsolation.scratchRoot.path + "/") else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try FileManager.default.createDirectory(at: BridgePaths.providerProbeDirectory,
                                                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}

final class TestIsolationTests: XCTestCase {
    func testDefaultPathsDoNotUseTheOperatorsAccount() throws {
        guard TestIsolation.isRunning else { return XCTFail("The XCTest host must be detected") }
        let root = TestIsolation.scratchRoot
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        XCTAssertEqual(root.resolvingSymlinksInPath().deletingLastPathComponent().path, temporary.path)
        XCTAssertEqual(root, TestIsolation.scratchRoot)
        let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
        XCTAssertEqual(try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue & 0o777, 0o700)
        XCTAssertNotEqual(BridgePaths.logs, BridgePaths.applicationSupport)
        for url in [BridgePaths.applicationSupport, BridgePaths.logs, BridgePaths.configuration,
                    BridgePaths.planUsageCache, BridgePaths.tokenLedgerCache, BridgePaths.recoverySnapshot,
                    BridgePaths.providerProbeDirectory, BridgePaths.coordinatorCredentials, ProjectProfileStore.directory] {
            XCTAssertTrue(url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/"),
                          "Default storage must stay under the process-private root")
        }
    }

    func testInheritedStorageOverridesAreIgnoredWithoutChangingTheParentEnvironment() {
        let inherited = ["CCB_CONFIG_FILE": "/example/config.json", "BRIDGE_PROJECT_PROFILES": "/example/profiles",
                         "BRIDGE_UI_PREVIEW": "1", "BRIDGE_PROJECT_GROUPS": "/example/groups.json",
                         "BRIDGE_OUTCOME_LEDGER": "/example/ledger.jsonl"]
        XCTAssertTrue(TestIsolation.storageEnvironment(inherited).isEmpty)
        XCTAssertEqual(BridgePaths.configuration.path, BridgePaths.applicationSupport.appendingPathComponent("config.json").path)
        XCTAssertEqual(ProjectProfileStore.directory.path, BridgePaths.applicationSupport.appendingPathComponent("project-profiles").path)
    }
}
