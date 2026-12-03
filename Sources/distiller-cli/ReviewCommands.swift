import ArgumentParser
import DistillerCommunity
import DistillerCore
import Foundation

/// Testing pull requests to the community repository before approving them, for its
/// collaborators. Each pull request is tested in its own workspace (`ReviewWorkspace`), apart
/// from your library.
struct ReviewCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "review",
        abstract: "Test pull requests to the community repository (new Wine versions, sources, recipes), then approve them or ask for changes.",
        discussion: """
            For collaborators on the community repository (sign in first: distiller github login). Each pull \
            request is tested in a workspace of its own, apart from your games: sources and recipes as the pull \
            request has them, on top of the published ones. Merging stays on GitHub.
            """,
        subcommands: [List.self, Show.self, Test.self, Install.self, Launch.self, Approve.self, RequestChanges.self, Done.self]
    )

    static func reviewer() async throws -> PullRequestReviewer {
        guard let token = KeychainTokenStore().load() else {
            throw ValidationError("Sign in to GitHub first: distiller github login (reviewing is for collaborators on the community repository).")
        }
        let reviewer = PullRequestReviewer(token: token)
        guard try await reviewer.canReview() else {
            throw ValidationError("Reviewing is for collaborators on \(reviewer.repository.fullName); your GitHub account isn't one.")
        }
        return reviewer
    }

    static func pullRequest(_ number: Int, reviewer: PullRequestReviewer) async throws -> ReviewPullRequest {
        guard let pull = try await reviewer.pullRequests().first(where: { $0.number == number }) else {
            throw ValidationError("#\(number) isn't an open pull request that changes sources or recipes. See: distiller review list")
        }
        return pull
    }

    /// The pull request's changes and its workspace at its current commit, with its sources.
    static func workspace(_ number: Int) async throws -> (PullRequestChanges, ReviewWorkspace, DistillerEngine) {
        let reviewer = try await reviewer()
        let changes = try await reviewer.changes(in: try await pullRequest(number, reviewer: reviewer))
        let main = try makeEngine()
        let workspace = try ReviewWorkspace(main: main, pullRequest: number, commit: changes.commit)
        try workspace.useSources(changes.usableSources, published: main.publishedSources)
        try workspace.cloneLibraryBuilds(from: main)
        return (changes, workspace, main)
    }

    /// Runs another command against the workspace's library.
    static func inWorkspace(_ workspace: ReviewWorkspace, _ run: () async throws -> Void) async throws {
        setenv("DISTILLER_HOME", workspace.engine.paths.root.path, 1)
        defer { unsetenv("DISTILLER_HOME") }
        try await run()
    }

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List open pull requests that change sources or recipes.")

        func run() async throws {
            let reviewer = try await ReviewCommand.reviewer()
            let pulls = try await reviewer.pullRequests()
            if pulls.isEmpty { print("No open pull requests change sources or recipes.") }
            for pull in pulls {
                let fork = pull.isFromFork(upstream: reviewer.repository.fullName) ? ", from a fork" : ""
                print("#\(pull.number)\t\(pull.title)  (\(pull.user.login)\(fork)\(pull.draft == true ? ", draft" : ""), \(pull.head.sha.prefix(7)))")
            }
        }
    }

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show what a pull request changes, and what to check closely.")

        @Argument(help: "The pull request's number.")
        var number: Int

        func run() async throws {
            let reviewer = try await ReviewCommand.reviewer()
            let pull = try await ReviewCommand.pullRequest(number, reviewer: reviewer)
            let changes = try await reviewer.changes(in: pull)
            print("#\(pull.number) \(pull.title), by \(pull.user.login)\(pull.isFromFork(upstream: reviewer.repository.fullName) ? " (from a fork)" : "") at \(changes.commit.prefix(7))")
            print(pull.htmlURL)
            for change in changes.sources {
                print("\nSource \(change.path)\(change.isNew ? " (new)" : "")")
                change.problems.forEach { print("  Problem: \($0)") }
                change.notable.forEach { print("  Check: \($0)") }
                for version in change.newVersions {
                    print("  Adds \(version.version): \(version.url)\n    sha256 \(version.sha256)\(version.problem.map { "\n    problem: \($0)" } ?? "")")
                }
            }
            for change in changes.recipes {
                print("\nRecipe \(change.path)\(change.isNew ? " (new)" : "")\(change.recipe.map { ": \($0.game.title)" } ?? "")")
                change.problems.forEach { print("  Problem: \($0)") }
            }
            if !changes.otherFiles.isEmpty { print("\nAlso changes: " + changes.otherFiles.joined(separator: ", ")) }
            print("\nTest it with: distiller review test \(number)")
        }
    }

    struct Test: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Check every version a pull request adds: download and checksum, libraries, and for Wine, that it makes a bottle.")

        @Argument(help: "The pull request's number.")
        var number: Int

        @Option(help: "Only this source (its tag).")
        var only: String?

        func run() async throws {
            let (changes, workspace, _) = try await ReviewCommand.workspace(number)
            let checks = changes.versionsToCheck.filter { only == nil || $0.source.tag == only }
            for change in changes.sources where !change.problems.isEmpty {
                print("\(change.path) can't be tested: \(change.problems.joined(separator: " "))")
            }
            if checks.isEmpty { print("No new versions to check\(only.map { " in \($0)" } ?? "").") }
            var failed = false
            for (source, version) in checks {
                print("Checking \(source.name) \(version.version)…")
                let result = await workspace.check(source, version: version) { print("  \($0)") }
                print(result.summary + "\n")
                failed = failed || !result.passed
            }
            for recipe in changes.recipes where recipe.recipe != nil {
                print("Recipe \(recipe.path): install it to test with: distiller review install \(number) \(recipe.path)")
            }
            if failed { throw ExitCode.failure }
        }
    }

    struct Install: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Install a recipe from a pull request into its workspace (with the pull request's sources).")

        @Argument(help: "The pull request's number.")
        var number: Int

        @Argument(help: "The recipe's path in the repository, such as recipes/my-game/steam.yaml.")
        var path: String

        @Option(name: .customLong("file"), help: "A file for a user_file or user_download step, as id=path.")
        var files: [String] = []

        @Option(name: .customLong("folder"), help: "A folder for a user_folder step, as id=path.")
        var folders: [String] = []

        func run() async throws {
            let (changes, workspace, _) = try await ReviewCommand.workspace(number)
            guard let recipe = changes.recipes.first(where: { $0.path == path })?.recipe else {
                throw ValidationError("#\(number) doesn't add or change a recipe that reads at \(path). See: distiller review show \(number)")
            }
            let file = workspace.engine.paths.root.appendingPathComponent("recipe-\(recipe.id).yaml")
            try RecipeLoader.encode(recipe).write(to: file, atomically: true, encoding: .utf8)
            var arguments = [file.path]
            files.forEach { arguments += ["--file", $0] }
            folders.forEach { arguments += ["--folder", $0] }
            try await ReviewCommand.inWorkspace(workspace) {
                var install = try InstallCommand.parse(arguments)
                try await install.run()
            }
            print("Start it with: distiller review launch \(number) <game id> (distiller review launch \(number) lists them)")
        }
    }

    struct Launch: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Start a game installed in a pull request's workspace (without a game, list them).")

        @Argument(help: "The pull request's number.")
        var number: Int

        @Argument(help: "The game's ID in the workspace.")
        var game: String?

        func run() async throws {
            let main = try makeEngine()
            guard let commit = ReviewWorkspace.existing(main: main).last(where: { $0.pullRequest == number })?.commit else {
                throw ValidationError("#\(number) has no workspace yet. Install a recipe first: distiller review install \(number) <path>")
            }
            let workspace = try ReviewWorkspace(main: main, pullRequest: number, commit: commit)
            guard let game else {
                for installed in workspace.installedGames { print("\(installed.id)\t\(installed.title)") }
                return
            }
            try await ReviewCommand.inWorkspace(workspace) {
                var launch = try LaunchCommand.parse([game])
                try await launch.run()
            }
        }
    }

    static func submit(_ verdict: ReviewVerdict, number: Int, notes: String, confirmed: Bool) async throws {
        let reviewer = try await reviewer()
        let pull = try await pullRequest(number, reviewer: reviewer)
        let main = try makeEngine()
        var checks: [ComponentCheckResult] = []
        var recipes: [String] = []
        if ReviewWorkspace.existing(main: main).contains(where: { $0.pullRequest == number && pull.head.sha.hasPrefix($0.commit) }) {
            let workspace = try ReviewWorkspace(main: main, pullRequest: number, commit: pull.head.sha)
            checks = workspace.results
            recipes = workspace.installedGames.map { "Installed \($0.title) from its recipe in a fresh bottle." }
        } else if verdict == .approve, !confirmed {
            print("Nothing from #\(number) at \(pull.head.sha.prefix(7)) was tested in Distiller.")
        }
        let body = ReviewReport.body(commit: pull.head.sha, checks: checks, recipes: recipes, notes: notes,
                                     hardware: main.hardware, distillerVersion: DistillerVersion.current)
        print("Review for #\(number) (\(verdict == .approve ? "approve" : "request changes")):\n\n\(body)\n")
        if !confirmed {
            print("Post it on GitHub? [y/N] ", terminator: "")
            guard let answer = readLine()?.lowercased(), answer == "y" || answer == "yes" else { throw ValidationError("Not posted.") }
        }
        try await reviewer.submit(verdict, on: number, testedCommit: pull.head.sha, body: body)
        print("Posted on \(pull.htmlURL)")
    }

    struct Approve: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Approve a pull request, with what you tested (merging stays on GitHub).")

        @Argument(help: "The pull request's number.")
        var number: Int

        @Option(help: "Your notes, added to the review.")
        var notes = ""

        @Flag(help: "Post without asking.")
        var yes = false

        func run() async throws {
            try await ReviewCommand.submit(.approve, number: number, notes: notes, confirmed: yes)
        }
    }

    struct RequestChanges: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "request-changes", abstract: "Ask for changes to a pull request, with what you tested.")

        @Argument(help: "The pull request's number.")
        var number: Int

        @Option(help: "What needs to change.")
        var notes: String

        @Flag(help: "Post without asking.")
        var yes = false

        func run() async throws {
            try await ReviewCommand.submit(.requestChanges, number: number, notes: notes, confirmed: yes)
        }
    }

    struct Done: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove a pull request's workspace (its builds, bottles and games), or list the workspaces.")

        @Argument(help: "The pull request's number.")
        var number: Int?

        func run() throws {
            let main = try makeEngine()
            guard let number else {
                let existing = ReviewWorkspace.existing(main: main)
                if existing.isEmpty { print("No review workspaces.") }
                existing.forEach { print("#\($0.pullRequest) at \($0.commit.prefix(7))") }
                return
            }
            try ReviewWorkspace.remove(pullRequest: number, main: main)
            print("Removed #\(number)'s workspace.")
        }
    }
}
