import Foundation

/// Keep default Hub storage out of the operator's account under XCTest, including
/// when a shell inherited a preview or configuration override. Explicitly passed
/// fixtures are still honored. This is not a sandbox for arbitrary test code.
public enum TestIsolation {
    /// True when XCTest started this process.
    public static let isRunning: Bool = NSClassFromString("XCTestCase") != nil

    static func storageEnvironment(_ inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        isRunning ? [:] : inherited
    }

    /// Created once, before any store can write. Do not fall back to the live
    /// home or an unprotected directory if the test runner cannot create it.
    public static let scratchRoot: URL = {
        precondition(isRunning, "Scratch storage is for XCTest only")
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClaudeCodexBridgeHubData-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            preconditionFailure("Could not create a private test directory")
        }
        return root
    }()
}
