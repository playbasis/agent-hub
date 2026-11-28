import AppKit
import BridgeCore
import SwiftUI
import UniformTypeIdentifiers

/// What a claim's local check proves: the target, whether each recorded result counts
/// and why, the next check worth running, and the older, unbound entries labelled as such.
/// Nothing here runs a check; results enter only through "Import result".
struct VerificationProofSection: View {
    var status: ClaimStatus
    var setTarget: () -> Void
    var importResult: () -> Void

    private var proof: VerificationAssessment { status.verification }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: Self.symbol(proof.state)).foregroundStyle(Self.tint(proof.state)).frame(width: 16)
                Text(proof.headline).font(BridgeFont.secondaryMedium).foregroundStyle(BridgeTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                InfoButton(title: "What a check proves", text: "A result counts only when it names the same build, environment, named test and version of the standard as the target you set, and reports at least one assertion that ran. A pass elsewhere doesn't carry over, a newer pass doesn't erase an earlier failure on the same target, and an exit code of 0 or a model's say-so counts for nothing. Your own earlier entries and your acceptance are kept beside this as context. Nothing here runs a check: you import a result file you chose, and it is saved with where it came from.")
                Spacer(minLength: 4)
                Button(proof.target == nil ? "Set target" : "Change target", action: setTarget).buttonStyle(BridgeSecondaryButtonStyle(compact: true))
                Button("Import result", action: importResult).buttonStyle(BridgeSecondaryButtonStyle(compact: true)).disabled(proof.target == nil)
                    .help(proof.target == nil ? "Set a target first: the build, environment and named check a result has to match" : "Import a structured result file for this target")
            }
            if !proof.detail.isEmpty {
                Text(proof.detail).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if let target = proof.target {
                Text("Target · \(target.subject.check.name) [\(target.subject.check.identity)] · \(VerificationFormat.shortArtifact(target.subject.artifact)) · \(target.subject.environment) · standard v\(target.subject.criterionVersion)")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                HStack(spacing: 8) {
                    Text("\(target.id) · \(String(target.subject.criterionDigest.prefix(19)))…")
                        .font(BridgeFont.mono).foregroundStyle(BridgeTheme.textTertiary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    Button("Copy target details") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(target.runnerDetails, forType: .string) }
                        .buttonStyle(.plain).font(BridgeFont.caption).foregroundStyle(BridgeTheme.brand)
                        .help("Copies the target ID, standard digest, build, environment and check a runner must write into its result file")
                        .accessibilityIdentifier("bridge.claim.copyTarget")
                }
            }
            if !proof.nextCheck.isEmpty {
                Label("Next check: \(proof.nextCheck)", systemImage: "arrow.turn.down.right")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if !proof.receipts.isEmpty {
                DisclosureGroup("Imported results · \(proof.receipts.count)") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(proof.receipts) { receiptRow($0) }
                    }.padding(.top, 4)
                }.font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary)
            }
            if !proof.unboundEntries.isEmpty || !status.setAside.isEmpty { earlierEntries }
            if !proof.acceptance.isEmpty {
                Text("Accepted by a person · \(proof.acceptance.count) \(proof.acceptance.count == 1 ? "entry" : "entries"). Kept as context; acceptance is not a check result and doesn't count as one.")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bridge.claim.proof")
    }

    private var earlierEntries: some View {
        let entries = status.setAside.isEmpty ? proof.unboundEntries : status.setAside
        let counts = status.setAside.isEmpty
        return VStack(alignment: .leading, spacing: 3) {
            Text(counts ? "Old, unbound entries · \(entries.count)" : "Old, unbound entries, set aside · \(entries.count)").font(BridgeFont.captionMedium).foregroundStyle(BridgeTheme.textTertiary)
            Text(counts
                 ? "These name no build, environment or test. They still count toward the ladder until you set a target; after that only matching results do."
                 : "These name no build, environment or test, so they show what was declared, not what a check proved. They no longer decide this step, and nothing was changed in the ledger.")
                .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).fixedSize(horizontal: false, vertical: true)
            ForEach(entries) { item in
                Text("\(item.at.formatted(date: .abbreviated, time: .omitted)) · \(item.result.rawValue) · \(item.provenance.rawValue): \(item.summary)")
                    .font(BridgeFont.caption).foregroundStyle(BridgeTheme.textTertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func receiptRow(_ judged: JudgedReceipt) -> some View {
        let receipt = judged.receipt
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: Self.symbol(judged)).foregroundStyle(Self.tint(judged)).frame(width: 14)
                Text("\(receipt.result == .passed ? "Passed" : "Failed") · \(judged.disposition.title)").font(BridgeFont.captionMedium).foregroundStyle(Self.tint(judged))
                Spacer(minLength: 4)
                Button("Copy ID") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(receipt.id, forType: .string) }
                    .buttonStyle(.plain).font(BridgeFont.caption).foregroundStyle(BridgeTheme.brand)
                if let path = receipt.provenance.sourcePath, FileManager.default.fileExists(atPath: path) {
                    Button("Reveal file") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                        .buttonStyle(.plain).font(BridgeFont.caption).foregroundStyle(BridgeTheme.brand)
                }
            }
            Text(judged.reason).font(BridgeFont.caption).foregroundStyle(BridgeTheme.textSecondary).fixedSize(horizontal: false, vertical: true)
            Text("\(receipt.id) · recorded \(receipt.recordedAt.formatted(date: .abbreviated, time: .shortened)) · ran \(receipt.ranAt.formatted(date: .abbreviated, time: .shortened)) · \(receipt.provenance.inputName) \(String(receipt.provenance.inputSHA256.prefix(19)))…")
                .font(BridgeFont.mono).foregroundStyle(BridgeTheme.textTertiary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    static func symbol(_ state: VerificationAssessment.State) -> String {
        switch state {
        case .passed: return "checkmark.seal.fill"
        case .failed: return "xmark.seal.fill"
        case .conflicting: return "exclamationmark.triangle.fill"
        case .needsMatchingCheck, .targetOutdated: return "questionmark.circle"
        case .noTarget: return "scope"
        }
    }

    static func tint(_ state: VerificationAssessment.State) -> Color {
        switch state {
        case .passed: return BridgeTheme.success
        case .failed: return BridgeTheme.danger
        case .conflicting, .needsMatchingCheck, .targetOutdated: return BridgeTheme.warning
        case .noTarget: return BridgeTheme.textTertiary
        }
    }

    static func symbol(_ judged: JudgedReceipt) -> String {
        switch judged.disposition {
        case .counts: return judged.receipt.result == .passed ? "checkmark.circle.fill" : "xmark.circle.fill"
        case .conflicting: return "exclamationmark.triangle.fill"
        case .duplicate: return "doc.on.doc"
        default: return "minus.circle"
        }
    }

    static func tint(_ judged: JudgedReceipt) -> Color {
        switch judged.disposition {
        case .counts: return judged.receipt.result == .passed ? BridgeTheme.success : BridgeTheme.danger
        case .conflicting, .noAssertions, .invalidBinding: return BridgeTheme.warning
        default: return BridgeTheme.textTertiary
        }
    }
}

/// Sets what the claim is to be proven against. The standard's current words are frozen into it.
struct VerificationTargetSheet: View {
    var status: ClaimStatus
    var done: () -> Void
    @State private var artifact = ""
    @State private var environment = "local"
    @State private var checkName = ""
    @State private var checkIdentity = ""
    @State private var note = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set the verification target").font(BridgeFont.title)
            Text(status.claim.title).font(BridgeFont.secondary).foregroundStyle(.secondary)
            Text("A result counts only if it names exactly this build, environment and test, against standard v\(status.claim.criterionVersion) as worded now. Setting another target later keeps this one and its results.")
                .font(BridgeFont.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Build: commit:a1b2c3d or tree:sha256:…", text: $artifact).textFieldStyle(.roundedBorder)
            TextField("Environment: local, staging…", text: $environment).textFieldStyle(.roundedBorder)
            TextField("Check name", text: $checkName).textFieldStyle(.roundedBorder)
            TextField("Test identity: ProjectOrderTests/testBFinishesAfterAOpens", text: $checkIdentity).textFieldStyle(.roundedBorder)
            TextField("Note (optional)", text: $note).textFieldStyle(.roundedBorder)
            if let error { Text(error).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { done() }
                Button("Set target") {
                    do {
                        try OutcomeLedger.shared.addVerificationTarget(claimID: status.claim.id, artifact: artifact, environment: environment, checkName: checkName,
                                                                       checkIdentity: checkIdentity, note: note.isEmpty ? nil : note)
                        done()
                    } catch { self.error = (error as? LocalizedError)?.errorDescription ?? "The target wasn't saved." }
                }.keyboardShortcut(.defaultAction).disabled(artifact.isEmpty || checkName.isEmpty || checkIdentity.isEmpty)
            }
        }.padding(20).frame(width: 500)
        .onAppear {
            if let target = status.verification.target {
                artifact = target.subject.artifact; environment = target.subject.environment
                checkName = target.subject.check.name; checkIdentity = target.subject.check.identity
            }
        }
    }
}

