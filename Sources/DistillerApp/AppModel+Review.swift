import Foundation
import Observation
import DistillerCommunity
import DistillerCore

/// Reviewing pull requests to the community repository, for its collaborators: what a pull
/// request changes, checks of the versions it adds, its recipes installed and played in a
/// workspace apart from the player's games (`ReviewWorkspace`), and the review posted on
/// GitHub. Merging stays on GitHub.
@MainActor
@Observable
final class ReviewSession {
    enum CheckState: Equatable {
        case running(String)
        case done(ComponentCheckResult)
    }

    private let main: DistillerEngine
    private let reviewer: PullRequestReviewer
    private weak var model: AppModel?

    private(set) var pullRequests: [ReviewPullRequest] = []
    var selectedNumber: Int? {
        didSet { if selectedNumber != oldValue { select() } }
    }
    private(set) var changes: PullRequestChanges?
    private(set) var workspace: ReviewWorkspace?
    /// By "tag@version".
    private(set) var checks: [String: CheckState] = [:]
    private(set) var installedGames: [Game] = []
    private(set) var runningGames: Set<String> = []
    /// The review's text, filled in from the checks; the reviewer edits it before posting.
    var reviewText = ""
    /// Workspaces of pull requests that are no longer open (merged or closed).
    private(set) var finishedReviews: [Int] = []
    /// The signed-in reviewer's login.
    private(set) var login: String?
    private(set) var isLoading = false
    private(set) var isWorking = false
    private(set) var message: String?
    var error: String?

    init(main: DistillerEngine, reviewer: PullRequestReviewer, model: AppModel) {
        self.main = main
        self.reviewer = reviewer
        self.model = model
    }

    var repositoryName: String { reviewer.repository.fullName }
    var selected: ReviewPullRequest? { pullRequests.first { $0.number == selectedNumber } }

    /// The reviewer opened this pull request themselves: GitHub doesn't let them approve it or
    /// ask for changes, only merge it.
    var isOwnPullRequest: Bool { changes.map { $0.pullRequest.user.login == login } ?? false }

