import Foundation

/// The sidebar's four jobs, then optional tools and the utility area. Each
/// destination holds the pages that answer its question; pages with more than
/// one in a destination appear as tabs at the top.
public enum BridgeDestination: String, CaseIterable, Identifiable, Sendable {
    case today = "Today", projects = "Projects", activity = "Activity", usage = "Usage"
    case tools = "Optional tools", settings = "Settings", diagnostics = "Diagnostics"

    public var id: String { rawValue.lowercased().replacingOccurrences(of: " ", with: "-") }
    /// Today, Projects, Activity and Usage lead the sidebar.
    public static let primary: [BridgeDestination] = [.today, .projects, .activity, .usage]
    /// Settings and Diagnostics sit in the sidebar footer.
    public static let utility: [BridgeDestination] = [.settings, .diagnostics]

    public var pages: [BridgePage] {
        switch self {
        case .today: return [.today]
        case .projects: return [.bridge, .projectOverview, .resume, .projects, .journal]
        case .activity: return [.overview, .now, .team, .goals]
        case .usage: return [.models, .skills, .tokenHistory, .accounts, .credits]
        case .tools: return [.teamChat, .glmChat]
        case .settings: return [.settings]
        case .diagnostics: return [.logs, .providerProof]
        }
    }
    public var icon: String {
        switch self {
        case .today: return "sun.max"
        case .projects: return "folder"
        case .activity: return "waveform.path.ecg"
        case .usage: return "chart.bar"
        case .tools: return "wrench.and.screwdriver"
        case .settings: return "gearshape"
        case .diagnostics: return "stethoscope"
        }
    }
    public var subtitle: String {
        switch self {
        case .today: return "Live work, what changed since you last looked, and what needs a decision"
        case .projects: return "One project: where the work stands, what moved, what needs you, and the evidence"
        case .activity: return "Sessions and agents on one timeline, down to each turn"
        case .usage: return "Tokens, models, skills, plan limits and credits"
        case .tools: return "Chats you can use alongside the reports"
        case .settings: return BridgePage.settings.subtitle
        case .diagnostics: return "What Agent Hub has been doing, and which provider answered"
        }
    }
}

/// One catalog for sidebar destinations, restored selections and entry points.
/// Existing Reports titles remain valid preference values.
public enum BridgePage: String, CaseIterable, Identifiable, Sendable {
    case today = "Today"
    case projectOverview = "Project Overview"
    case bridge = "Bridge"
    case overview = "Overview", now = "Now", goals = "Goals", team = "Team"
    case projects = "Projects", models = "Models", skills = "Skills", journal = "Journal", providerProof = "Provider Proof", tokenHistory = "Token History", resume = "Resume"
    case teamChat = "Team Chat", glmChat = "GLM Chat"
    case accounts = "Accounts", credits = "Credits", logs = "Logs", settings = "Settings"

