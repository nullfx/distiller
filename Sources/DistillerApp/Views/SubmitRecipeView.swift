import AppKit
import SwiftUI
import DistillerCommunity
import DistillerCore

/// Sends an authored recipe to the community repository as a pull request from the player's
/// fork. Maintainers review it and the Validate check runs; once merged it appears in Community.
struct SubmitRecipeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let gameID: String

    @State private var includeReport = true
    @State private var stars = 4
    @State private var crashed = false
    @State private var recordingID: String?
    @State private var choseRecording = false
    @State private var reportNotes = ""
    @State private var confirmsOwnership = false
    /// Shared recipes are MIT-licensed by default, like the rest of the repository.
    @State private var confirmsLicense = true
    @State private var isSubmitting = false
    @State private var status: SubmissionStatus?
    @State private var target: SubmissionTarget?
    @State private var targetProblem: String?
    @State private var details = GameDetails(slug: "", title: "")
    @State private var yearText = ""
    @State private var includeIcon = true

    private var game: Game? { model.games.first { $0.id == gameID } }
    @State private var step: SubmissionStep = .details
    @State private var choseStep = false

    var body: some View {
        VStack(spacing: 0) {
            if let game {
                let states = checklist(for: game)
                HStack(spacing: 0) {
                    sidebar(game, states: states)
                    Divider()
                    page(game)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Divider()
                footer(game, states: states)
            } else {
                ContentUnavailableView("This game is no longer in the library", systemImage: "questionmark.folder")
            }
        }
        .frame(width: 820, height: 600)
        .task {
            if let game {
                details = GameDetails(from: CommunityCheck.recipeToSubmit(for: game) ?? game.recipe)
                // Open at the first step that needs something.
                if !choseStep {
                    step = checklist(for: game).first { $0.status.blocksSubmitting }?.step ?? .review
                    choseStep = true
                }
            }
            await refreshStatus()
            await refreshTarget()
        }
        .onChange(of: model.githubLogin) { Task { await refreshTarget() } }
    }

    // MARK: Steps

    private func checklist(for game: Game) -> [SubmissionStepState] {
        SubmissionChecklist.make(for: game, context: .init(
            isNewGame: target.map { !$0.gameExists },
            details: details,
            isSignedIn: model.githubLogin != nil,
            includesReport: includeReport,
            confirmed: confirmsOwnership && confirmsLicense,
            issues: model.submissionIssues(for: game)
        ))
    }

    private func sidebar(_ game: Game, states: [SubmissionStepState]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Submit \(game.title)").font(.headline)
                Text(game.submission == nil ? "To \(model.repository.fullName)" : "Submitted as pull request #\(game.submission!.pullRequest)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            List(selection: $step) {
                ForEach(states) { state in
                    HStack(alignment: .top, spacing: 8) {
                        StepStatusIcon(status: state.status)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(state.step.title)
                            Text(state.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 3)
                    .tag(state.step)
                }
            }
            .listStyle(.sidebar)
        }
        .frame(width: 250)
    }

    @ViewBuilder private func page(_ game: Game) -> some View {
        Form {
            switch step {
            case .details: detailsPage(game)
            case .installer: installerPage(game)
            case .check:
                if game.launchedBy != nil {
                    LauncherCheckSection(game: game)
                } else {
                    CommunityCheckSection(game: game)
                }
            case .pictures:
                if CommunityCheck.isCurrent(game) {
                    picturesSection(game)
                } else {
                    Section("Pictures") {
                        Text("Screenshots and the game's icon come from the community check. Run it first.")
                            .foregroundStyle(.secondary)
                    }
                }
            case .report: reportSection
            case .review: reviewPage(game)
            }
        }
        .formStyle(.grouped)
        .disabled(isSubmitting)
    }

    @ViewBuilder private func detailsPage(_ game: Game) -> some View {
        let recipe = CommunityCheck.recipeToSubmit(for: game) ?? game.recipe
        Section {
            LabeledContent("Game", value: recipe.game.title)
            LabeledContent("Recipe", value: "\(recipe.game.slug)/\(recipe.id)")
            LabeledContent("Notes") {
                Text((recipe.notes ?? "").isEmpty ? "None yet" : recipe.notes!)
                    .foregroundStyle((recipe.notes ?? "").isEmpty ? .secondary : .primary)
                    .multilineTextAlignment(.trailing)
            }
        } header: {
            Text("Recipe")
        } footer: {
            Footnote("Notes tell other players which version of the game you used and anything that needed fixing. They're part of the recipe: edit them in the recipe workshop (Edit Recipe…).")
        }
        if target?.gameExists == false {
            gameDetailsSection
        } else if target?.gameExists == true {
            Section("Catalogue entry") {
                Text("The catalogue already has \(recipe.game.title), so its entry stays as it is.").foregroundStyle(.secondary)
            }
        } else if model.githubLogin == nil {
            Section("Catalogue entry") {
                Text("Sign in to GitHub (Review & Submit) to see whether the catalogue already has this game. The first recipe for a game adds its catalogue entry.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func installerPage(_ game: Game) -> some View {
        Section {
            if let installer = game.recipe.game.installer {
                if let link = installer.url, let url = URL(string: link) {
                    LabeledContent("Official installer") {
                        Link(url.lastPathComponent.isEmpty ? link : url.lastPathComponent, destination: url)
                    }
                    LabeledContent("From", value: url.host ?? link)
                } else {
                    LabeledContent("Official installer", value: "Downloaded by each player from the download page")
                }
                if installer.updates == true {
                    LabeledContent("Verified by", value: game.communityCheck?.installerSigner.map { "\($0)'s signature" } ?? "Its publisher's signature (read by the community check)")
                }
                if let page = installer.page, let pageURL = URL(string: page) {
                    LabeledContent("Download page") { Link(pageURL.host ?? page, destination: pageURL) }
                }
                if let args = installer.args, !args.isEmpty {
                    LabeledContent("Arguments", value: args.joined(separator: " "))
                }
            } else {
                Label("No official installer yet. Add its download link in the recipe workshop (Edit Recipe… ▸ Settings ▸ Official installer).", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Official installer")
        } footer: {
            Footnote("Shared recipes install the game from its publisher's own download, never a copy hosted elsewhere. The community check downloads it and records its checksum.")
        }
    }

    private var reportSection: some View {
        Section {
            Toggle("Include a report of how it ran on this Mac", isOn: $includeReport)
            if includeReport {
                if let game = model.games.first(where: { $0.id == gameID }) {
                    ReportFields(game: game, stars: $stars, crashed: $crashed, recordingID: $recordingID, notes: $reportNotes)
                        .onAppear {
                            if !choseRecording { recordingID = ReportFields.latestRecordingID(for: game, engine: model.engine); choseRecording = true }
                        }
                }
            }
        } header: {
            Text("Report")
        } footer: {
            if let hardware = model.hardware {
                Footnote("The report includes \(hardware.summary), the Wine build and graphics layer, and the session you chose, and nothing else about you. It's scored 0 to 100 from the measured frame rates, crashes and your rating.")
            }
        }
    }

    @ViewBuilder private func reviewPage(_ game: Game) -> some View {
        let issues = model.submissionIssues(for: game)
        if let submission = game.submission {
            Section("Submitted") {
                LabeledContent("Pull request") {
                    Link("#\(submission.pullRequest)", destination: URL(string: submission.url) ?? model.repository.webURL)
                }
                Text(status?.summary ?? "Checking its status…").foregroundStyle(.secondary)
                Button("Check Again") { Task { await refreshStatus() } }
                    .buttonStyle(.link)
            }
        }
        Section {
            if let login = model.githubLogin {
                LabeledContent("Signed in as", value: login)
                Button("Sign Out") { model.signOutOfGitHub() }
                    .buttonStyle(.link)
            } else {
                GitHubSignInPanel()
            }
        } header: {
            Text("GitHub account")
        } footer: {
            Footnote("Distiller asks GitHub for access to public repositories, so it can make a branch for your recipe (in a copy of \(model.repository.fullName) on your account, or in the repository itself if you maintain it) and open a pull request. The token is kept in your keychain.")
        }
        destinationSection
        Section("Checks") {
            if issues.isEmpty {
                Label("Ready to submit", systemImage: "checkmark.circle").foregroundStyle(.green)
            }
            ForEach(issues) { issue in
                Label(issue.message, systemImage: issue.severity == .error ? "xmark.octagon" : "exclamationmark.triangle")
                    .foregroundStyle(issue.severity == .error ? .red : .orange)
            }
        }
        Section {
            Toggle("This recipe only downloads the publisher's official installer", isOn: $confirmsOwnership)
            Toggle("Share it under the MIT license, like the rest of the repository (pictures stay the publisher's)", isOn: $confirmsLicense)
        }
    }

    private func footer(_ game: Game, states: [SubmissionStepState]) -> some View {
        let blocked = !SubmissionChecklist.isReady(states)
            || target?.canSubmit == false
            || (target?.gameExists == false && !details.problems.isEmpty)
        let isUpdate = game.submission != nil && status?.state == .open
        let steps = SubmissionStep.allCases
        let index = steps.firstIndex(of: step) ?? 0
        return HStack {
            Link("View Repository", destination: model.repository.webURL)
            if isSubmitting, let message = model.busyMessage {
                ProgressView().controlSize(.small)
                Text(message).lineLimit(1).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Back") { step = steps[index - 1] }
                .disabled(index == 0)
            if step != .review {
                Button("Next") { step = steps[index + 1] }
                    .keyboardShortcut(.defaultAction)
            }
            Button(isUpdate ? "Submit Update" : "Submit Recipe") { submit(game) }
                .keyboardShortcut(step == .review ? .defaultAction : nil)
                .disabled(blocked || isSubmitting)
                .help(blocked ? "Finish the steps marked in the sidebar first." : "")
        }
        .padding(16)
    }

    private func submit(_ game: Game) {
        var report: ReportDraft?
        if includeReport {
            let versions = model.componentVersions(for: game)
            let recording = model.engine?.performanceRecords(for: game.id).first { $0.id == recordingID }
            report = ReportDraft(stars: stars, crashed: crashed, recording: recording, notes: reportNotes,
                                 wineVersion: versions.wine, graphicsVersion: versions.graphics)
        }
        isSubmitting = true
        Task {
            details.releaseYear = Int(yearText.trimmingCharacters(in: .whitespaces))
            let succeeded = await model.submit(
                game, report: report, details: target?.gameExists == false ? details : nil,
                includeIcon: includeIcon
            )
            isSubmitting = false
            if succeeded {
                await refreshStatus()
                if let url = model.games.first(where: { $0.id == gameID })?.submission.flatMap({ URL(string: $0.url) }) {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    private func refreshTarget() async {
        guard let game, model.githubLogin != nil else { target = nil; return }
        switch await model.submissionTarget(for: game) {
        case .success(let found):
            target = found
            targetProblem = nil
        case .failure(let error):
            target = nil
            targetProblem = error.localizedDescription
        }
    }

    /// The icon and test-run screenshots from the community check, shown in the catalogue.
    private func picturesSection(_ game: Game) -> some View {
        let pictures = model.communityCheckPictures(for: game)
        let shared = game.communityCheck?.sharedCaptures ?? []
        return Section {
            if pictures.captures.isEmpty {
                Label("The community check didn't capture any screenshots. They're optional, but they help players choose. To add some, use Play and Capture below. If capturing fails, allow Distiller in System Settings ▸ Privacy & Security ▸ Screen & System Audio Recording.", systemImage: "camera.metering.unknown")
                    .foregroundStyle(.secondary)
            } else {
                ScreenshotChooser(
                    captures: pictures.captures,
                    shared: shared,
                    automatic: Set(game.communityCheck?.automaticCaptures ?? []),
                    setShared: { model.setSharedScreenshots($0, for: game) },
                    remove: { model.removeCommunityCapture($0, from: game) }
                )
            }
            if CommunityCheck.isCurrent(game) {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.isPlaying(game)
                         ? "\(game.title) is running. Capture more screenshots from it with this recipe."
                         : "Play \(game.title) with this recipe and capture screenshots while it runs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(model.isPlaying(game) ? "Capture Screenshots…" : "Play and Capture…") { model.captureScreenshots(for: game) }
                        .help("Opens a small panel above the game for capturing it (⌃⌥⌘S, Capture in 5 s, or `distiller capture` in Terminal)")
                }
            }
            if let note = existingScreenshotsNote(game, sharing: !shared.isEmpty) {
                Label(note, systemImage: "photo.on.rectangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Read again whenever the icon is replaced (the file keeps its path).
            let revision = model.communityIconRevision
            if let url = pictures.icon, let image = (try? Data(contentsOf: url)).flatMap(NSImage.init(data:)) {
                Toggle(isOn: $includeIcon) {
                    HStack(spacing: 10) {
                        Image(nsImage: image).resizable().interpolation(.high).frame(width: 48, height: 48)
                            .id(revision)
                        VStack(alignment: .leading) {
                            Text("Game icon")
                            Text(target?.gameExists == true
                                 ? "Added only if the catalogue doesn't have an icon for this game yet."
                                 : "Read from the installed game's program. Not the game's? Choose another below.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } else if CommunityCheck.isCurrent(game) {
                Text("No game icon. Choose one below so the catalogue can show it.").foregroundStyle(.secondary)
            }
            if CommunityCheck.isCurrent(game) {
                HStack {
                    Button("Choose Icon…") { model.chooseCommunityIcon(for: game) }
                        .help("An image (PNG, JPEG, .icns, .ico) or a program whose icon is the game's")
                    if model.engine?.iconURL(for: game) != nil {
                        Button("Use the Library's Icon") { model.useLibraryIconForCommunity(game) }
                            .help("The icon \(game.title) has in My Library")
                    }
                }
            }
        } header: {
            Text("Pictures")
        } footer: {
            Footnote("Shown on the game's page in the community catalogue and the Community tab, labelled with your recipe's setup. They belong to the game's publisher and are used only to identify the game. Check that nothing personal (account names, chat) is visible.")
        }
    }

    /// When the catalogue already shows screenshots for this game: they're shown on its page
    /// whatever this recipe shares, labelled with the setup each was captured with.
    private func existingScreenshotsNote(_ game: Game, sharing: Bool) -> String? {
        guard let published = model.index?.games.first(where: { $0.slug == game.recipe.game.slug }) else { return nil }
        let others = published.recipes.filter { $0.id != target?.recipeID }.reduce(0) { $0 + ($1.screenshots?.count ?? 0) }
        guard others > 0 else { return nil }
        let count = others == 1 ? "a screenshot" : "\(others) screenshots"
        return sharing
            ? "\(published.title)'s page already shows \(count) from other recipes. Yours are added alongside them, and each is labelled with the setup it was captured with."
            : "\(published.title)'s page already shows \(count) from other recipes, and will show them with this recipe too, labelled with the setup each was captured with. They may not show how this recipe looks, and that's fine: sharing your own is optional."
    }


    /// Where the pull request will come from, and whether it adds or revises a recipe.
    @ViewBuilder private var destinationSection: some View {
        if model.githubLogin != nil {
            Section("Where it goes") {
                if let target {
                    Label(target.isMaintainer
                          ? "You maintain \(model.repository.fullName), so Distiller makes a new branch there for this recipe and opens a pull request from it."
                          : "Distiller copies (forks) \(model.repository.fullName) to your account, makes a branch there for this recipe, and opens a pull request.",
                          systemImage: target.isMaintainer ? "person.badge.shield.checkmark" : "arrow.triangle.branch")
                    PlacementLabel(target: target, title: game?.title ?? "the game")
                    if !target.gameExists {
                        Label("This is the first recipe for this game, so its catalogue entry is added too.", systemImage: "plus.square.on.square")
                    }
                } else if let targetProblem {
                    Label(targetProblem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else {
                    Text("Checking the repository…").foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The game's catalogue entry, needed when the repository doesn't have the game yet.
    private var gameDetailsSection: some View {
        Section {
            TextField("Publisher", text: Binding(get: { details.publisher ?? "" }, set: { details.publisher = $0 }))
            TextField("Developer", text: Binding(get: { details.developer ?? "" }, set: { details.developer = $0 }), prompt: Text("Optional"))
            TextField("Release year", text: $yearText, prompt: Text("Optional, such as 2012"))
            TextField("Website", text: Binding(get: { details.website ?? "" }, set: { details.website = $0 }), prompt: Text("Optional, https://…"))
            LabeledContent("Description") {
                TextEditor(text: $details.description).frame(minHeight: 70)
            }
            LabeledContent("Genres") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(GameDetails.genres, id: \.self) { genre in
                        Toggle(genre, isOn: Binding(
                            get: { details.genres.contains(genre) },
                            set: { on in
                                if on { details.genres.append(genre) } else { details.genres.removeAll { $0 == genre } }
                            }
                        ))
                        .toggleStyle(.checkbox)
                    }
                }
            }
            ForEach(details.problems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        } header: {
            Text("Game details")
        } footer: {
            Footnote("This is the first recipe for \(details.title), so the catalogue needs its details. Write the description in your own words; don't copy the publisher's text.")
        }
    }

    private func refreshStatus() async {
        guard let submission = game?.submission else { return }
        status = await model.submissionStatus(for: submission)
    }
}


/// The community check: proof that the shareable recipe installs from the official installer
/// and runs, which submitting requires.
private struct CommunityCheckSection: View {
    @Environment(AppModel.self) private var model
    let game: Game

    var body: some View {
        Section {
            if let check = game.communityCheck {
                let current = CommunityCheck.isCurrent(game)
                let changes = CommunityCheck.changes(game)
                Label(current ? "Passed \(check.checkedAt.formatted(date: .abbreviated, time: .shortened))"
                      : changes.isEmpty ? "Out of date: the recipe changed since it passed"
                      : "Out of date: \(changes.joined(separator: ", ")) changed since it passed. Change \(changes.count == 1 ? "it" : "them") back, or run the check again.",
                      systemImage: current ? "checkmark.seal" : "exclamationmark.triangle")
                    .foregroundStyle(current ? .green : .orange)
                if let exe = check.recipe.launch?.exe {
                    LabeledContent("Installs and launches", value: exe)
                }
                LabeledContent("Tested on", value: "\(check.hardwareKey), \(check.wine)\(check.graphics.map { " + \($0)" } ?? "")")
            } else {
                Text("Not run yet.").foregroundStyle(.secondary)
            }
            Button(game.communityCheck == nil ? "Run Community Check…" : "Run Again…") { model.runCommunityCheck(for: game) }
                .disabled(game.recipe.game.installer == nil || model.busyMessage != nil)
        } header: {
            Text("Community check")
        } footer: {
            Footnote(game.recipe.game.installer == nil
                 ? "Add the game's official installer link (Edit Recipe ▸ Settings ▸ Official installer) first."
                 : "In a new bottle, Distiller \(checkDownloadText(game.recipe.game.installer)), applies this recipe's settings and starts the installer. A panel then follows the test bottle: choose the game's program when it runs (the installer may start it), capture screenshots, and say whether it reached its login or menu. The test bottle is removed afterwards. Large games can take a while.")
        }
    }
}

/// A launcher's game: its check passes from the install logs when they vouch for everything a
/// run in a fresh bottle would prove (`StagedCheck`).
private struct LauncherCheckSection: View {
    @Environment(AppModel.self) private var model
    let game: Game

    var body: some View {
        let staged = try? model.engine?.stagedCheck(for: game)
        let launcherTitle = game.launchedBy?.kind.displayName ?? "The launcher"
        Section {
            if let check = game.communityCheck, check.recipe.isStaged {
                let current = CommunityCheck.isCurrent(game)
                let when = check.checkedAt.formatted(date: .abbreviated, time: .shortened)
                Label(current ? (check.fromInstallLog == true ? "Passed from the install log \(when)" : "Passed in a new bottle \(when)")
                      : "Out of date: the recipe changed since it passed. Check it again.",
                      systemImage: current ? "checkmark.seal" : "exclamationmark.triangle")
                    .foregroundStyle(current ? .green : .orange)
                if let uses = check.recipe.stages {
                    LabeledContent("Runs through", value: uses.map(\.uses).joined(separator: " ▸ "))
                }
                LabeledContent("Configuration", value: check.recipe.id)
            }
            if let staged {
                LabeledContent(launcherTitle, value: Self.describe(staged.launcher, proven: "Set up by Distiller from its installer"))
                LabeledContent("Game", value: Self.describe(staged.game, proven: "Installed by \(launcherTitle)"))
                LabeledContent("Played", value: staged.lastPlayed.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Not yet")
                if staged.passes {
                    Button(game.communityCheck?.fromInstallLog == true ? "Use Install Log Again" : "Use Install Log") { model.passCheckFromInstallLog(for: game) }
                        .disabled(model.busyMessage != nil)
                } else {
                    ForEach(staged.problems, id: \.self) { problem in
                        Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    }
                }
            }
            Button("Run Community Check…") { model.runCommunityCheck(for: game) }
                .disabled(model.busyMessage != nil)
                .help("In a new bottle: set up \(launcherTitle) from its installer, sign in, let it install \(game.title), and start it")
        } header: {
            Text("Community check")
        } footer: {
            Footnote("\(game.title) runs through \(launcherTitle), so its recipe names \(launcherTitle)'s setup (a bottle stage) instead of its own. When Distiller set \(launcherTitle) up from its installer, \(launcherTitle) installed the game, nothing else was run in that bottle, and you've played it, the install log already shows what a check would, so there's nothing to run again. Otherwise (files copied from another computer, programs run in the bottle by hand), Run Community Check sets \(launcherTitle) up in a new bottle from its installer alone: you sign in there, it installs the game, and you start it. Large games take a while to download.")
        }
    }

    static func describe(_ provenance: InstallLog.Provenance, proven: String) -> String {
        switch provenance {
        case .recipe, .launcher: return proven
        case .inferred: return "\(proven) (before Distiller kept install logs)"
        case .unknown(let why): return "Can't vouch for it: \(why)"
        }
    }
}

/// How the community check gets the installer, for the check's footnote.
private func checkDownloadText(_ installer: PublicInstaller?) -> String {
    if let name = installer?.url.flatMap({ URL(string: $0)?.lastPathComponent }), !name.isEmpty {
        return "downloads \(name) from the publisher"
    }
    if installer?.page != nil {
        return "opens the publisher's download page for you to download the installer"
    }
    return "downloads the installer from the publisher"
}

/// A step's status in the Submit window's sidebar.
private struct StepStatusIcon: View {
    let status: SubmissionStepStatus

    var body: some View {
        switch status {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Done")
        case .needed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).help("Needed before submitting")
        case .outOfDate: Image(systemName: "arrow.clockwise.circle.fill").foregroundStyle(.orange).help("Out of date: the recipe changed")
        case .optional: Image(systemName: "circle.dashed").foregroundStyle(.secondary).help("Optional")
        }
    }
}

/// A section's explanation, left-aligned (grouped forms otherwise align multi-line footers to
/// the trailing edge).
private struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Where a recipe goes among its game's published configurations, in words.
struct PlacementLabel: View {
    let target: SubmissionTarget
    let title: String

    var body: some View {
        switch target.placement {
        case .newConfiguration:
            Label("A new configuration for \(title), submitted as \(target.recipeID).", systemImage: "plus.circle")
        case .newVariant(let number):
            Label("\(title) already has this configuration (the same Wine, graphics layer and winetricks) with other settings, so yours is added beside it as variant \(number), \(target.recipeID). Neither replaces the other.",
                  systemImage: "square.stack")
        case .revision:
            Label("You're one of the authors of \(target.recipeID), so this revises it.", systemImage: "arrow.triangle.2.circlepath")
        case .alreadyPublished(let id):
            Label("The repository already has this recipe with the same settings, as \(id). There's nothing new to submit: use Report How It Ran… to add how it ran on your Mac.",
                  systemImage: "checkmark.seal")
                .foregroundStyle(.orange)
        }
    }
}
