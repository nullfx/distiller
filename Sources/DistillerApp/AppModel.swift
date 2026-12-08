import AppKit
import Foundation
import Observation
import DistillerCommunity
import DistillerCore

@MainActor
@Observable
final class AppModel {
    private(set) var engine: DistillerEngine?
    private(set) var community: CommunityClient?
    private(set) var setup: EnvironmentSetup?
    let tokenStore: GitHubTokenStore = KeychainTokenStore()

    var hardware: HardwareProfile? { engine?.hardware }
    var games: [Game] = []
    var bottles: [Bottle] = []
    var components: [InstalledComponent] = []
    var index: CommunityIndex?
    /// The catalogue's copies of recipes the player has built too, by repository path, so the
    /// library can tell whether theirs differs. See AppModel+CommunityStatus.swift.
    var publishedRecipes: [String: Recipe] = [:]
    var publishedRecipeFetches: Set<String> = []
    var running: [String: Process] = [:]
    /// Launcher entries running now, launchers' games just started, and their sessions. See
    /// AppModel+Launchers.swift.
    var launcherRunning: Set<String> = []
    var launcherLaunching: [String: Date] = [:]
    var launcherSessions: [String: Date] = [:]
    var launcherTimer: Task<Void, Never>?
    /// Games running that Distiller didn't start (from a shortcut app, the command line).
    var externallyRunning: Set<String> = []
    var lastLauncherSync = Date.distantPast
    /// The launchers whose games are hidden in the library (remembered between launches).
    var collapsedLaunchers = Set(UserDefaults.standard.stringArray(forKey: AppModel.collapsedLaunchersKey) ?? [])
    /// A short notice floating over the library (games launchers added or removed); it goes by
    /// itself after a few seconds. Set with `showLibraryNotice`.
    var libraryNotice: String?
    var libraryNoticeTask: Task<Void, Never>?
    /// Frame recorders for games started ready to record, and open Record Performance panels.
    /// See AppModel+Performance.swift.
    var recorders: [String: PerformanceRecorder] = [:]
    var performanceSessions: [String: PerformanceRecordingSession] = [:]
    var recordPerformanceAlways = false
    /// Keyboard settings for Windows programs (Settings ▸ Games).
    var commandAsCtrl = true
    var optionAsAlt = false
    /// A recipe being installed needs a Wine build Distiller doesn't have. See AppModel+Sources.swift.
    var missingSource: MissingSourceSession?
    /// Storage locations on drives that aren't connected. See AppModel+Storage.swift.
    var unavailableStorage: [UnavailableStorage] = []
    /// Whether each game can be played now, and its icon. See AppModel+Library.swift.
    var availability: [String: GameAvailability] = [:]
    var icons: [String: NSImage] = [:]
    /// The launch program each game's icon was last read from, so it's read again only when that changes.
    var iconSources: [String: String] = [:]

    // Navigation, and links from the catalogue website. See AppModel+Links.swift.
    var sidebarSelection: SidebarItem? = .library
    var communityQuery = ""
    /// The Community tab's navigation: the slugs of the game pages open, innermost last.
    var communityPath: [String] = []
    /// The Community list's genre, graphics layer, rating and order, like the website's.
    var communityFilter = CatalogueFilter()
    var pendingLink: DistillerLink?
    var linkInstall: LinkInstallRequest?

    /// Shown in the status bar while long work runs.
    var busyMessage: String?
    var errorMessage: String?
    /// Goes up whenever a submission's icon file is replaced (same path, new picture), so
    /// views showing it read it again.
    var communityIconRevision = 0
    /// What the Logs folder holds (Settings ▸ Storage ▸ Logs), and the last cleanup's result.
    var logUsage: LogCleaner.Usage?
    var logCleanupMessage: String?
    var isImportingRecipe = false
    /// Set after a play session, to offer a compatibility report.
    var gameToReport: Game?
    /// After a game's first session: share it with the community? (once per game)
    var shareQuestion: Game?
    var askToShare = true

