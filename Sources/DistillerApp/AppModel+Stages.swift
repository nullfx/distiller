import AppKit
import DistillerCore

extension AppModel {
    /// Adds a staged recipe (a game a launcher installs) through the launcher that runs as its
    /// bottle stage says. Without one in the library, offers to set that launcher up first
    /// (in a bottle of its own, from its public installer, as any recipe), then adds the game.
    func installStaged(_ recipe: Recipe, engine: DistillerEngine) async throws {
        let stages = try await community?.stages(for: recipe, store: engine.stageStore) ?? engine.stageStore.stages(for: recipe)
        var result = try engine.installStagedRecipe(recipe, stages: stages)
        if case .needsLauncher(let bottle) = result {
            guard confirmLauncherSetup(bottle, for: recipe) else { return }
            let launcherRecipe = try bottle.launcherRecipe()
            let before = Set(engine.library.load().map(\.id))
            try await install(launcherRecipe)
            // Its entry remembers the stage it was set up from, so its games name it.
            guard var entry = engine.library.load().first(where: { !before.contains($0.id) && engine.isLauncher($0) }) else { return }
            entry.stage = bottle.ref
            try engine.library.upsert(entry)
            reload()
            result = try engine.installStagedRecipe(recipe, stages: stages)
        }
        switch result {
        case .alreadyInstalled(let game):
            showLibraryNotice("\(game.title) is already installed. Its entry now has this recipe's options.")
        case .requested(let launcher):
            showLibraryNotice("Asked \(launcher.title) to install \(recipe.game.title). Confirm in \(launcher.title)'s window; it appears under \(launcher.title) once it has finished.")
        case .installInLauncher(let launcher):
            showLibraryNotice("Install \(recipe.game.title) in \(launcher.title). It appears under \(launcher.title) with this recipe's options once it's installed.")
        case .needsLauncher:
            break
        }
        reload()
    }

    /// Sets the launchers a launcher's game runs through after its own (`LaunchStagesSection`).
    func setLaunchStages(_ chain: [(stage: Stage, skip: Bool)], for game: Game) {
        guard let engine else { return }
        do {
            try engine.setLaunchStages(chain, for: game)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Picks the icon a submission shares: an image, or a program's icon, starting in the
    /// game's folder.
    func chooseCommunityIcon(for game: Game) {
        guard let engine else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose \(game.title)'s icon: an image, or the game's program (.exe)."
        panel.allowedContentTypes = [.image, .icns, .ico, .exe]
        if let folder = engine.installFolderURL(of: game) {
            panel.directoryURL = folder
        } else if let bottle = try? engine.bottles.bottle(id: game.bottleID) {
            panel.directoryURL = engine.bottles.prefix(of: bottle).appendingPathComponent("drive_c")
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try engine.setCommunityCheckIcon(for: game, from: url)
            communityIconRevision += 1
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Shares the icon the game has in the library.
    func useLibraryIconForCommunity(_ game: Game) {
        guard let engine, let url = engine.iconURL(for: game) else { return }
        do {
            try engine.setCommunityCheckIcon(for: game, from: url)
            communityIconRevision += 1
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func confirmLauncherSetup(_ bottle: Stage, for recipe: Recipe) -> Bool {
        let stack = bottle.stack.map { "\($0.runner.source ?? $0.runner.family) \($0.runner.version ?? "") with \($0.graphics.displayName)" } ?? ""
        let alert = NSAlert()
        alert.messageText = "Set up \(bottle.launcher.title) for \(recipe.game.title)?"
        alert.informativeText = """
            This recipe runs \(recipe.game.title) in a \(bottle.launcher.title) set up with \(stack.replacingOccurrences(of: "  ", with: " ")), which isn't in your library yet.

            Distiller installs \(bottle.launcher.title) from its publisher's installer, in a bottle of its own. Sign in there, and \(bottle.launcher.title) installs the game. Games that use this setup share that \(bottle.launcher.title).
            """
        alert.addButton(withTitle: "Set Up \(bottle.launcher.title)")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