    /// Removes the workspace of a pull request that's no longer open.
    func removeFinished(_ number: Int) {
        do {
            try ReviewWorkspace.remove(pullRequest: number, main: main)
            finishedReviews.removeAll { $0 == number }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var lastRefresh = Date.distantPast

    /// Refreshes when the window comes forward, at most once a minute (each refresh asks GitHub
    /// for every pull request's files).
    func refreshIfStale() {
        guard !isLoading, Date().timeIntervalSince(lastRefresh) > 60 else { return }
        refresh()
    }

    func refresh() {
        lastRefresh = Date()
        isLoading = true
        error = nil
        Task {
            defer { isLoading = false }
            do {
                if login == nil { login = try? await reviewer.login() }
                pullRequests = try await reviewer.pullRequests()
                let open = Set(pullRequests.map(\.number))
                if let selected = selectedNumber, !open.contains(selected) {
                    // Merged or closed since: its details are out of date.
                    workspace = nil
                    selectedNumber = nil
                }
                if selectedNumber == nil { selectedNumber = pullRequests.first?.number }
                finishedReviews = Array(Set(ReviewWorkspace.existing(main: main).map(\.pullRequest)).subtracting(open)).sorted()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func select() {
        changes = nil
        workspace = nil
        checks = [:]
        installedGames = []
        message = nil
        error = nil
        guard let pull = selected else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                let changes = try await reviewer.changes(in: pull)
                guard selectedNumber == pull.number else { return }
                self.changes = changes
                // A workspace from earlier at the same commit keeps its results and games.
                if ReviewWorkspace.existing(main: main).contains(where: { $0.pullRequest == pull.number && changes.commit.hasPrefix($0.commit) }) {
                    let workspace = try openWorkspace(for: changes)
                    for result in workspace.results { checks["\(result.source)@\(result.version)"] = .done(result) }
                    installedGames = workspace.installedGames
                }
                updateReviewText()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func openWorkspace(for changes: PullRequestChanges) throws -> ReviewWorkspace {
        if let workspace, workspace.commit == changes.commit { return workspace }
        let workspace = try ReviewWorkspace(main: main, pullRequest: changes.pullRequest.number, commit: changes.commit)
        try workspace.useSources(changes.usableSources, published: main.publishedSources)
        try workspace.cloneLibraryBuilds(from: main)
        self.workspace = workspace
        return workspace
    }

    func checkState(_ source: ComponentSource, _ version: ComponentSource.Version) -> CheckState? {
        checks["\(source.tag)@\(version.version)"]
    }

    var isChecking: Bool { checks.values.contains { if case .running = $0 { return true } else { return false } } }

    /// Checks one version (or, with nil, every version the pull request adds), one at a time.
    func check(_ only: (source: ComponentSource, version: ComponentSource.Version)? = nil) {
        guard let changes else { return }
        let targets = only.map { [$0] } ?? changes.versionsToCheck
        error = nil
        Task {
            do {
                let workspace = try openWorkspace(for: changes)
                for (source, version) in targets {
                    let key = "\(source.tag)@\(version.version)"
                    checks[key] = .running("Starting")
                    let result = await workspace.check(source, version: version) { message in
                        Task { @MainActor in self.checks[key] = .running(message) }
                    }
                    checks[key] = .done(result)
                }
                updateReviewText()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Installs a recipe from the pull request into the workspace, with the usual install window.
    func install(_ change: RecipeChange) {
        guard let changes, let recipe = change.recipe, let model else { return }
        error = nil
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let workspace = try openWorkspace(for: changes)
                try await model.install(recipe, into: workspace.engine)
                installedGames = workspace.installedGames
                updateReviewText()
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func play(_ game: Game) {
        guard let workspace else { return }
        do {
            _ = try workspace.engine.launch(game, onExit: { _ in
                Task { @MainActor in self.runningGames.remove(game.id) }
            })
            runningGames.insert(game.id)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func stop(_ game: Game) {
        guard let workspace else { return }
        Task { try? await workspace.engine.stop(game) }
    }

    private func updateReviewText() {
        guard let changes else { return }
        let results = checks.values.compactMap { if case .done(let result) = $0 { return result } else { return nil } }
            .sorted { ($0.source, $0.version) < ($1.source, $1.version) }
        reviewText = ReviewReport.body(
            commit: changes.commit, checks: results,
            recipes: installedGames.map { "Installed \($0.title) from its recipe in a fresh bottle." },
            notes: "", hardware: main.hardware, distillerVersion: DistillerVersion.current
        )
    }

    func submit(_ verdict: ReviewVerdict) {
        guard let changes else { return }
        isWorking = true
        error = nil
        message = nil
        Task {
            defer { isWorking = false }
            do {
                try await reviewer.submit(verdict, on: changes.pullRequest.number, testedCommit: changes.commit, body: reviewText)
                switch verdict {
                case .approve: message = "Approved #\(changes.pullRequest.number). Merge it on GitHub when it's ready."
                case .requestChanges: message = "Asked for changes on #\(changes.pullRequest.number)."
                case .comment: message = "Posted what you tested on #\(changes.pullRequest.number)."
                }
                refresh()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Stops the workspace's games and removes it (its builds, bottles and games).
    func doneReviewing() {
        guard let number = selectedNumber else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            if let workspace {
                for game in workspace.installedGames { try? await workspace.engine.stop(game) }
            }
            do {
                try ReviewWorkspace.remove(pullRequest: number, main: main)
                workspace = nil
                checks = [:]
                installedGames = []
                updateReviewText()
                message = "Removed what #\(number)'s review installed."
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

extension AppModel {
    /// Whether the signed-in account is a collaborator on the community repository, so the
    /// Community tab offers Review Pull Requests. Checked after sign-in and at start.
    func refreshReviewAccess() {
        guard let token = tokenStore.load(), isSignedInToGitHub else {
            canReviewPullRequests = false
            return
        }
        let reviewer = PullRequestReviewer(repository: repository, token: token)
        Task {
            canReviewPullRequests = (try? await reviewer.canReview()) ?? false
        }
    }

    /// The review session, made when the review window opens.
    func openReviewSession() -> ReviewSession? {
        if let reviewSession { return reviewSession }
        guard let engine, let token = tokenStore.load() else { return nil }
        let session = ReviewSession(main: engine, reviewer: PullRequestReviewer(repository: repository, token: token), model: self)
        reviewSession = session
        session.refresh()
        return session
    }
}