    // Component updates. See AppModel+ComponentUpdates.swift.
    var componentUpdates: [ComponentUpdate] = []
    var componentCheckFailures: [String: String] = [:]
    var isCheckingForUpdates = false
    var hasCheckedComponentsThisSession = false
    var componentUpdateTimer: Task<Void, Never>?
    /// The active version of each component, and old versions nothing needs, as of the last reload.
    var activeComponentIDs: Set<String> = []
    var unusedComponents: [InstalledComponent] = []
    /// Components' catalogue: every source and imported component with its versions.
    var componentListings: [ComponentListing] = []
    /// Games that stay on a component version, by component id ("wine-staging@11.21").
    var keptForGames: [String: [String]] = [:]
    var componentUpdateMessage: String?
    /// Distiller's own update (Settings ▸ Updates). See AppModel+AppUpdate.swift.
    var appUpdate: AppRelease?
    var appUpdateStatus: String?
    var isInstallingAppUpdate = false
    /// Set when an automatic check finds a version not announced before; shows an alert.
    var appUpdateToAnnounce: AppRelease?
    /// The result of Distiller ▸ Check for Updates…, when there's no new Distiller to offer.
    var updateCheckSummary: UpdateCheckSummary?
    /// "Did <game> work on Wine X?" after its first session on a newer Wine. See AppModel+RestorePoints.swift.
    var restorePointQuestion: RestorePointQuestion?
    /// "Does <game> work in its rebuilt bottle?" after its first session there.
    var rebuildQuestion: Game?
    /// `settings.json` `restore_point_days`, kept here so Settings updates when it changes.
    var restorePointDays = RestorePointRetention.defaultDays
    /// `settings.json`'s update mode and last check, kept here so views update when they change.
    var componentUpdateMode: ComponentUpdateMode = .ask
    var lastComponentCheck: Date?

    // Setup, recipe building and submission. See AppModel+Authoring.swift.
    var environment: EnvironmentReport?
    var isShowingSetup = false
    var isCreatingRecipe = false
    var gameInWorkshop: Game?
    var gameToSubmit: Game?
    /// The signed-in GitHub account, remembered between launches so it shows while offline.
    var githubUser: GitHubUser?
    var githubLogin: String? { githubUser?.login }
    var isSignedInToGitHub: Bool { githubUser != nil }
    /// The account's picture, downloaded once per sign-in. See AppModel+Authoring.swift.
    var githubAvatar: NSImage?
    var signInCode: DeviceCode?
    /// The `distiller` command on PATH (nil: not running from an app bundle). See AppModel+CommandLineTool.swift.
    var commandLineToolStatus: CommandLineTool.Status?
    var commandLineToolOnPath = true
    /// What the library's games need that isn't installed. See AppModel+Sources.swift.
    var libraryNeeds: [LibraryNeed] = []
    /// The signed-in account collaborates on the community repository. See AppModel+Review.swift.
    var canReviewPullRequests = false
    var reviewSession: ReviewSession?
    var signInTask: Task<Void, Never>?

