import Foundation
import DistillerCore

/// An open pull request to the community repository that changes sources or recipes.
public struct ReviewPullRequest: Decodable, Equatable, Sendable, Identifiable {
    public var number: Int
    public var title: String
    public var htmlURL: String
    public var draft: Bool?
    public var user: User
    public var head: Head

    public struct User: Decodable, Equatable, Sendable { public var login: String }
    public struct Head: Decodable, Equatable, Sendable {
        public var sha: String
        public var ref: String
        public var repo: Repo?
        public struct Repo: Decodable, Equatable, Sendable {
            public var fullName: String
            enum CodingKeys: String, CodingKey { case fullName = "full_name" }
        }
    }

    public var id: Int { number }

    enum CodingKeys: String, CodingKey {
        case number, title, draft, user, head
        case htmlURL = "html_url"
    }

    /// Where its files are: the contributor's fork, or the repository itself.
    public func headRepository(upstream: String) -> String { head.repo?.fullName ?? upstream }
    public func isFromFork(upstream: String) -> Bool { headRepository(upstream: upstream) != upstream }
}

/// A file a pull request changes.
public struct PullRequestFile: Decodable, Equatable, Sendable {
    public var filename: String
    /// "added", "modified", "removed", "renamed"…
    public var status: String
}

/// A review's verdict on GitHub.
public enum ReviewVerdict: String, Sendable {
    case approve = "APPROVE"
    case requestChanges = "REQUEST_CHANGES"
    case comment = "COMMENT"
}

extension GitHubAPI {
    public func openPullRequests(_ fullName: String) async throws -> [ReviewPullRequest] {
        try await call("GET", "/repos/\(fullName)/pulls?state=open&per_page=100")
    }

    public func pullRequestFiles(_ fullName: String, number: Int) async throws -> [PullRequestFile] {
        try await call("GET", "/repos/\(fullName)/pulls/\(number)/files?per_page=100")
    }

    public func pullRequestHead(_ fullName: String, number: Int) async throws -> String {
        let pull: ReviewPullRequest = try await call("GET", "/repos/\(fullName)/pulls/\(number)")
        return pull.head.sha
    }

    /// Posts a review on the pull request, for exactly `commit` (GitHub marks it outdated if the
    /// pull request changes after).
    public func submitReview(_ fullName: String, number: Int, commit: String, verdict: ReviewVerdict, body: String) async throws {
        let _: EmptyResponse = try await call("POST", "/repos/\(fullName)/pulls/\(number)/reviews", body: [
            "commit_id": commit, "event": verdict.rawValue, "body": body,
        ])
    }
}

/// What a pull request changes in a source, compared with the published one: what a reviewer
/// should look at first.
public struct SourceChange: Equatable, Sendable {
    public var path: String
    /// The source in the pull request (nil when it removes the source or it doesn't read).
    public var source: ComponentSource?
    /// The source on the base branch (nil when it's new).
    public var published: ComponentSource?
    /// Why the pull request's source isn't valid, if it isn't.
    public var problems: [String]
    /// Changes to check closely: a new source, another publisher or repository, a licence,
    /// libraries from another build, D3DMetal, a changed or removed version.
    public var notable: [String]
    /// Versions the pull request adds.
    public var newVersions: [ComponentSource.Version]

    public var isNew: Bool { published == nil }
}

/// A recipe a pull request adds or changes.
public struct RecipeChange: Equatable, Sendable {
    public var path: String
    public var recipe: Recipe?
    public var problems: [String]
    public var isNew: Bool
}

/// Everything a pull request changes that Distiller can test.
public struct PullRequestChanges: Equatable, Sendable {
    public var pullRequest: ReviewPullRequest
    /// The head commit the files were read at.
    public var commit: String
    public var sources: [SourceChange]
    public var recipes: [RecipeChange]
    /// Other files it changes (game details, reports, pictures, anything else).
    public var otherFiles: [String]
}

/// Lets collaborators on the community repository test pull requests before approving them.
public final class PullRequestReviewer: @unchecked Sendable {
    public let repository: CommunityRepository
    let api: GitHubAPI

