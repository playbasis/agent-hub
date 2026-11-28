import Foundation

extension ActivityRepository {
    /// The repository record for a project folder, however the project was filed: the
    /// record whose root is the folder, else one that lists the folder as a worktree, else
    /// one whose own project (a worktree or clone grouped under it) is that folder. A project
    /// whose sessions ran in worktrees is found by its main checkout.
    public static func match(for project: String, in repositories: [ActivityRepository],
                             canonical: (String?) -> String? = { ProjectIdentity.shared.canonical($0) }) -> ActivityRepository? {
        // The one with the most commits, then the newest read.
        func best(_ candidates: [ActivityRepository]) -> ActivityRepository? {
            candidates.max { ($0.commits.count, $0.observedAt) < ($1.commits.count, $1.observedAt) }
        }
        let exact = best(repositories.filter { $0.root == project })
        if let exact, exact.commitHistoryAvailable == true { return exact }
        let viaWorktree = best(repositories.filter { $0.worktrees.contains { $0.path == project } && $0.commitHistoryAvailable == true })
        if let viaWorktree { return viaWorktree }
        let viaProject = best(repositories.filter { (canonical($0.root) == project || $0.worktrees.contains { canonical($0.path) == project }) && $0.commitHistoryAvailable == true })
        return viaProject ?? exact
    }
}
