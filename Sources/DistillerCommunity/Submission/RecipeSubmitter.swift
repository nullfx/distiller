import Foundation
import Yams
import DistillerCore

/// One problem found before submitting. Errors block the submission; warnings don't.
public struct SubmissionIssue: Equatable, Sendable, Identifiable {
    public enum Severity: String, Sendable { case error, warning }
    public var severity: Severity
    public var message: String
    public var id: String { message }

    public init(severity: Severity, message: String) {
        self.severity = severity
        self.message = message
    }
}

/// What the community repository will see, and the checks run before it's sent.
public enum SubmissionPlan {
    public static func recipePath(_ recipe: Recipe) -> String {
        "recipes/\(recipe.game.slug)/\(recipe.id).yaml"
    }

    /// `reports/<game>/<recipe>/<login>-<yyyymmdd>.yaml`, a valid report file name.
    public static func reportPath(_ recipe: Recipe, login: String, date: Date) -> String {
        let user = RecipeDraft.makeSlug(login)
        return "reports/\(recipe.game.slug)/\(recipe.id)/\(user)-\(dayStamp(date).replacingOccurrences(of: "-", with: "")).yaml"
    }

    /// "recipe/<game>/<recipe>", with "-update" for a revision of a merged recipe and "-2" and
    /// so on when the name is taken.
    public static func branchName(_ recipe: Recipe, isUpdate: Bool = false, attempt: Int = 1) -> String {
        let base = "recipe/\(recipe.game.slug)/\(recipe.id)\(isUpdate ? "-update" : "")"
        return attempt <= 1 ? base : "\(base)-\(attempt)"
    }

    public static func gamePath(_ slug: String) -> String { "games/\(slug).yaml" }

    /// The game's icon in the catalogue: one per game, added with its first recipe.
    public static func iconPath(_ slug: String) -> String { "media/\(slug)/icon.png" }

    /// The recipe's nth screenshot (1-based; 1 is the cover), from its community check.
    public static func screenshotPath(_ recipe: Recipe, number: Int) -> String {
        "media/\(recipe.game.slug)/\(recipe.id)/\(number).jpg"
    }

    /// A launcher stage's file: `stages/<launcher slug>/<stage id>.yaml`.
    public static func stagePath(_ stage: Stage) -> String { "stages/\(stage.ref).yaml" }

    public static func stageYAML(_ stage: Stage) throws -> String {
        "# \(stage.launcher.title)\(stage.name.map { ": \($0)" } ?? ""). Added from Distiller.\n" + (try StagedRecipe.encodeStage(stage))
    }

    public static func gameYAML(_ details: GameDetails) throws -> String {
        "# \(details.title). Added from Distiller.\n" + (try YAMLEncoder().encode(GameFile(details)))
    }

    /// The recipe as submitted: the player's GitHub login added to `authors`.
    public static func prepared(_ recipe: Recipe, login: String) -> Recipe {
        var recipe = recipe
        var authors = recipe.authors ?? []
        if !authors.contains(where: { $0.caseInsensitiveCompare(login) == .orderedSame }) {
            authors.append(login)
        }
        recipe.authors = authors
        return recipe
    }

    public static func recipeYAML(_ recipe: Recipe) throws -> String {
        "# \(recipe.game.title): \(recipe.name ?? recipe.id). Submitted from Distiller.\n" + (try RecipeLoader.encode(recipe))
    }

    public static func pullRequestTitle(_ recipe: Recipe, isUpdate: Bool) -> String {
        "\(isUpdate ? "Update" : "Add") recipe: \(recipe.game.title) (\(recipe.id))"
    }

