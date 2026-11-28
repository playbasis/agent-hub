import Foundation
import XCTest
import BridgeCore
@testable import ClaudeCodexBridgeMenuBar

final class SkillsDatePresentationTests: XCTestCase {
    func testPackagedOrFutureMetadataDoesNotRenderAsAnEdit() {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        var copy = InstalledSkill(key: "sample", name: "Sample", summary: "", provider: .codex, scope: .plugin,
                                  path: "/synthetic/SKILL.md", bytes: 0, fingerprint: "fixture")
        XCTAssertEqual(SkillPresentation.editedLabel(copy, now: now), "Edit date unavailable")
        // Exercise legacy metadata at presentation, independent of discovery's filter.
        copy.modifiedAt = Date(timeIntervalSince1970: 1)
        XCTAssertEqual(SkillPresentation.editedLabel(copy, now: now), "Edit date unavailable")
        copy.modifiedAt = now.addingTimeInterval(3_600)
        XCTAssertEqual(SkillPresentation.editedLabel(copy, now: now), "Edit date unavailable")
        copy.modifiedAt = now.addingTimeInterval(-172_800)
        XCTAssertEqual(SkillPresentation.editedLabel(copy, now: now), "edited 2d ago")
    }
}
