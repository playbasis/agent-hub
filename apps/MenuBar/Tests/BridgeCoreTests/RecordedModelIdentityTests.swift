import BridgeCore
import XCTest

final class RecordedModelIdentityTests: XCTestCase {
    func testDocumentedAntigravityVariantsShareOneModelAndRetainEffort() {
        for variant in ["hydrogen", "neon", "carbon", "argon"] {
            let model = "gemini-4-\(variant)"
            for effort in ["low", "medium", "high"] {
                let raw = " \(model)-\(effort)\n"
                XCTAssertEqual(RecordedModelIdentity.accountingModel(raw, provider: .antigravity), model)
                XCTAssertEqual(RecordedModelIdentity.antigravityEffort(raw), effort)
            }
            XCTAssertEqual(RecordedModelIdentity.accountingModel(model, provider: .antigravity), model)
            XCTAssertNil(RecordedModelIdentity.antigravityEffort(model))
        }
        for variant in ["hydrogen", "neon"] {
            let model = "gemini-4-\(variant)"
            XCTAssertEqual(RecordedModelIdentity.accountingModel(model + "-xhigh", provider: .antigravity), model)
            XCTAssertEqual(RecordedModelIdentity.antigravityEffort(model + "-xhigh"), "xhigh")
        }
    }

    func testUnverifiedVariantsAndAliasesStayAsRecordedWithoutEffort() {
        for model in [
            "gemini-4-carbon-xhigh", "gemini-4-argon-xhigh", "gemini-4-hydrogenx-high",
            "gemini-4-hydrogen-high-preview", "gemini-flash-latest", "Gemini 4 Neon High",
            "models/gemini-4-hydrogen-high", "claude-sonnet-5-5-high", "imagen-4.0-generate-001",
        ] {
            XCTAssertEqual(RecordedModelIdentity.accountingModel(model, provider: .antigravity), model)
            XCTAssertNil(RecordedModelIdentity.antigravityEffort(model))
        }
    }

    func testOnlyAntigravityGroupsItsDocumentedVariants() {
        let model = "gemini-4-neon-high"
        for provider in AgentName.allCases where provider != .antigravity {
            XCTAssertEqual(RecordedModelIdentity.accountingModel(model, provider: provider), model)
        }
        let codex = ["gpt-6-sol", "gpt-6.1-sol", "gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.2-astra"]
        XCTAssertEqual(codex.compactMap { RecordedModelIdentity.accountingModel($0, provider: .codex) }, codex)
    }

    func testMissingMetadataRemainsMissing() {
        for raw in [nil, "", " \n\t"] as [String?] {
            XCTAssertNil(RecordedModelIdentity.accountingModel(raw, provider: .antigravity))
            XCTAssertNil(RecordedModelIdentity.antigravityEffort(raw))
        }
    }
}