    public static func pullRequestBody(_ recipe: Recipe, hardware: HardwareProfile, report: ReportDraft?, media: SubmissionMedia = SubmissionMedia(),
                                       stages: [Stage] = [], newStages: [Stage] = []) -> String {
        let bottle = stages.first { $0.ref == recipe.stages?.first?.uses }
        let stack = bottle?.stack ?? recipe.stack
        var lines = [
            "## What this changes",
            "",
            "\(recipe.forkedFrom == nil ? "New recipe" : "A fork of `\(recipe.forkedFrom!)`") for **\(recipe.game.title)** (`\(recipe.game.slug)/\(recipe.id)`), submitted from Distiller.",
            "",
            "- Graphics: \(stack.graphics.displayName)",
            "- Wine: \(stack.runner.source ?? stack.runner.family)\(stack.runner.version.map { " \($0)" } ?? "")\(stack.runner.minVersion.map { " (\($0) or later)" } ?? "")",
            "- Made on: \(hardware.summary)",
        ]
        if let uses = recipe.stages, !uses.isEmpty {
            let chain = uses.map { use in stages.first { $0.ref == use.uses }.map { "\($0.launcher.title) (`\($0.ref)`)" } ?? "`\(use.uses)`" }
            lines.append("- Runs through: \(chain.joined(separator: " ▸ "))")
            for stage in newStages {
                lines.append("- Adds the \(stage.kind == .bottle ? "bottle" : "launch") stage `\(stagePath(stage))`\(stage.kind == .bottle ? ": a bottle every game that uses it shares, for the maintainer's review" : "")")
            }
        }
        if let report {
            let measured = report.measured.map { ", measured \(Int($0.fpsAverage.rounded())) FPS average" } ?? ", not measured"
            lines.append("- Includes a report: **\(report.stars) of 5 stars**\(report.crashed ? ", crashed" : "")\(measured), scoring \(Int(report.score.rounded()))")
        }
        if !media.screenshots.isEmpty {
            let paths = media.screenshots.indices.map { "`\(screenshotPath(recipe, number: $0 + 1))`" }
            lines.append("- Includes \(paths.count == 1 ? "a screenshot" : "\(paths.count) screenshots") from the community check: \(paths.joined(separator: ", "))")
        }
        if media.icon != nil {
            lines.append("- Includes the game's icon, if the catalogue has none yet: `\(iconPath(recipe.game.slug))`")
        }
        if let notes = recipe.notes, !notes.isEmpty {
            lines += ["", "> " + notes.replacingOccurrences(of: "\n", with: "\n> ")]
        }
        lines += [
            "",
            "## Checklist",
            "",
            "- [x] Distiller validated the recipe before submitting it.",
            "- [ ] `python scripts/build_index.py --check` passes (the Validate check runs it).",
            "- [x] Every `download` step points at an official source and has the correct `sha256`.",
        ]
        if recipe.isStaged {
            lines += [
                "- [x] The launcher was installed from its publisher's official installer (its bottle stage), and the launcher installed the game.",
                "- [x] Distiller vouched for it: its install log shows the launcher set up from its stage and the game installed by the launcher, with nothing else run in the bottle, and the game ran.",
            ]
        } else {
            lines += [
            recipe.game.installer?.url == nil
                ? "- [x] `game.installer.page` is the publisher's official download page, and the recipe installs the installer the player downloads there (checked by \(recipe.game.installer?.updates == true ? "its publisher's signature" : "its SHA-256"))."
                : "- [x] `game.installer.url` is the publisher's official installer, and the recipe installs from it.",
            "- [x] Distiller's community check passed: it installed the game from that installer in a fresh bottle and the game reached its login or menu.",
            ]
        }
        lines += [
            "- [x] Any screenshot is the contributor's own capture, made by Distiller during the community check or while playing with this recipe.",
            "- [x] I agree to license my contribution under this repository's MIT license (pictures in `media/` stay the publisher's).",
        ]
        return lines.joined(separator: "\n")
    }

    /// The checks for sharing a launcher's game (`recipe` as `DistillerEngine.stagedRecipe`
    /// makes it): its chain holds together, its launcher has an official installer, and its
    /// install logs vouch for it (`check`).
    public static func stagedIssues(for game: Game, recipe: Recipe, stages: [String: Stage], check: StagedCheck, repository: CommunityRepository) -> [SubmissionIssue] {
        var issues: [SubmissionIssue] = []
        func error(_ message: String) { issues.append(SubmissionIssue(severity: .error, message: message)) }
        if !repository.isConfiguredForSubmissions {
            error(GitHubError.notConfigured.errorDescription ?? "Submitting isn't set up.")
        }
        do {
            try RecipeLoader.validate(recipe)
            try StagedRecipe.check(recipe, stages: stages)
            for stage in stages.values { try StagedRecipe.validate(stage) }
        } catch {
            issues.append(SubmissionIssue(severity: .error, message: error.localizedDescription))
        }
        for stage in stages.values where stage.kind == .bottle {
            guard let installer = stage.installer else {
                error("\(stage.launcher.title) needs its official public installer (its download link from the publisher): other players set it up from it.")
                continue
            }
            if (stage.install ?? []).contains(where: { step in
                switch step {
                case .download(let download): return download.url != installer.url
                case .userDownload(let download): return download.page != installer.page || installer.url != nil
                case .userFile, .userFolder: return true
                default: return false
                }
            }) {
                error("\(stage.launcher.title)'s setup may only download its official installer, with nothing of your own.")
            }
        }
        // A full check in a fresh bottle stands in for what the logs can't vouch for.
        let fullCheck = game.communityCheck.map { $0.fromInstallLog != true } == true && CommunityCheck.isCurrent(game)
        if !fullCheck { for problem in check.problems { error(problem) } }
        if !fullCheck, !check.launcher.isProven || !check.game.isProven {
            error("Run the community check: Distiller sets up \(stages.values.first { $0.kind == .bottle }?.launcher.title ?? "the launcher") in a fresh bottle from its installer, you sign in, it installs \(game.title), and the game starts.")
        }
        if recipe.game.slug.hasPrefix("example-") {
            error("Game slugs starting with \"example-\" are reserved for the repository's samples.")
        }
        if (recipe.notes ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            issues.append(SubmissionIssue(severity: .warning, message: "Add notes for other players: which version of the game you used and anything that needed fixing."))
        }
        return issues
    }

    /// Checks beyond `RecipeLoader.validate` that matter for a shared recipe.
    public static func issues(for game: Game, recipe: Recipe, repository: CommunityRepository) -> [SubmissionIssue] {
        var issues: [SubmissionIssue] = []
        func error(_ message: String) { issues.append(SubmissionIssue(severity: .error, message: message)) }
        func warning(_ message: String) { issues.append(SubmissionIssue(severity: .warning, message: message)) }

        if !repository.isConfiguredForSubmissions {
            error(GitHubError.notConfigured.errorDescription ?? "Submitting isn't set up.")
        }
        do {
            try RecipeLoader.validate(recipe)
        } catch {
            issues.append(SubmissionIssue(severity: .error, message: error.localizedDescription))
        }
        if recipe.launch == nil {
            error("Choose the program to launch before sharing the recipe.")
        }
        // Shared recipes install from the publisher's official installer, and Distiller has to
        // prove that works (the community check) before anything is submitted.
        if game.recipe.game.installer == nil {
            error("Add the game's official public installer (its download link from the publisher). Shared recipes install from it.")
        } else if game.communityCheck == nil {
            error("Run the community check: Distiller installs the game from its public installer in a fresh bottle and starts it, to prove the recipe works for other players.")
        } else if !CommunityCheck.isCurrent(game) {
            error("The recipe changed since its community check passed. Run the check again.")
        }
        if recipe.game.slug.hasPrefix("example-") {
            error("Game slugs starting with \"example-\" are reserved for the repository's samples.")
        }
        if let installer = recipe.game.installer, (recipe.install ?? []).contains(where: { step in
            switch step {
            case .download(let download): return download.url != installer.url
            case .userDownload(let download): return download.page != installer.page || installer.url != nil
            default: return false
            }
        }) {
            error("Shared recipes may only download the game's official installer: from its link (game.installer.url) or, when it has none, from its download page (game.installer.page).")
        }
        if game.lastPlayedAt == nil {
            warning("You haven't played the game with this recipe yet. Launch it at least once so you know it works.")
        }
        if (recipe.notes ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            warning("Add notes for other players: which version of the game you used and anything that needed fixing.")
        }
        return issues
    }

    static func dayStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

/// Where a submitted pull request stands.
public struct SubmissionStatus: Equatable, Sendable {
    public enum State: String, Sendable { case open, merged, closed }
    public enum Checks: String, Sendable { case none, pending, passing, failing }

    public var state: State
    public var checks: Checks
    public var url: URL

    public var summary: String {
        switch state {
        case .merged: return "Merged. It appears in Community once the index is rebuilt."
        case .closed: return "Closed without merging."
        case .open:
            switch checks {
            case .none: return "Waiting for review. Checks haven't started; a maintainer may need to approve them."
            case .pending: return "Checks are running."
            case .passing: return "Checks passed. Waiting for a maintainer to review and merge."
            case .failing: return "Checks failed. Open the pull request to see why, fix the recipe and submit again."
            }
        }
    }
}

/// Sends a recipe to the community repository the standard GitHub way: a new branch with
/// one commit (recipe, optional report, and the game's file when it's new), then a pull
/// request. Maintainers' branches go in the community repository itself; everyone else's go
/// in their fork. Nothing is pushed to the base branch. The repository's Validate workflow
/// checks the pull request, a maintainer merges it, and the published index then includes it.
public final class RecipeSubmitter: @unchecked Sendable {
    public let repository: CommunityRepository
    let api: GitHubAPI
    let sleep: @Sendable (Int) async throws -> Void

    public init(
        repository: CommunityRepository,
        token: String,
        session: URLSession = .shared,
        sleep: @escaping @Sendable (Int) async throws -> Void = { seconds in try await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000) }
    ) {
        self.repository = repository
        self.api = GitHubAPI(token: token, session: session)
        self.sleep = sleep
    }

    public func signedInUser() async throws -> GitHubUser {
        try await api.currentUser()
    }

    /// Works out where a submission will go: whether the user maintains the repository (the
    /// branch goes there directly) or works through a fork, whether the game exists upstream,
    /// and where the recipe goes among the game's published configurations (`placement`).
    public func target(for recipe: Recipe, stages: [String: Stage] = [:]) async throws -> SubmissionTarget {
        guard repository.isConfiguredForSubmissions else { throw GitHubError.notConfigured }
        let user = try await api.currentUser()
        let upstream = repository.fullName
        let isMaintainer = try await api.repository(upstream)?.canPush ?? false
        let gameExists = try await api.fileExists(upstream, path: SubmissionPlan.gamePath(recipe.game.slug), ref: repository.branch)
        let placed = try await placement(for: recipe, login: user.login, stages: stages)
        return SubmissionTarget(isMaintainer: isMaintainer, gameExists: gameExists, recipeID: placed.id, placement: placed.placement)
    }

    /// Where `recipe` goes among its game's published recipes, and the ID it's submitted as.
    /// The published recipes with its configuration (same `ConfigurationID.digest`) are its
    /// variants: one with the same settings means it's already published; the user's own
    /// (`recipe.id` is it, and the published file lists them as an author) is revised; else
    /// it's the next variant, or the first of a new configuration. A published configuration
    /// whose ID shares the first 8 hex characters but isn't this one means a collision, and the
    /// ID uses 12. Variants never replace each other, so maintainers add variants too.
    func placement(for recipe: Recipe, login: String, stages: [String: Stage] = [:]) async throws -> (id: String, placement: SubmissionTarget.Placement) {
        let slug = recipe.game.slug
        let digest = ConfigurationID.digest(recipe, stages: stages)
        let names = try await api.directoryEntries(repository.fullName, path: "recipes/\(slug)", ref: repository.branch)
        var collision = false
        var variants: [(id: String, recipe: Recipe, number: Int)] = []
        for name in names where name.hasSuffix(".yaml") {
            let id = String(name.dropLast(5))
            guard let parsed = ConfigurationID.parse(id, slug: slug), digest.hasPrefix(parsed.hash),
                  let text = try await api.fileText(repository.fullName, path: "recipes/\(slug)/\(name)", ref: repository.branch),
                  let published = try? RecipeLoader.decode(yaml: text) else { continue }
            if ConfigurationID.digest(published, stages: stages) == digest {
                variants.append((id, published, parsed.variant))
            } else if parsed.hash.count == ConfigurationID.shortLength {
                collision = true
            }
        }
        let base = ConfigurationID.make(recipe, length: collision ? ConfigurationID.longLength : ConfigurationID.shortLength, stages: stages)
        variants = variants.filter { ConfigurationID.base($0.id, slug: slug) == base }
        let settings = CommunityCheck.fingerprint(recipe)
        if let same = variants.first(where: { CommunityCheck.fingerprint($0.recipe) == settings }) {
            return (same.id, .alreadyPublished(same.id))
        }
        if let own = variants.first(where: { $0.id == recipe.id }),
           (own.recipe.authors ?? []).contains(where: { $0.caseInsensitiveCompare(login) == .orderedSame }) {
            return (own.id, .revision)
        }
        guard let highest = variants.map(\.number).max() else { return (base, .newConfiguration) }
        return (ConfigurationID.id(base: base, variant: highest + 1), .newVariant(highest + 1))
    }

    /// Submits `recipe` as a pull request. Maintainers (who can push to the community
    /// repository) get a new branch there; everyone else gets one on their fork. Nothing is
    /// ever pushed to the base branch. The commit adds `games/<slug>.yaml` from `game` when
    /// the repository doesn't have the game yet. A recipe that already exists upstream is
    /// revised (an "-update" branch) when the user is a maintainer or one of its authors.
    /// With `previous` (an earlier submission whose pull request is still open), the new
    /// version is pushed to the same branch, which updates that pull request.
    public func submit(
        _ recipe: Recipe,
        report: ReportDraft?,
        hardware: HardwareProfile,
        previous: RecipeSubmission?,
        game: GameDetails? = nil,
        media: SubmissionMedia = SubmissionMedia(),
        stages: [String: Stage] = [:],
        date: Date = Date(),
        progress: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> RecipeSubmission {
        guard repository.isConfiguredForSubmissions else { throw GitHubError.notConfigured }
        let upstream = repository.fullName
        let base = repository.branch

        progress("Checking your GitHub account")
        let user = try await api.currentUser()
        // A staged recipe's configuration needs its stages; it comes with its ID already.
        var recipe = SubmissionPlan.prepared(recipe.isStaged ? recipe : ConfigurationID.assigned(recipe), login: user.login)
        recipe.schema = recipe.sharedSchemaVersion
        let isMaintainer = try await api.repository(upstream)?.canPush ?? false

        // Its ID among the game's published configurations; an open pull request for the same
        // configuration keeps the ID it was sent with.
        progress("Looking at \(recipe.game.title)'s published recipes")
        let placed: (id: String, placement: SubmissionTarget.Placement)
        if let previous, previous.repository == upstream,
           let previousID = previous.recipePath.split(separator: "/").last.map({ String($0.dropLast(5)) }),
           ConfigurationID.describes(previousID, recipe, stages: stages),
           let pull = try? await api.pullRequest(upstream, number: previous.pullRequest), pull.state == "open" {
            placed = (previousID, .newConfiguration)
        } else {
            placed = try await placement(for: recipe, login: user.login, stages: stages)
        }
        if case .alreadyPublished(let id) = placed.placement { throw GitHubError.alreadyPublished(id: id) }
        recipe.id = placed.id
        try RecipeLoader.validate(recipe)
        let recipePath = SubmissionPlan.recipePath(recipe)

        var files: [String: RepositoryFile] = [recipePath: .text(try SubmissionPlan.recipeYAML(recipe))]
        // The stages it uses that the repository doesn't have yet go in the same pull request.
        var newStages: [Stage] = []
        for use in recipe.stages ?? [] {
            guard let stage = stages[use.uses] else { throw DistillerError.invalidRecipe("stage \(use.uses) isn't available.") }
            let path = SubmissionPlan.stagePath(stage)
            if try await !api.fileExists(upstream, path: path, ref: base) {
                files[path] = .text(try SubmissionPlan.stageYAML(stage))
                newStages.append(stage)
            }
        }
        if let report {
            files[SubmissionPlan.reportPath(recipe, login: user.login, date: date)] =
                .text(try SubmissionPlan.reportYAML(report, recipe: recipe, hardware: hardware, date: date))
        }
        let gamePath = SubmissionPlan.gamePath(recipe.game.slug)
        if try await !api.fileExists(upstream, path: gamePath, ref: base) {
            guard let game, game.problems.isEmpty else { throw GitHubError.gameDetailsNeeded(slug: recipe.game.slug) }
            files[gamePath] = .text(try SubmissionPlan.gameYAML(game))
        }
        // The icon is the game's, so it's only added when the catalogue has none; the
        // screenshots belong to this recipe and replace any earlier ones (extra old ones are removed).
        let iconPath = SubmissionPlan.iconPath(recipe.game.slug)
        if let icon = media.icon, try await !api.fileExists(upstream, path: iconPath, ref: base) {
            files[iconPath] = .binary(icon)
        }
        if !media.screenshots.isEmpty {
            for (offset, screenshot) in media.screenshots.enumerated() {
                files[SubmissionPlan.screenshotPath(recipe, number: offset + 1)] = .binary(screenshot)
            }
            for number in stride(from: media.screenshots.count + 1, through: CommunityMedia.maxSharedScreenshots, by: 1) {
                let path = SubmissionPlan.screenshotPath(recipe, number: number)
                if try await api.fileExists(upstream, path: path, ref: base) { files[path] = .delete }
            }
        }

        // An open pull request from an earlier submission: push to its branch again.
        if let previous, previous.repository == upstream, previous.recipePath == recipePath,
           let pull = try? await api.pullRequest(upstream, number: previous.pullRequest), pull.state == "open",
           let head = try await api.branchHead(previous.fork, branch: previous.branch) {
            progress("Updating your pull request")
            let commit = try await commit(files, onto: head, in: previous.fork, message: "Update \(recipePath)")
            try await api.updateBranch(previous.fork, branch: previous.branch, sha: commit)
            var result = previous
            result.updatedAt = date
            result.recipeFingerprint = CommunityCheck.fingerprint(recipe)
            return result
        }

        let isUpdate = placed.placement == .revision

        // Maintainers branch in the community repository itself; others in their fork.
        let target: String
        if isMaintainer {
            target = upstream
        } else {
            progress("Preparing your copy of \(upstream)")
            target = try await ensureFork(of: upstream, login: user.login)
            _ = await api.mergeUpstream(fork: target, branch: base)
        }
        guard let parent = try await api.branchHead(upstream, branch: base) else {
            throw GitHubError.invalidResponse("\(upstream) has no \(base) branch.")
        }
        var branch = SubmissionPlan.branchName(recipe, isUpdate: isUpdate)
        var attempt = 1
        while try await api.branchHead(target, branch: branch) != nil {
            attempt += 1
            branch = SubmissionPlan.branchName(recipe, isUpdate: isUpdate, attempt: attempt)
        }
        guard branch != base else { throw GitHubError.invalidResponse("refusing to push to \(base).") }

        progress(isUpdate ? "Committing the revised recipe" : "Committing the recipe")
        let commit = try await commit(files, onto: parent, in: target, message: "\(isUpdate ? "Update" : "Add") \(recipePath)")
        try await api.createBranch(target, branch: branch, sha: commit)

        progress("Opening the pull request")
        let head = isMaintainer ? branch : "\(target.split(separator: "/").first.map(String.init) ?? user.login):\(branch)"
        let pull = try await api.createPullRequest(
            upstream,
            title: SubmissionPlan.pullRequestTitle(recipe, isUpdate: isUpdate),
            head: head,
            base: base,
            body: SubmissionPlan.pullRequestBody(recipe, hardware: hardware, report: report, media: media,
                                                 stages: Array(stages.values), newStages: newStages)
        )
        return RecipeSubmission(
            repository: upstream, pullRequest: pull.number, url: pull.htmlURL, fork: target, branch: branch,
            recipePath: recipePath, submittedAt: date, recipeFingerprint: CommunityCheck.fingerprint(recipe)
        )
    }

    public func status(of submission: RecipeSubmission) async throws -> SubmissionStatus {
        let pull = try await api.pullRequest(submission.repository, number: submission.pullRequest)
        let state: SubmissionStatus.State = pull.merged == true ? .merged : (pull.state == "open" ? .open : .closed)
        let runs = (try? await api.checkRuns(submission.repository, sha: pull.head.sha)) ?? []
        let checks: SubmissionStatus.Checks
        if runs.isEmpty {
            checks = .none
        } else if runs.contains(where: { $0.status != "completed" }) {
            checks = .pending
        } else if runs.allSatisfy({ ["success", "neutral", "skipped"].contains($0.conclusion ?? "") }) {
            checks = .passing
        } else {
            checks = .failing
        }
        return SubmissionStatus(state: state, checks: checks, url: URL(string: pull.htmlURL) ?? repository.webURL)
    }

    // MARK: Steps

    /// The player's fork of `upstream`, created if needed and waited for until it's usable.
    func ensureFork(of upstream: String, login: String) async throws -> String {
        let upstreamName = String(upstream.split(separator: "/").last ?? "")
        if let existing = try await api.repository("\(login)/\(upstreamName)"),
           existing.fork, existing.parent?.fullName.caseInsensitiveCompare(upstream) == .orderedSame {
            return existing.fullName
        }
        let fork = try await api.createFork(of: upstream)
        for _ in 0..<30 {
            if try await api.branchHead(fork.fullName, branch: fork.defaultBranch) != nil {
                return fork.fullName
            }
            try await sleep(2)
        }
        throw GitHubError.forkNotReady(fork.fullName)
    }

    func commit(_ files: [String: RepositoryFile], onto parent: String, in repository: String, message: String) async throws -> String {
        let baseTree = try await api.treeOfCommit(repository, sha: parent)
        let tree = try await api.createTree(repository, baseTree: baseTree, files: files)
        return try await api.createCommit(repository, message: message, tree: tree, parents: [parent])
    }
}
