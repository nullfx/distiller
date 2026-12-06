import CryptoKit
import Foundation

/// Turns a player's recipe into the shareable one: installed from the publisher's public
/// installer instead of files on the player's Mac. `DistillerEngine.runCommunityCheck`
/// proves that recipe works before it can be submitted.
public enum CommunityCheck {
    /// The captures shared unless the player picks others: the first three the player took
    /// (or the game saved), or, only when there are none of those, the first three automatic ones.
    public static func defaultSharedCaptures(_ captures: [String], automatic: [String]) -> [String]? {
        let own = captures.filter { !automatic.contains($0) }
        let shared = Array((own.isEmpty ? automatic : own).prefix(CommunityMedia.maxSharedScreenshots))
        return shared.isEmpty ? nil : shared
    }

    /// Install steps that only make sense on the player's Mac (their files and folders, and
    /// installers run from them) are replaced; settings steps are kept.
    static func isKeptStep(_ step: InstallStep) -> Bool {
        switch step {
        case .winetricks, .registry, .dllOverride: return true
        case .download, .userDownload, .extract, .copy, .runWindows, .userFile, .userFolder: return false
        }
    }

    /// Where the installer is downloaded to in the bottle, and the steps that run it. An MSI
    /// goes to C:\Installers so msiexec can reach it. An installer with a direct link is
    /// downloaded from it; one with only its publisher's page is downloaded by the player from
    /// that page (a `user_download` step), saved as `fileName` (the name of the file the
    /// community check got).
    public static func installerSteps(_ installer: PublicInstaller, sha256: String, signer: String? = nil, fileName: String? = nil, title: String? = nil) throws -> [InstallStep] {
        let name: String
        let fetch: (String) -> InstallStep
        if let link = installer.url {
            guard let url = URL(string: link), url.scheme?.lowercased() == "https" else {
                throw DistillerError.insecureURL(link)
            }
            name = RecipeDraft.windowsSafeName(url.lastPathComponent.isEmpty ? "setup.exe" : url.lastPathComponent)
            fetch = { target in
                .download(.init(url: link, sha256: sha256, signer: signer, to: target))
            }
        } else if let page = installer.page {
            guard let url = URL(string: page), url.scheme?.lowercased() == "https" else {
                throw DistillerError.insecureURL(page)
            }
            let given = (fileName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            name = RecipeDraft.windowsSafeName(given.isEmpty ? "setup.exe" : given)
            let prompt = "Download \(title.map { "\($0)'s" } ?? "the game's") installer from its publisher's download page."
            fetch = { target in
                .userDownload(.init(id: installerDownloadID, prompt: prompt, page: page,
                                    sha256: sha256, signer: signer, to: target))
            }
        } else {
            throw DistillerError.invalidRecipe("game.installer needs its download link (url) or its download page (page).")
        }
        let args = installer.args ?? []
        if (name as NSString).pathExtension.lowercased() == "msi" {
            let target = "C:\\Installers\\\(name)"
            return [
                fetch(target),
                .runWindows(.init(path: "C:\\windows\\system32\\msiexec.exe", args: ["/i", target] + args, wait: true)),
            ]
        }
        let target = "cache/\(name)"
        return [
            fetch(target),
            .runWindows(.init(path: target, args: args.isEmpty ? nil : args, wait: true)),
        ]
    }

    /// The id of the `user_download` step for an installer from a download page.
    public static let installerDownloadID = "installer"

    /// The shareable recipe: the player's settings, installed from the public installer, and
    /// launching `launchExe` (found after the installer ran). Throws without `game.installer`.
    /// `installerSigner`, for an installer that `updates`, verifies it by its publisher's
    /// signature instead of `installerSHA256` (and raises the recipe to schema 2).
    /// `installerFileName` names the installer the check got from the download page, for an
    /// installer with only a page.
    public static func shareableRecipe(from recipe: Recipe, installerSHA256: String, installerSigner: String? = nil, installerFileName: String? = nil, launchExe: String?) throws -> Recipe {
        guard let installer = recipe.game.installer else {
            throw DistillerError.invalidRecipe("it has no official public installer (game.installer: its download link or page).")
        }
        var shared = recipe
        // Settings first, so runtimes and registry values are in place before the installer
        // runs; the installer last, since it may start a launcher or the game and keep running.
        shared.install = (recipe.install ?? []).filter(isKeptStep) + (try installerSteps(installer, sha256: installerSHA256, signer: installerSigner, fileName: installerFileName, title: recipe.game.title))
        // Shared recipes are schema 4, with their configuration's ID.
        shared.schema = shared.sharedSchemaVersion
        shared = ConfigurationID.assigned(shared)
        if let launchExe {
            shared.launch = LaunchSpec(exe: launchExe, args: recipe.launch?.args, workingDir: nil)
        } else {
            shared.launch = nil
        }
        return shared
    }

    /// Identifies a recipe's content: what changes how it installs or runs. Left out: notes,
    /// name, authors, where it was forked from, the Macs it's built for (`target`, taken from
    /// the current recipe at submit), its ID (made from the content, `ConfigurationID`, and
    /// may gain a variant number when shared) and its schema number (shared recipes use 4).
    /// Empty lists, empty settings and missing ones count as the same, so saving a recipe
    /// without changing it doesn't make its check out of date.
    public static func fingerprint(_ recipe: Recipe) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: content(recipe), options: [.sortedKeys])) ?? Data()
        return "v2:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The fingerprint before empty settings and the target were left out (checks recorded
    /// before 1.2.4), still accepted so those checks stay current.
    static func legacyFingerprint(_ recipe: Recipe) -> String {
        var stripped = descriptiveFieldsRemoved(recipe)
        stripped.target = recipe.target
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(stripped)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func descriptiveFieldsRemoved(_ recipe: Recipe) -> Recipe {
        var stripped = recipe
        stripped.id = ""
        stripped.schema = 0
        stripped.notes = nil
        stripped.name = nil
        stripped.authors = nil
        stripped.forkedFrom = nil
        stripped.target = nil
        return stripped
    }

    /// The recipe's content as a JSON object, without its descriptive fields and with empty
    /// values removed: what `fingerprint` hashes and `changes` compares.
    static func content(_ recipe: Recipe) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(descriptiveFieldsRemoved(recipe)),
              let object = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        return (pruned(object) as? [String: Any]) ?? [:]
    }

    private static func pruned(_ value: Any) -> Any? {
        switch value {
        case is NSNull:
            return nil
        case let dictionary as [String: Any]:
            let kept = dictionary.compactMapValues(pruned)
            return kept.isEmpty ? nil : kept
        case let array as [Any]:
            let kept = array.compactMap(pruned)
            return kept.isEmpty ? nil : kept
        case let string as String:
            return string.isEmpty ? nil : string
        default:
            return value
        }
    }

    /// Whether a fingerprint recorded earlier (by this version or before 1.2.4) is `recipe`'s.
    public static func matches(_ recorded: String?, _ recipe: Recipe) -> Bool {
        guard let recorded else { return false }
        return recorded == fingerprint(recipe) || recorded == legacyFingerprint(recipe)
    }

    /// Whether `game` has a passing check that still matches its recipe. It's kept with the
    /// game in the library, so it stays valid (whether or not the recipe was ever submitted)
    /// until the recipe's content changes.
    public static func isCurrent(_ game: Game) -> Bool {
        guard let check = game.communityCheck else { return false }
        return matches(check.sourceFingerprint, game.recipe)
    }

    /// What changed in the game's recipe since its check passed, in words ("launch options",
    /// "winetricks"), for checks that recorded the recipe they started from. Empty when it's
    /// current or unknown.
    public static func changes(_ game: Game) -> [String] {
        guard !isCurrent(game), let source = game.communityCheck?.sourceRecipe else { return [] }
        let before = content(source), after = content(game.recipe)
        var changed: [String] = []
        for key in Set(before.keys).union(after.keys).sorted() {
            let old = before[key], new = after[key]
            if let old = old as? [String: Any], let new = new as? [String: Any] {
                for inner in Set(old.keys).union(new.keys).sorted() where !same(old[inner], new[inner]) {
                    changed.append(settingName(key, inner))
                }
            } else if !same(old, new) {
                changed.append(settingName(key, nil))
            }
        }
        return changed
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?):
            let encode = { (value: Any) in try? JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys]) }
            return encode(a) == encode(b)
        default: return false
        }
    }

    private static func settingName(_ key: String, _ inner: String?) -> String {
        switch (key, inner) {
        case ("launch", "args"): return "launch options"
        case ("launch", "exe"): return "the program it starts"
        case ("launch", let inner?): return "launch \(inner.replacingOccurrences(of: "_", with: " "))"
        case ("stack", "runner"): return "the Wine build"
        case ("stack", "graphics"), ("stack", "graphics_version"): return "the graphics layer"
        case ("prefix", "winetricks"): return "winetricks"
        case ("install", _): return "the install steps"
        case ("game", _): return "the game's details"
        case (let key, let inner?): return "\(key.replacingOccurrences(of: "_", with: " ")) \(inner.replacingOccurrences(of: "_", with: " "))"
        case (let key, nil): return key.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// What to submit: the checked recipe, with the player's current notes and name.
    public static func recipeToSubmit(for game: Game) -> Recipe? {
        guard isCurrent(game), var recipe = game.communityCheck?.recipe else { return nil }
        recipe.notes = game.recipe.notes
        recipe.name = game.recipe.name
        recipe.target = game.recipe.target
        // A check from before configuration IDs: schema 4 and its configuration's ID.
        recipe.schema = recipe.sharedSchemaVersion
        return ConfigurationID.assigned(recipe)
    }
}