/// Imports one structured result file the operator chooses. The file's digest and path are saved with it.
struct VerificationImportSheet: View {
    var status: ClaimStatus
    var done: () -> Void
    @State private var file: URL?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import a check result").font(BridgeFont.title)
            Text(status.claim.title).font(BridgeFont.secondary).foregroundStyle(.secondary)
            if let target = status.verification.target {
                Text("Expecting \(target.subject.check.name) [\(target.subject.check.identity)] on \(VerificationFormat.shortArtifact(target.subject.artifact)) in \(target.subject.environment), standard v\(target.subject.criterionVersion).")
                    .font(BridgeFont.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("The file has to name this target (\(target.id)). Use “Copy target details” on the claim to give your check the values to write.")
                    .font(BridgeFont.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text("Choose a verification-result/1 JSON file. It is read, not run. A result for this target that ran on another build, environment or test is still recorded, and shown as not counting; a result for a different target isn't imported.")
                .font(BridgeFont.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Choose file…") { choose() }
                Text(file?.path ?? "No file chosen").font(BridgeFont.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
            if let error { Text(error).font(BridgeFont.caption).foregroundStyle(BridgeTheme.warning).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { done() }
                Button("Import") {
                    guard let file else { return }
                    do {
                        try VerificationImport.importFile(at: file, into: OutcomeLedger.shared, claimID: status.claim.id, importer: "Agent Hub import")
                        done()
                    } catch { self.error = (error as? LocalizedError)?.errorDescription ?? "The result wasn't imported." }
                }.keyboardShortcut(.defaultAction).disabled(file == nil)
            }
        }.padding(20).frame(width: 500)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a verification-result/1 file"
        if panel.runModal() == .OK { file = panel.url; error = nil }
    }
}