    public var id: String {
        switch self {
        case .team: return "agents"
        case .projectOverview: return "project-overview"
        case .providerProof: return "provider-proof"
        case .teamChat: return "team-chat"
        case .glmChat: return "glm-chat"
        default: return rawValue.lowercased()
        }
    }
    public var title: String {
        switch self {
        case .team: return "Agents"
        case .now: return "Sessions"
        case .resume: return "Project brief"
        case .projectOverview: return "Project overview"
        case .projects: return "Shipped code"
        case .providerProof: return "Which provider answered?"
        case .logs: return "Diagnostics"
        case .accounts: return "Plans & limits"
        default: return rawValue
        }
    }
    /// The label of this page's tab inside its destination.
    public var tabTitle: String {
        switch self {
        case .resume: return "Brief"
        case .projectOverview: return "Overview"
        case .providerProof: return "Providers"
        case .logs: return "Logs"
        case .tokenHistory: return "Tokens"
        default: return title
        }
    }
    public var destination: BridgeDestination {
        BridgeDestination.allCases.first { $0.pages.contains(self) } ?? .activity
    }
    /// Outline SF Symbols: the sidebar is monochrome, so glyphs carry shape
    /// and the selected row carries the one accent colour.
    public var icon: String {
        switch self {
        case .today: return "sun.max"
        case .projectOverview: return "square.text.square"
        case .bridge: return "binoculars"
        case .overview: return "square.grid.2x2"
        case .now: return "rectangle.stack"
        case .goals: return "target"
        case .team: return "person.2"
        case .projects: return "folder"
        case .models: return "cpu"
        case .tokenHistory: return "chart.line.uptrend.xyaxis"
        case .resume: return "doc.text.magnifyingglass"
        case .skills: return "wand.and.stars"
        case .journal: return "book.closed"
        case .providerProof: return "checkmark.seal"
        case .teamChat: return "bubble.left.and.bubble.right"
        case .glmChat: return "sparkles"
        case .accounts: return "person.crop.circle"
        case .credits: return "creditcard"
        case .logs: return "doc.text"
        case .settings: return "gearshape"
        }
    }
    public var subtitle: String {
        switch self {
        case .today: return BridgeDestination.today.subtitle
        case .projectOverview: return "What people can use today, what is in development, and what is due — each with its evidence and date"
        case .bridge: return "Where the work stands, where it is heading and what needs you"
        case .overview: return "What your agents did, and what stands out"
        case .now: return "Who is working now, and every session"
        case .goals: return "Long-running objectives and the agents working on them"
        case .team: return "Each agent, its role and the work it did"
        case .projects: return "Commits and lines changed, linked to the sessions that made them"
        case .models: return "Which models did the work and what they used"
        case .tokenHistory: return "Every token your agents have recorded on this Mac"
        case .resume: return "What changed, what still holds, and the next useful check"
        case .skills: return "Skills and instruction files your agents load, and what they cost"
        case .journal: return "Saved project briefs and daily summaries you can keep and share"
        case .providerProof: return "Receipts showing which provider and model answered each request Agent Hub relayed"
        case .teamChat: return "Plan and build with Claude, Codex, Gemini and Grok together"
        case .glmChat: return "Chat with GLM through DigitalOcean"
        case .accounts: return "Your linked plans, limits and sign-in"
        case .credits: return "Reported balance history, estimated pace and local usage"
        case .logs: return "What \(BridgeBrand.shortName) has been doing, stored on this Mac"
        case .settings: return "Appearance, projects, default models and limits"
        }
    }
    /// ⌘1–⌘9 keep the numbers they had before the sidebar was regrouped, so
    /// muscle memory and documented shortcuts still land on the same pages.
    public static let numberedShortcuts: [BridgePage] = [.overview, .now, .goals, .team, .projects, .models, .skills, .journal, .providerProof]
    public var shortcutNumber: Int? {
        Self.numberedShortcuts.firstIndex(of: self).map { $0 + 1 }
    }
    public var showsActivityFilters: Bool {
        [.overview, .now, .goals, .team, .projects, .models, .skills, .credits].contains(self)
    }
    public var supportsSessionInspector: Bool { showsActivityFilters && self != .credits }
    /// Token History has no filters but reads the same collected activity, so it
    /// needs the snapshot kept fresh (and collected when it is the first page opened).
    public var needsActivityCollection: Bool { showsActivityFilters || self == .journal || self == .tokenHistory || self == .resume || self == .today || self == .bridge }

    public static func restored(_ value: String?) -> BridgePage {
        guard let value else { return .today }
        return allCases.first { $0.rawValue == value || $0.id == value || $0.title == value } ?? .today
    }
}

public enum BridgeEntryPoint: CaseIterable, Sendable {
    case reports, teamChat, glmChat, accounts, logs, settings, providerProof
    public var destination: BridgePage {
        switch self {
        case .reports: return .today
        case .teamChat: return .teamChat
        case .glmChat: return .glmChat
        case .accounts: return .accounts
        case .logs: return .logs
        case .settings: return .settings
        case .providerProof: return .providerProof
        }
    }
}

public struct BridgeNavigationState: Equatable, Sendable {
    public private(set) var page: BridgePage
    public private(set) var selectedSessionID: String?
    public private(set) var backHistory: [BridgePage] = []
    public private(set) var forwardHistory: [BridgePage] = []

    public init(restoredPage: String? = nil) { page = BridgePage.restored(restoredPage) }
    public var canGoBack: Bool { !backHistory.isEmpty }
    public var canGoForward: Bool { !forwardHistory.isEmpty }
    public mutating func navigate(to destination: BridgePage) {
        guard destination != page else { return }
        backHistory.append(page); backHistory = Array(backHistory.suffix(50))
        page = destination; forwardHistory = []
    }
    public mutating func selectSession(_ id: String?) { selectedSessionID = id }
    public mutating func openSession(_ id: String) {
        selectedSessionID = id; navigate(to: .goals)
    }
    public mutating func goBack() {
        guard let destination = backHistory.popLast() else { return }
        forwardHistory.append(page); page = destination
    }
    public mutating func goForward() {
        guard let destination = forwardHistory.popLast() else { return }
        backHistory.append(page); page = destination
    }
}
