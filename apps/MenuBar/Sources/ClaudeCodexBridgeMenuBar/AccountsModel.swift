import AppKit
import BridgeCore
import Foundation
import SwiftUI

/// Observable state for the linkable subscriptions plus the Gemini
/// coordinator key. Runs the provider CLIs' own sign-in flows through
/// `AccountLinker`; nothing here ever sees a token.
@MainActor
final class AccountsModel: ObservableObject {
    @Published private(set) var statuses: [LinkedProvider: ProviderAccountStatus] = [:]
    @Published private(set) var phases: [LinkedProvider: AccountLinkPhase] = [:]
    @Published private(set) var refreshing: Set<LinkedProvider> = []
    @Published private(set) var hasLoaded = false
    @Published var pastedCode = ""
    @Published private(set) var geminiKeyStored = false
    @Published private(set) var geminiMessage: String?
    @Published private(set) var geminiModel: String?
    @Published private(set) var geminiCatalog: GeminiTeamSettings.Catalog?
    @Published private(set) var geminiRefreshing = false
    private let gemini = GeminiTeamSettings()
    @Published private(set) var lastLinked: LinkedProvider?

    private var linker: AccountLinker?
    private var linkTasks: [LinkedProvider: Task<Void, Never>] = [:]
    /// Fires after a successful link so the plan-usage cards refresh at once.
    var onLinked: ((LinkedProvider) -> Void)?

    func configure(_ configuration: BridgeConfiguration) {
        linker = AccountLinker(configuration: configuration.agents)
        reloadGeminiSettings()
    }

    func status(_ provider: LinkedProvider) -> ProviderAccountStatus? { statuses[provider] }

    func phase(_ provider: LinkedProvider) -> AccountLinkPhase { phases[provider] ?? .idle }

    var linkedCount: Int { expected.filter { statuses[$0]?.linked == true }.count }

    /// The plans worth asking about here. Grok counts once Grok Build is
    /// installed, so nobody is nagged about a tool they don't use.
    var expected: [LinkedProvider] { LinkedProvider.allCases.filter { !$0.isOptional || isInstalled($0) } }

    func isInstalled(_ provider: LinkedProvider) -> Bool { statuses[provider]?.installed == true }

    var anyLinkInProgress: Bool { phases.values.contains { $0.isActive } }

    func isLinked(_ provider: LinkedProvider) -> Bool { statuses[provider]?.linked == true }

    /// Reads every CLI's sign-in state. Cheap for Codex (one RPC), Claude
    /// (`auth status`) and Grok (`whoami`), so it is safe to run on every panel open.
    func refreshAll() async {
        guard !AcceptanceProbe.isActive else { return }
        guard let linker else { return }
        await withTaskGroup(of: Void.self) { group in
            for provider in LinkedProvider.allCases where phase(provider).isActive == false {
                group.addTask { [weak self] in
                    let status = await linker.status(provider)
                    await self?.apply(status)
                }
            }
        }
        hasLoaded = true
    }

    func refresh(_ provider: LinkedProvider) async {
        guard !AcceptanceProbe.isActive else { return }
        guard let linker, !refreshing.contains(provider) else { return }
        refreshing.insert(provider)
        defer { refreshing.remove(provider) }
        let status = await linker.status(provider)
        apply(status)
        hasLoaded = true
    }

    func beginLink(_ provider: LinkedProvider) {
        guard !AcceptanceProbe.isActive else { return }
        guard let linker, phase(provider).isActive == false else { return }
        pastedCode = ""
        phases[provider] = .preparing
        linkTasks[provider]?.cancel()
        linkTasks[provider] = Task { [weak self] in
            var openedBrowser = false
            for await phase in await linker.link(provider) {
                guard let self else { return }
                self.phases[provider] = phase
                if case let .awaitingBrowser(url, _) = phase, !openedBrowser, !provider.cliOpensBrowser {
                    openedBrowser = true
                    NSWorkspace.shared.open(url)
                }
                if case let .linked(status) = phase {
                    self.apply(status)
                    self.lastLinked = provider
                    self.onLinked?(provider)
                }
            }
            self?.linkTasks[provider] = nil
        }
    }

    func openSignInPage(_ provider: LinkedProvider) {
        switch phase(provider) {
        case let .awaitingBrowser(url, _):
            NSWorkspace.shared.open(url)
        case let .awaitingCode(url?):
            NSWorkspace.shared.open(url)
        default:
            break
        }
    }

