import AppKit
import SwiftUI
import DistillerCommunity
import DistillerCore

/// The Review Pull Requests window: open pull requests that change sources or recipes, what each
/// changes, checks of new versions, recipes installed and played apart from the player's games,
/// and the review to post. For collaborators on the community repository.
struct ReviewView: View {
    static let windowID = "review-pull-requests"
    @Environment(AppModel.self) private var model

    var body: some View {
        if let session = model.openReviewSession() {
            ReviewSplitView(session: session)
        } else {
            ContentUnavailableView {
                Label("Sign in to review", systemImage: "person.badge.key")
            } description: {
                Text("Reviewing pull requests is for collaborators on the community repository. Sign in to GitHub from the toolbar first.")
            }
        }
    }
}

private struct ReviewSplitView: View {
    @Bindable var session: ReviewSession

    var body: some View {
        NavigationSplitView {
            List(selection: $session.selectedNumber) {
                ForEach(session.pullRequests) { pull in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("#\(pull.number) \(pull.title)").lineLimit(2)
                        Text(pull.user.login + (pull.isFromFork(upstream: session.repositoryName) ? " · from a fork" : "")
                             + (pull.draft == true ? " · draft" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(pull.number)
                }
                if !session.finishedReviews.isEmpty {
                    Section("Merged or closed") {
                        ForEach(session.finishedReviews, id: \.self) { number in
                            HStack {
                                Text("#\(number)")
                                Spacer()
                                Button("Remove") { session.removeFinished(number) }
                                    .help("Remove what this review installed (its builds, bottles and games)")
                            }
                            .selectionDisabled()
                        }
                    }
                }
            }
            .overlay {
                if session.pullRequests.isEmpty, !session.isLoading {
                    ContentUnavailableView("Nothing to review", systemImage: "checkmark.circle",
                                           description: Text("No open pull requests change sources or recipes."))
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .toolbar {
                Button { session.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .help("Look for pull requests again")
            }
        } detail: {
            if let changes = session.changes {
                ReviewDetail(session: session, changes: changes)
            } else if session.isLoading {
                ProgressView("Reading the pull request…")
            } else {
                ContentUnavailableView("Choose a pull request", systemImage: "arrow.triangle.pull")
            }
        }
        .navigationTitle("Review Pull Requests")
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            // Pull requests merged or closed on GitHub meanwhile go from the list.
            session.refreshIfStale()
        }
    }
}

private struct ReviewDetail: View {
    @Bindable var session: ReviewSession
    let changes: PullRequestChanges

    var body: some View {
        Form {
            header
            ForEach(changes.sources, id: \.path) { change in
                SourceChangeSection(session: session, change: change)
            }
            if !changes.recipes.isEmpty { recipes }
            if !changes.otherFiles.isEmpty {
                Section("Also changes") {
                    ForEach(changes.otherFiles, id: \.self) { Text($0).font(.callout.monospaced()) }
                }
            }
            ReviewPostSection(session: session)
        }
        .formStyle(.grouped)
    }

    private var header: some View {
        Section {
            LabeledContent("Pull request") {
                if let url = URL(string: changes.pullRequest.htmlURL) {
                    Link("#\(changes.pullRequest.number) on GitHub", destination: url)
                }
            }
            LabeledContent("Opened by", value: changes.pullRequest.user.login
                           + (changes.pullRequest.isFromFork(upstream: session.repositoryName) ? ", from their fork" : ""))
            LabeledContent("Testing commit", value: String(changes.commit.prefix(7)))
            if changes.pullRequest.isFromFork(upstream: session.repositoryName) {
                Label("A pull request from a fork can come from anyone. Testing downloads and runs what it lists on this Mac; Wine isn't a sandbox.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if !changes.versionsToCheck.isEmpty {
                Button("Check Every New Version") { session.check() }
                    .disabled(session.isChecking)
            }
            if let error = session.error { Text(error).foregroundStyle(.red) }
            if let message = session.message { Text(message).foregroundStyle(.secondary) }
        } header: {
            Text(changes.pullRequest.title)
        } footer: {
            Text("Everything you test here is kept apart from your games, and removed with Done Reviewing.")
        }
    }

    private var recipes: some View {
        Section("Recipes") {
            ForEach(changes.recipes, id: \.path) { change in
                HStack {
                    VStack(alignment: .leading) {
                        Text(change.recipe?.game.title ?? change.path)
                        Text(change.path + (change.isNew ? " · new" : "")).font(.caption).foregroundStyle(.secondary)
                        ForEach(change.problems, id: \.self) { Text($0).font(.caption).foregroundStyle(.red) }
                    }
                    Spacer()
                    if change.recipe != nil {
                        Button("Install for Testing…") { session.install(change) }
                            .disabled(session.isWorking)
                    }
                }
            }
            ForEach(session.installedGames) { game in
                HStack {
                    Label(game.title, systemImage: "gamecontroller")
                    Spacer()
                    if session.runningGames.contains(game.id) {
                        Button("Stop") { session.stop(game) }
                    } else {
                        Button("Play") { session.play(game) }
                    }
                }
            }
        }
    }
}

private struct SourceChangeSection: View {
    @Bindable var session: ReviewSession
    let change: SourceChange

    var body: some View {
        Section {
            ForEach(change.problems, id: \.self) { problem in
                Label(problem, systemImage: "xmark.octagon").foregroundStyle(.red)
            }
            ForEach(change.notable, id: \.self) { note in
                Label(note, systemImage: "eye").foregroundStyle(.orange)
            }
            if let source = change.source, change.problems.isEmpty {
                ForEach(change.newVersions, id: \.version) { version in
                    VersionRow(session: session, source: source, version: version)
                }
                if change.newVersions.isEmpty { Text("Adds no versions.").foregroundStyle(.secondary) }
            }
        } header: {
            Text("\(change.source?.name ?? change.path)\(change.isNew ? " (new source)" : "")")
        } footer: {
            Text(change.path).font(.caption.monospaced())
        }
    }
}

private struct VersionRow: View {
    @Bindable var session: ReviewSession
    let source: ComponentSource
    let version: ComponentSource.Version

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(version.version).font(.headline)
                if let problem = version.problem { Text("(\(problem))").foregroundStyle(.secondary) }
                Spacer()
                switch session.checkState(source, version) {
                case .running(let progress)?:
                    ProgressView().controlSize(.small)
                    Text(progress).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                case .done(let result)?:
                    Label(result.passed ? "Passed" : "Failed", systemImage: result.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(result.passed ? .green : .red)
                    Button("Check Again") { session.check((source, version)) }.disabled(session.isChecking)
                case nil:
                    Button("Check") { session.check((source, version)) }.disabled(session.isChecking)
                }
            }
            Text(version.url).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            Text("SHA-256 \(version.sha256)").font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            if case .done(let result)? = session.checkState(source, version) {
                ForEach(result.steps, id: \.description) { step in
                    Label(step.description, systemImage: step.passed ? "checkmark" : "xmark")
                        .font(.caption).foregroundStyle(step.passed ? Color.secondary : Color.red)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct ReviewPostSection: View {
    @Bindable var session: ReviewSession

    var body: some View {
        Section {
            PlainTextEditor(text: $session.reviewText)
                .frame(minHeight: 140)
            HStack {
                Button("Done Reviewing") { session.doneReviewing() }
                    .help("Stop and remove everything this review installed")
                Spacer()
                if session.isOwnPullRequest {
                    Button("Comment") { session.submit(.comment) }
                        .help("Post what you tested as a comment")
                } else {
                    Button("Request Changes") { session.submit(.requestChanges) }
                    Button("Approve") { session.submit(.approve) }
                        .buttonStyle(.borderedProminent)
                }
            }
            .disabled(session.isWorking || session.isChecking)
        } header: {
            Text("Your review")
        } footer: {
            if session.isOwnPullRequest {
                Text("This is your own pull request: GitHub doesn't let you approve it or ask for changes. Post what you tested as a comment, and merge it on GitHub once its checks pass.")
            } else {
                Text("Posted on GitHub as you, for the commit you tested; add your own notes. Approving doesn't merge: merge on GitHub once its checks pass.")
            }
        }
    }
}
