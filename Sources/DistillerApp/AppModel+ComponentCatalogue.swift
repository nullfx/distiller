import AppKit
import Foundation
import DistillerCore

/// Components as a catalogue: installing any version a source lists, keeping versions no game
/// needs, and pausing a component's new versions.
extension AppModel {
    /// Downloads, checks and installs one version of a listed component. A version that isn't
    /// the newest is kept, so cleanup doesn't remove what the player asked for.
    func installVersion(_ listing: ComponentListing, _ version: ComponentListing.Version) {
        guard let engine, let source = listing.source, let listed = version.listed else { return }
        if source.containsD3DMetal == true {
            let alert = NSAlert()
            alert.messageText = "\(source.name) includes Apple's D3DMetal"
            alert.informativeText = "Its publisher answers for distributing D3DMetal under Apple's terms; Distiller doesn't host or provide it. Download it from the publisher?"
            alert.addButton(withTitle: "Download")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        perform("Downloading \(source.name) \(listed.version)…") {
            try await engine.installListedVersion(source, listed) { message in
                Task { @MainActor in self.busyMessage = message }
            }
            self.componentUpdates.removeAll { $0.id == listing.id && VersionNumber($0.availableVersion) <= VersionNumber(listed.version) }
        }
    }

    /// Keeps (or stops keeping) an installed version even when no game needs it.
    func setKept(_ component: InstalledComponent, _ kept: Bool) {
        guard let engine else { return }
        do {
            try engine.components.setKept(component.id, kept)
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
    }

    /// Skips a version (one that broke the player's games): it's removed, never installed as an
    /// update again, and later versions still are. Asks first when it's installed.
    func skipVersion(_ listing: ComponentListing, _ version: ComponentListing.Version) {
        guard let engine else { return }
        if version.isInstalled {
            let alert = NSAlert()
            alert.messageText = "Skip \(listing.name) \(version.version)?"
            alert.informativeText = "It moves to the Trash and won't be installed as an update again; newer versions still will be. Games that follow updates use the newest version you still have."
            alert.addButton(withTitle: "Skip and Remove")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        do {
            if let kept = try engine.skipVersion(listing.id, version: version.version) {
                componentUpdateMessage = "Skipping \(listing.name) \(version.version). \(kept)"
            }
            componentUpdates.removeAll { $0.id == listing.id && $0.availableVersion == version.version }
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
    }

    func unskipVersion(_ listing: ComponentListing, _ version: ComponentListing.Version) {
        guard let engine else { return }
        do {
            try engine.components.setSkipped("\(listing.id)@\(version.version)", false)
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
        checkForComponentUpdates(includingApp: false)
    }

    /// Pauses (or resumes) a component's new versions: update checks and automatic updates
    /// skip it.
    func setUpdatesPaused(_ listing: ComponentListing, _ paused: Bool) {
        guard let engine else { return }
        do {
            try engine.components.setUpdatesPaused(listing.id, paused)
            if paused { componentUpdates.removeAll { $0.id == listing.id } }
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
        if !paused { checkForComponentUpdates(includingApp: false) }
    }
}