    public init(repository: CommunityRepository = .default, token: String, session: URLSession = .shared) {
        self.repository = repository
        self.api = GitHubAPI(token: token, session: session)
    }

    /// Whether the signed-in person is a collaborator who can review (GitHub reports write,
    /// maintain or admin access to the repository).
    public func canReview() async throws -> Bool {
        try await api.repository(repository.fullName)?.canPush == true
    }

    /// The signed-in account's login (GitHub doesn't let anyone approve their own pull request).
    public func login() async throws -> String {
        try await api.currentUser().login
    }

    /// Open pull requests that change sources or recipes (drafts last).
    public func pullRequests() async throws -> [ReviewPullRequest] {
        let all = try await api.openPullRequests(repository.fullName)
        var reviewable: [ReviewPullRequest] = []
        for pull in all {
            let files = try await api.pullRequestFiles(repository.fullName, number: pull.number)
            if files.contains(where: { $0.filename.hasPrefix("components/") || $0.filename.hasPrefix("recipes/") }) {
                reviewable.append(pull)
            }
        }
        return reviewable.sorted { ($0.draft == true ? 1 : 0, $0.number) < ($1.draft == true ? 1 : 0, $1.number) }
    }

    /// The pull request's changes, read at its current head commit.
    public func changes(in pull: ReviewPullRequest) async throws -> PullRequestChanges {
        let upstream = repository.fullName
        let head = pull.headRepository(upstream: upstream)
        let files = try await api.pullRequestFiles(upstream, number: pull.number)
        var sources: [SourceChange] = []
        var recipes: [RecipeChange] = []
        var other: [String] = []
        for file in files {
            let path = file.filename
            if Self.isSourcePath(path) {
                let text = file.status == "removed" ? nil : try await api.fileText(head, path: path, ref: pull.head.sha)
                let base = try await api.fileText(upstream, path: path, ref: repository.branch)
                sources.append(Self.sourceChange(path: path, text: text, baseText: base))
            } else if path.hasPrefix("recipes/"), path.hasSuffix(".yaml"), !path.split(separator: "/").contains("..") {
                guard file.status != "removed", let text = try await api.fileText(head, path: path, ref: pull.head.sha) else {
                    recipes.append(RecipeChange(path: path, recipe: nil, problems: ["The pull request removes this recipe."], isNew: false))
                    continue
                }
                do {
                    let recipe = try RecipeLoader.decode(yaml: text)
                    recipes.append(RecipeChange(path: path, recipe: recipe, problems: [], isNew: file.status == "added"))
                } catch {
                    recipes.append(RecipeChange(path: path, recipe: nil, problems: [error.localizedDescription], isNew: file.status == "added"))
                }
            } else {
                other.append(path)
            }
        }
        return PullRequestChanges(pullRequest: pull, commit: pull.head.sha, sources: sources, recipes: recipes, otherFiles: other)
    }

    /// Posts the reviewer's verdict, but only if the pull request is still at the commit they
    /// tested (otherwise they test again).
    public func submit(_ verdict: ReviewVerdict, on number: Int, testedCommit: String, body: String) async throws {
        let current = try await api.pullRequestHead(repository.fullName, number: number)
        guard current == testedCommit else {
            throw GitHubError.invalidResponse("Pull request #\(number) has changed since you tested it (now at \(current.prefix(7))). Test it again before reviewing.")
        }
        try await api.submitReview(repository.fullName, number: number, commit: testedCommit, verdict: verdict, body: body)
    }

    static func isSourcePath(_ path: String) -> Bool {
        path.range(of: "^components/(wine|graphics|winetricks)/[a-z0-9][a-z0-9-]{1,39}\\.yaml$", options: .regularExpression) != nil
    }