    func submitPastedCode(_ provider: LinkedProvider) {
        guard let linker else { return }
        let code = pastedCode
        pastedCode = ""
        Task { await linker.submitCode(code) }
    }

    func cancelLink(_ provider: LinkedProvider) {
        guard let linker else { return }
        linkTasks[provider]?.cancel()
        linkTasks[provider] = nil
        phases[provider] = .cancelled
        Task { await linker.cancel() }
    }

    func dismissOutcome(_ provider: LinkedProvider) {
        if phase(provider).isTerminal { phases[provider] = .idle }
    }

    func unlink(_ provider: LinkedProvider) {
        guard !AcceptanceProbe.isActive else { return }
        guard let linker else { return }
        refreshing.insert(provider)
        Task { [weak self] in
            let status = await linker.unlink(provider)
            guard let self else { return }
            self.apply(status)
            self.phases[provider] = .idle
            self.refreshing.remove(provider)
        }
    }

    func copyValue(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    // MARK: Gemini API for Team Chat

    func reloadGeminiSettings() {
        geminiKeyStored = gemini.hasSavedKey
        geminiModel = gemini.model
        geminiCatalog = gemini.catalog
    }

    func selectGeminiModel(_ model: String) {
        guard !AcceptanceProbe.isActive else { return }
        do {
            try gemini.selectModel(model)
            reloadGeminiSettings()
            geminiMessage = "Saved for new Team Chat rooms. Existing rooms are unchanged."
        } catch { geminiMessage = error.localizedDescription }
    }

    func refreshGeminiModels() async {
        guard !AcceptanceProbe.isActive, !geminiRefreshing else { return }
        geminiRefreshing = true
        defer { geminiRefreshing = false }
        do {
            _ = try await gemini.refreshCatalog()
            reloadGeminiSettings()
            geminiMessage = "Model list updated. Listed models are not proof of working access."
        } catch {
            reloadGeminiSettings()
            geminiMessage = "Refresh failed: \(error.localizedDescription)"
        }
    }

    func saveGeminiKey(_ key: String) {
        guard !AcceptanceProbe.isActive else { return }
        do {
            try gemini.saveKey(key)
            reloadGeminiSettings()
            geminiMessage = "Saved privately on this Mac."
        } catch {
            geminiMessage = error.localizedDescription
        }
    }

    func forgetGeminiKey() {
        guard !AcceptanceProbe.isActive else { return }
        do {
            try gemini.forgetKey()
            reloadGeminiSettings()
            geminiMessage = "Removed."
        } catch {
            geminiMessage = error.localizedDescription
        }
    }

    private func apply(_ status: ProviderAccountStatus) {
        statuses[status.provider] = status
    }

    // MARK: Preview support (BRIDGE_UI_PREVIEW only)

    /// Forces a card into a given state so the sign-in UI can be rendered
    /// and reviewed without a real browser round-trip.
    func applyPreview(_ scenario: String) {
        let url = URL(string: "https://auth.openai.com/oauth/authorize?state=preview")!
        switch scenario {
        case "unlinked":
            statuses[.claude] = ProviderAccountStatus(provider: .claude, installed: true, linked: false, cliVersion: "2.1.258", message: "Sign in with your Claude subscription to link it.")
            statuses[.codex] = ProviderAccountStatus(provider: .codex, installed: true, linked: false, cliVersion: "0.145.0", message: "Sign in with your ChatGPT account to link it.")
            hasLoaded = true
        case "missing":
            statuses[.claude] = ProviderAccountStatus(provider: .claude, installed: false, linked: false, message: "Claude Code is not installed or not on PATH.")
            hasLoaded = true
        case "browser":
            statuses[.codex] = ProviderAccountStatus(provider: .codex, installed: true, linked: false, cliVersion: "0.145.0")
            phases[.codex] = .awaitingBrowser(url: url, code: nil)
            hasLoaded = true
        case "code":
            statuses[.claude] = ProviderAccountStatus(provider: .claude, installed: true, linked: false, cliVersion: "2.1.258")
            phases[.claude] = .awaitingCode(url: url)
            hasLoaded = true
        case "failed":
            statuses[.codex] = ProviderAccountStatus(provider: .codex, installed: true, linked: false, cliVersion: "0.145.0")
            phases[.codex] = .failed("Sign-in timed out before ChatGPT confirmed the account.")
            hasLoaded = true
        default:
            break
        }
    }
}
