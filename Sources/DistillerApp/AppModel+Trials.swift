import AppKit
import Foundation
import DistillerCore

/// Trying other setups for a game (Workshop ▸ Bottle ▸ Setups): another Wine or graphics layer,
/// played and recorded beside the game's own, then used or discarded.
extension AppModel {
    /// Makes a trial: a copy of the game's bottle opened with the other Wine (or the game's own
    /// bottle when only the graphics layer changes). If the other Wine can't open the copy, offers
    /// to install the recipe again into a fresh bottle instead.
    func createTrial(for game: Game, wine: TrialWine, graphics: GraphicsBackend, graphicsBuild: String? = nil,
                     wrapper: String? = nil, vulkanDriver: String? = nil) {
        guard let engine else { return }
        let owner = engine.trialOwner(for: game)
        guard running[game.id] == nil, running[owner.id] == nil, !isLauncherActive(owner) else {
            errorMessage = "Quit \(owner.title) before trying another setup: its bottle is copied as it is."
            return
        }
        Task {
            busyMessage = "Setting up \(game.title) with \(wine.displayName) and \(graphics.displayName)…"
            defer { busyMessage = nil; reload() }
            do {
                try await engine.createTrial(for: game, wine: wine, graphics: graphics, graphicsBuild: graphicsBuild,
                                             wrapper: wrapper, vulkanDriver: vulkanDriver) { message in
                    Task { @MainActor in self.busyMessage = message }
                }
                refreshWorkshopGame(game.id)
            } catch let failed as TrialCloneFailed {
                guard askToReinstall(game, failed) else { return }
                await reinstallTrial(for: game, wine: wine, graphics: graphics, graphicsBuild: graphicsBuild,
                                     wrapper: wrapper, vulkanDriver: vulkanDriver)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func askToReinstall(_ game: Game, _ failed: TrialCloneFailed) -> Bool {
        let alert = NSAlert()
        alert.messageText = "\(failed.wine) couldn't open \(game.title)'s bottle"
        alert.informativeText = "\(failed.reason)\n\nInstall \(game.title)'s recipe again into a fresh bottle with \(failed.wine)? That runs its installer again; your game's own bottle isn't touched."
        alert.addButton(withTitle: "Install Again")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func reinstallTrial(for game: Game, wine: TrialWine, graphics: GraphicsBackend, graphicsBuild: String?,
                                wrapper: String?, vulkanDriver: String?) async {
        guard let engine else { return }
        let reused = (try? engine.rebuildItems(for: game)) ?? UserSupplied()
        guard let supplied = await askForUserItems(game.recipe, already: reused) else { return }
        let temporary = supplied.files.values.filter { $0.path.contains("/distiller-installer-") }
        defer { temporary.forEach(PageDownloadWindow.removeDownload) }
        busyMessage = "Installing \(game.title) with \(wine.displayName)…"
        do {
            try await engine.createTrial(for: game, wine: wine, graphics: graphics, graphicsBuild: graphicsBuild,
                                         wrapper: wrapper, vulkanDriver: vulkanDriver, reinstall: true, supplied: supplied) { message in
                Task { @MainActor in self.busyMessage = "Installing \(game.title): \(message)" }
            }
            refreshWorkshopGame(game.id)
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func playTrial(_ game: Game, _ trial: GameTrial) {
        guard let engine else { return }
        launch(engine.trialGame(game, trial))
    }

    func recordTrial(_ game: Game, _ trial: GameTrial) {
        guard let engine else { return }
        recordPerformance(engine.trialGame(game, trial))
    }

    func useTrial(_ game: Game, _ trial: GameTrial) {
        guard let engine else { return }
        do {
            try engine.useTrial(game, trial)
            refreshWorkshopGame(game.id)
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
    }

    func discardTrial(_ game: Game, _ trial: GameTrial) {
        guard let engine else { return }
        guard running[game.id] == nil else {
            errorMessage = "Quit \(game.title) before discarding a setup."
            return
        }
        do {
            try engine.discardTrial(game, trial)
            refreshWorkshopGame(game.id)
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
    }

    /// The best recording (highest average frame rate) of a setup: the game's recordings made
    /// with that Wine build and graphics layer build (`layer`, "id@version"; nil for WineD3D).
    func bestResult(for game: Game, wine: String, layer: String?, extras: [String]? = nil) -> PerformanceSummary? {
        guard let engine else { return nil }
        return engine.performanceRecords(for: game.id)
            .filter { $0.wine == wine && $0.graphics == layer && ($0.extras ?? []) == (extras ?? []) }
            .map(\.summary)
            .max { $0.fpsAverage < $1.fpsAverage }
    }

    /// The best recording of the game's own setup.
    func bestResult(for game: Game) -> PerformanceSummary? {
        guard let engine, let stack = try? engine.selectStack(for: game) else { return nil }
        return bestResult(for: game, wine: stack.wine.manifest.composedFrom?.first ?? stack.wine.id, layer: stack.graphics?.id,
                          extras: engine.extraIDs(for: game))
    }

    /// The best recording of a trial: its Wine with the graphics layer build it plays with.
    func bestResult(for game: Game, trial: GameTrial) -> PerformanceSummary? {
        guard let engine else { return nil }
        let played = engine.trialGame(game, trial)
        let layer = (try? engine.selectStack(for: played))?.graphics?.id
        return bestResult(for: game, wine: trial.wine, layer: layer, extras: engine.extraIDs(for: played))
    }

    private func refreshWorkshopGame(_ id: String) {
        if gameInWorkshop?.id == id, let updated = try? engine?.library.game(id: id) { gameInWorkshop = updated }
    }
}