    func start() async {
        guard engine == nil else { return }
        do {
            let engine = try await Task.detached { try DistillerEngine() }.value
            self.engine = engine
            refreshCommandLineTool()
            self.community = CommunityClient(paths: engine.paths)
            self.setup = EnvironmentSetup(engine: engine)
            self.index = community?.cachedIndex()
            reload()
            checkEnvironment(showIfNeeded: true)
            // Ask where things go before anything is downloaded or installed.
            if !storageConfirmed { isShowingSetup = true }
            await restoreGitHubSession()
            await refreshCommunityQuietly()
            offerToRemoveOrphanedCheckBottles()
            await handlePendingLink()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Recreates the engine so it picks up new storage locations.
    func restartEngine() {
        do {
            let engine = try DistillerEngine()
            self.engine = engine
            self.community = CommunityClient(paths: engine.paths)
            self.setup = EnvironmentSetup(engine: engine)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reload() {
        guard let engine else { return }
        cleanUpLogsIfDue()
        engine.expireRestorePoints()
        // Assign only what changed: reloads run often (every time the app comes to the front,
        // and when Steam adds games), and every assignment redraws the views that read it.
        let unavailable = engine.paths.unavailable
        if unavailable != unavailableStorage { unavailableStorage = unavailable }
        let loaded = engine.library.load()
        if loaded != games { games = loaded }
        refreshLaunchers()
        refreshLibraryState()
        loadMissingPublishedRecipes()
        bottles = engine.bottles.list()
        components = engine.components.installed()
        let needs = engine.libraryNeeds()
        if needs != libraryNeeds { libraryNeeds = needs }
        activeComponentIDs = Set(engine.components.activeComponents().map(\.id))
        unusedComponents = engine.unusedComponents()
        let listings = engine.componentListings()
        if listings != componentListings { componentListings = listings }
        var kept: [String: [String]] = [:]
        for game in games {
            guard let stayOn = (try? engine.bottles.bottle(id: game.bottleID))?.stayOn else { continue }
            for id in stayOn.all { kept[id, default: []].append(game.title) }
        }
        keptForGames = kept
        let settings = StorageSettings.load(fromSupportFolder: engine.paths.root)
        componentUpdateMode = settings.effectiveComponentUpdates
        lastComponentCheck = settings.lastComponentCheck
        restorePointDays = settings.effectiveRestorePointDays
        recordPerformanceAlways = settings.isRecordingPerformanceAlways
        askToShare = settings.isAskingToShare
        commandAsCtrl = settings.isCommandCtrl
        optionAsAlt = settings.isOptionAlt
        environment = setup?.check()
        checkForComponentUpdatesIfDue()
    }

    func resolved(_ game: Game) -> ResolvedRecipe? {
        engine?.resolve(game.recipe, overrides: game.overrides)
    }

    /// Runs long work with a status message and turns failures into an alert.
    func perform(_ message: String, _ work: @escaping @MainActor () async throws -> Void) {
        Task {
            busyMessage = message
            defer {
                busyMessage = nil
                reload()
            }
            do {
                try await work()
            } catch is CancellationError {
                // The player stopped it; nothing to report.
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Components

    func importGPTK(from url: URL) {
        guard let engine else { return }
        perform("Importing D3DMetal from the Game Porting Toolkit…") {
            _ = try await GPTKImporter.importGPTK(from: url, into: engine.components)
        }
    }

    func importComponent(from url: URL, manifest: ComponentManifest) {
        guard let engine else { return }
        perform("Importing \(manifest.displayName)…") {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            if isDirectory.boolValue {
                _ = try engine.components.importDirectory(url, manifest: manifest)
            } else {
                _ = try await engine.components.installArchive(url, manifest: manifest)
            }
        }
    }

    func removeComponent(_ component: InstalledComponent) {
        guard let engine else { return }
        perform("Moving \(component.manifest.displayName) to the Trash…") {
            try engine.components.remove(component)
        }
    }

    // MARK: Games

    func addGame(fromRecipeFile url: URL) {
        perform("Reading the recipe…") {
            let recipe = try RecipeLoader.load(from: url)
            try await self.install(recipe)
        }
    }

    /// Installs a recipe into the player's library, or into `target` (a review workspace).
    func install(_ recipe: Recipe, into target: DistillerEngine? = nil) async throws {
        guard let engine = target ?? self.engine else { return }
        // A game a launcher installs: through the launcher its bottle stage describes.
        if target == nil, recipe.isStaged {
            try await installStaged(recipe, engine: engine)
            return
        }
        // A Steam game's recipe: Steam installs it next to itself.
        if target == nil, SteamLibrary.gameAppID(in: recipe) != nil {
            switch try engine.installSteamGame(recipe) {
            case .alreadyInstalled(let game):
                showLibraryNotice("Steam already has \(game.title). Its entry under Steam now has this recipe's options.")
            case .requested(_, let launcher):
                showLibraryNotice("Asked \(launcher.title) to install \(recipe.game.title). Confirm in Steam's window; it appears under \(launcher.title) once Steam has finished.")
            }
            reload()
            return
        }
        guard await resolveMissingComponents(for: recipe, engine: engine) else { return }
        guard try await prepareComponents(for: recipe, engine: engine) else { return }
        guard let supplied = await askForUserItems(recipe) else { return }
        // Files downloaded from publishers' pages are cloned into the bottle; remove the
        // temporary copies however the install ends.
        let pageDownloads = recipe.install?.compactMap { step -> URL? in
            guard case .userDownload(let download) = step else { return nil }
            return supplied.files[download.id]
        } ?? []
        defer { pageDownloads.forEach(PageDownloadWindow.removeDownload) }
        busyMessage = "Installing \(recipe.game.title)…"
        let session = InstallSession(title: recipe.game.title, tasks: InstallPlan.tasks(for: engine.resolve(recipe)))
        InstallProgressWindow.show(session)
        do {
            _ = try await engine.install(recipe: recipe, supplied: supplied, cancellation: session.cancellation) { progress in
                Task { @MainActor in
                    session.update(progress)
                    self.busyMessage = "Installing \(recipe.game.title): \(progress.message)"
                }
            }
            session.finish(.installed)
        } catch is CancellationError {
            session.finish(.cancelled)
            throw CancellationError()
        } catch {
            session.finish(.failed(error.localizedDescription))
            throw error
        }
    }

    /// Asks for every file and folder the recipe's steps need, and opens the publisher's page
    /// for each file the player downloads there. Returns nil if the player cancels.
    /// `already` holds items known before asking (a rebuild reuses the old bottle's); only the
    /// rest are asked for.
    func askForUserItems(_ recipe: Recipe, already: UserSupplied = UserSupplied()) async -> UserSupplied? {
        var supplied = already
        let pages = Dictionary(RecipeInstaller.pageDownloads(in: recipe).map { ($0.step.id, $0) }, uniquingKeysWith: { first, _ in first })
        for step in recipe.install ?? [] {
            switch step {
            case .userFile(let file) where supplied.files[file.id] != nil: continue
            case .userFolder(let folder) where supplied.folders[folder.id] != nil: continue
            case .userDownload(let download) where supplied.files[download.id] != nil: continue
            case .userFile(let file):
                guard let url = chooseFile(prompt: file.prompt) else { return nil }
                supplied.files[file.id] = url
            case .userFolder(let folder):
                guard let choice = chooseFolder(prompt: folder.prompt) else { return nil }
                supplied.folders[folder.id] = choice
            case .userDownload(let download):
                guard let page = pages[download.id],
                      let url = await PageDownloadWindow.obtain(page.request, verify: { file in
                          try RecipeInstaller.checkPageDownload(file, for: download)
                      }) else {
                    supplied.files.values.filter { $0.path.contains("/distiller-installer-") }.forEach(PageDownloadWindow.removeDownload)
                    return nil
                }
                supplied.files[download.id] = url
            default:
                continue
            }
        }
        return supplied
    }

    /// Starts a game. With `recorder` (Record Performance), or when the player always wants to
    /// be ready to record, it starts with frame timing on and its output feeding the recorder.
    func launch(_ game: Game, recorder: PerformanceRecorder? = nil) {
        guard let engine, running[game.id] == nil else { return }
        if game.launchedBy != nil {
            guard !isLauncherActive(game) else { return }
            return launchLauncherGame(game)
        }
        Task {
            // A game moving to a newer Wine gets a restore point and its bottle updated first.
            if (try? engine.pendingWineMove(for: game)) != nil {
                do {
                    try await prepareWineMove(for: game)
                } catch {
                    errorMessage = error.localizedDescription
                    return
                }
            }
            let started = Date()
            let recorder = recorder ?? (recordPerformanceAlways ? PerformanceRecorder() : nil)
            let stream = recorder?.stream()
            // Starting a launcher that isn't running: the player's start options apply.
            let active = await engine.activeBottlePrefixes()
            let startingLauncher = engine.isLauncher(game) && !engine.isBottleActive(game, active: active)
            do {
                let process = try engine.launch(
                    game, measured: recorder != nil, startingLauncher: startingLauncher,
                    onOutput: stream.map { stream in { stream.append($0) } }
                ) { [weak self] _ in
                    Task { @MainActor in self?.finished(game, started: started) }
                }
                running[game.id] = process
                recorders[game.id] = recorder
            } catch {
                errorMessage = error.localizedDescription
                performanceSessions[game.id]?.gameExited()
            }
        }
    }

    func stop(_ game: Game) {
        guard let engine else { return }
        if game.launchedBy != nil { return stopLauncherGame(game) }
        perform("Stopping \(game.title)…") {
            try await engine.stop(game)
        }
    }

    private func finished(_ game: Game, started: Date) {
        running[game.id] = nil
        recorders[game.id] = nil
        performanceSessions[game.id]?.gameExited()
        guard let engine else { return }
        // A launcher itself: no report or questions (its games get those).
        if engine.isLauncher(game) {
            reload()
            return
        }
        let seconds = Date().timeIntervalSince(started)
        var updated = (try? engine.library.game(id: game.id)) ?? game
        updated.lastPlayedAt = Date()
        updated.secondsPlayed += seconds
        try? engine.library.upsert(updated)
        reload()
        // First session in a rebuilt bottle: ask whether it works (once).
        if let rebuild = updated.rebuild, rebuild.askedAt == nil {
            engine.markRebuildAsked(updated)
            rebuildQuestion = updated
            return
        }
        // First session on a newer Wine: ask whether it worked (once), before any report.
        if let bottle = try? engine.bottles.bottle(id: game.bottleID),
           let point = engine.bottles.restorePoint(of: bottle), point.askedAt == nil, point.confirmedAt == nil {
            engine.markRestorePointAsked(updated)
            restorePointQuestion = RestorePointQuestion(game: updated, point: point)
            return
        }
        askToShareAfterSession(updated, seconds: seconds)
    }

    /// After a game's first real session (not a launch that failed at once), asks once whether
    /// to share it with the community, unless the player said not to ask. Sharing later is in
    /// the game's right-click menu.
    func askToShareAfterSession(_ game: Game, seconds: Double) {
        guard let engine, seconds > 120, askToShare, game.shareAskedAt == nil, !engine.isLauncher(game) else { return }
        var updated = game
        updated.shareAskedAt = Date()
        try? engine.library.upsert(updated)
        shareQuestion = updated
    }

    func setAskToShare(_ ask: Bool) {
        guard let engine else { return }
        var settings = StorageSettings.load(fromSupportFolder: engine.paths.root)
        settings.askToShare = ask ? nil : false
        do {
            try settings.save(toSupportFolder: engine.paths.root)
            askToShare = ask
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func removeGame(_ game: Game) {
        guard let engine else { return }
        // A game a launcher installed is uninstalled by the launcher (else the next sync adds it back).
        if game.launchedBy != nil { return uninstallLauncherGame(game) }
        perform("Removing \(game.title)…") {
            try engine.library.remove(id: game.id)
            engine.removeIcons(for: game)
            // A launcher's entry takes the games installed in its bottle with it.
            for launcherGame in self.games where launcherGame.launchedBy?.launcherID == game.id {
                try? engine.library.remove(id: launcherGame.id)
                engine.removeIcons(for: launcherGame)
            }
            // A bottle other entries still use stays.
            let othersShare = engine.library.load().contains { $0.bottleID == game.bottleID }
            if !othersShare, let bottle = try? engine.bottles.bottle(id: game.bottleID) {
                try engine.bottles.delete(bottle)
            }
            // Setups being tried have bottles of their own.
            for trial in game.trials ?? [] where trial.bottleID != game.bottleID {
                if let bottle = try? engine.bottles.bottle(id: trial.bottleID) { try engine.bottles.delete(bottle) }
            }
            // A rebuild not yet decided still has the old bottle.
            if let previous = game.rebuild?.previousBottleID, let bottle = try? engine.bottles.bottle(id: previous) {
                try engine.bottles.delete(bottle)
            }
        }
    }

    func showLog(for game: Game) {
        guard let log = engine?.runner.latestLog(named: game.id) else {
            errorMessage = "\(game.title) has no log yet. Logs appear after the first launch."
            return
        }
        NSWorkspace.shared.open(log)
    }

    func revealBottle(id: String) {
        guard let engine, let bottle = try? engine.bottles.bottle(id: id) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([engine.bottles.root(of: bottle)])
    }

    // MARK: Community

    func refreshCommunity() {
        guard let community else { return }
        perform("Downloading community recipes…") {
            self.index = try await community.refreshIndex()
            self.forgetPublishedRecipes()
        }
    }

    func installFromCommunity(_ recipe: IndexRecipe) {
        guard let community else { return }
        perform("Downloading the recipe…") {
            let loaded = try await community.fetchRecipe(recipe)
            try await self.install(loaded)
        }
    }

    /// The web form for a report, for players not signed in (not measured).
    func reportURL(for game: Game, draft: ReportDraft) -> URL? {
        guard let engine, let community else { return nil }
        return community.reportURL(
            gameSlug: game.recipe.game.slug, recipeID: asShared(game).recipe.id, hardware: engine.hardware,
            stars: draft.stars, crashed: draft.crashed,
            wineVersion: draft.wineVersion, graphicsVersion: draft.graphicsVersion, notes: draft.notes
        )
    }

    /// Files a report as an issue with the player's GitHub sign-in. Returns the issue's address.
    func fileReport(for game: Game, draft: ReportDraft) async throws -> URL {
        guard let engine, let token = tokenStore.load() else { throw GitHubError.notSignedIn }
        return try await RecipeSubmitter(repository: repository, token: token)
            .fileReport(draft, gameSlug: game.recipe.game.slug, recipeID: asShared(game).recipe.id, gameTitle: game.title, hardware: engine.hardware)
    }

    // MARK: Helpers

    func chooseFile(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.message = prompt
        panel.prompt = "Choose"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// A folder, with the choice to use it where it is rather than copy it into the bottle.
    func chooseFolder(prompt: String) -> UserFolderSource? {
        let panel = NSOpenPanel()
        panel.message = prompt
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        let linkBox = NSButton(checkboxWithTitle: "Use the folder where it is instead of copying it", target: nil, action: nil)
        linkBox.toolTip = "The game reads and writes its files in that folder, including data it updates when it starts. A folder on another drive is used where it is unless you uncheck this."
        panel.accessoryView = linkBox
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        // The box can't follow the selection while the panel is open, so an untouched box
        // means "decide by drive": a folder on another drive than the bottles is used in place.
        let otherDrive = StorageVolume(containing: url)?.root != bottlesVolume?.root
        return UserFolderSource(url: url, linkInPlace: linkBox.state == .on || otherDrive)
    }
}
