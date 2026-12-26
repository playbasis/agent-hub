import XCTest
@testable import BridgeCore

final class SkillLinkerTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("skill-linker-\(UUID().uuidString)", isDirectory: true)
        try write(".codex/skills/demo/SKILL.md", "---\nname: demo\ndescription: d\n---\nbody")
        try write(".codex/skills/demo/references/a.md", "a")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    private func write(_ path: String, _ text: String) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func copies() async -> [InstalledSkill] {
        let reader = SkillCatalogReader(home: home)
        return await reader.catalog(projects: []).skills.filter { $0.key == SkillReference.key("demo") }
    }

    func testAddThenRemoveLeavesTheOriginal() async throws {
        let before = await copies()
        XCTAssertNil(SkillLinker.link(for: .codex, copies: before, home: home), "a real folder is never removable")
        XCTAssertThrowsError(try SkillLinker.remove(from: .codex, copies: before, home: home))

        let link = try SkillLinker.add(to: .claude, copies: before, home: home)
        let after = await copies()
        XCTAssertEqual(after.map(\.provider).sorted { $0.rawValue < $1.rawValue }, [.claude, .codex])
        XCTAssertEqual(after.map(\.supportingFiles), [1, 1], "a linked copy counts its files")
        XCTAssertNil(SkillLinker.source(for: .claude, copies: after, home: home))

        try SkillLinker.remove(from: .claude, copies: after, home: home)
        XCTAssertNil(try? FileManager.default.attributesOfItem(atPath: link.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex/skills/demo/SKILL.md").path))
    }

    func testOnlyReadingTheInstructionsIsALoad() {
        let p = "~/.codex/skills/demo/SKILL.md"
        func kind(_ command: String) -> String {
            let found = SkillReference.references(inCommand: command)
            return !found.edits.isEmpty ? "edit" : !found.reads.isEmpty ? "load" : "neither"
        }
        for command in ["cat \(p)", "sed -n '1,200p' \(p)", "head -n 200 \(p)", "rg -n '' \(p)", "awk 'NR<=200' \(p)"] {
            XCTAssertEqual(kind(command), "load", command)
        }
        for command in ["sed -i '' 's/a/b/' \(p)", "sed -i.bak -e '1d' \(p)", "perl -pi -e 's/a/b/' \(p)", "gsed -i 's/a/b/' \(p)", "rsync /tmp/a.md \(p)", "truncate -s 0 \(p)",
                        "apply_patch <<'EOF'\n*** Update File: \(p)\nEOF"] {
            XCTAssertEqual(kind(command), "edit", command)
        }
        for command in ["grep -c '^#' \(p)", "grep -n 'TODO' \(p)", "head -n 3 \(p)", "sed -n '/^name:/p' \(p)"] {
            XCTAssertEqual(kind(command), "neither", command)
        }
    }

    func testAMissingToolIsNamedAndABrokenLinkIsReported() async throws {
        try write(".codex/skills/demo/SKILL.md", "---\nname: demo\n---\nUse `$imagegen`, then view_image.")
        let before = await copies()
        XCTAssertEqual(SkillLinker.unavailableTools(for: .claude, copies: before, home: home), ["image generation", "view_image"])
        XCTAssertNil(SkillLinker.blocked(for: .claude, copies: before, home: home))
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude/skills"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent(".claude/skills/demo").path, withDestinationPath: "/nowhere/demo")
        XCTAssertNotNil(SkillLinker.blocked(for: .claude, copies: before, home: home))
    }

    func testNothingIsOverwritten() async throws {
        let before = await copies()
        try write(".claude/skills/demo/notes.txt", "mine")
        XCTAssertNil(SkillLinker.source(for: .claude, copies: before, home: home))
        XCTAssertThrowsError(try SkillLinker.add(to: .claude, copies: before, home: home))
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent(".claude/skills/demo/notes.txt"), encoding: .utf8), "mine")
    }
}