    static func sourceChange(path: String, text: String?, baseText: String?) -> SourceChange {
        let published = baseText.flatMap { try? ComponentSource.decode(yaml: $0) }
        var problems: [String] = []
        var source: ComponentSource?
        if let text {
            do {
                source = try YAMLComponentSource.read(text)
                problems = source?.problems ?? []
            } catch {
                problems = ["It doesn't read as a source: \(error.localizedDescription)"]
            }
        } else {
            problems = ["The pull request removes this source; players' games may stay on its versions."]
        }
        let notable = source.map { notableChanges(from: published, to: $0) } ?? []
        let known = Set(published?.versions.map(\.version) ?? [])
        let newVersions = source?.versions.filter { !known.contains($0.version) } ?? []
        return SourceChange(path: path, source: source, published: published, problems: problems, notable: notable, newVersions: newVersions)
    }

    /// What to check closely between the published source and the pull request's.
    public static func notableChanges(from old: ComponentSource?, to new: ComponentSource) -> [String] {
        guard let old else {
            var notes = ["A new source: check the publisher (\(new.publisher), \(new.homepage)), where it comes from, and its licence (\(new.license))."]
            if let from = new.librariesFrom { notes.append("Takes libraries from \(from).") }
            if new.containsD3DMetal == true { notes.append("Labelled as including D3DMetal.") }
            return notes
        }
        var notes: [String] = []
        if old.publisher != new.publisher || old.homepage != new.homepage {
            notes.append("Publisher changes from \(old.publisher) (\(old.homepage)) to \(new.publisher) (\(new.homepage)).")
        }
        if old.watch != new.watch { notes.append("Where new versions are found changes (watch).") }
        if old.license != new.license { notes.append("Licence changes from \(old.license) to \(new.license).") }
        if old.librariesFrom != new.librariesFrom { notes.append("Libraries from changes from \(old.librariesFrom ?? "none") to \(new.librariesFrom ?? "none").") }
        if (old.containsD3DMetal ?? false) != (new.containsD3DMetal ?? false) {
            notes.append(new.containsD3DMetal == true ? "Now labelled as including D3DMetal." : "No longer labelled as including D3DMetal.")
        }
        if old.provides != new.provides { notes.append("What it provides changes.") }
        if old.recommended != new.recommended { notes.append(new.recommended == true ? "Becomes its family's recommended source." : "Is no longer recommended.") }
        for version in old.versions {
            guard let now = new.listedVersion(version.version) else {
                notes.append("Removes version \(version.version) (games may stay on it).")
                continue
            }
            if now.url != version.url || now.sha256 != version.sha256 {
                notes.append("Changes the download or checksum of version \(version.version), which was already published.")
            }
            if now.problem != version.problem {
                notes.append(now.problem.map { "Marks \(version.version): \($0)" } ?? "Clears the problem noted for \(version.version).")
            }
        }
        return notes
    }
}

/// Reads a source from a pull request without throwing away a schema mismatch's detail.
enum YAMLComponentSource {
    static func read(_ text: String) throws -> ComponentSource {
        try ComponentSource.decodeUnchecked(yaml: text)
    }
}

extension PullRequestChanges {
    /// The pull request's sources that are valid, for the review workspace.
    public var usableSources: [ComponentSource] {
        sources.compactMap { $0.problems.isEmpty ? $0.source : nil }
    }

    /// Every version the pull request adds, with its source, to check.
    public var versionsToCheck: [(source: ComponentSource, version: ComponentSource.Version)] {
        sources.flatMap { change in
            change.problems.isEmpty ? change.newVersions.compactMap { version in change.source.map { ($0, version) } } : []
        }
    }
}

/// The text of a review: what was tested, on what, and the reviewer's notes. Shown to the
/// reviewer, who can edit it, before it's posted.
public enum ReviewReport {
    public static func body(commit: String, checks: [ComponentCheckResult], recipes: [String], notes: String,
                            hardware: HardwareProfile, distillerVersion: String) -> String {
        var parts = ["Tested in Distiller \(distillerVersion) at \(commit.prefix(7)), on \(hardware.hardwareKey)."]
        if !checks.isEmpty { parts.append(checks.map(\.summary).joined(separator: "\n\n")) }
        if !recipes.isEmpty { parts.append(recipes.map { "- \($0)" }.joined(separator: "\n")) }
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { parts.append(trimmed) }
        return parts.joined(separator: "\n\n")
    }
}
