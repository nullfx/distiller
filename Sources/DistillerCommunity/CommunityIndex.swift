import Foundation
import DistillerCore

/// The shape of `index.json`, as written by `scripts/build_index.py` in distiller-recipes.
/// Schema 2 added each game's details (from `games/<slug>.yaml`), a summary across its
/// recipes, and `detail` (the path of `games/<slug>.json`). Schema 3 scores reports 0–100
/// (`rating`) with the players' stars, instead of medal tiers. Schema 4 has configurations
/// (`ConfigurationID`): each recipe's configuration, variant, revision, stack details and
/// target, and `ranked` in summaries. Older files still decode (without those).
public struct CommunityIndex: Codable, Equatable, Sendable {
    public var schema: Int
    public var generatedAt: String
    public var repository: String
    public var games: [IndexGame]
    /// The launcher stages the listed recipes use (1.3).
    public var stages: [IndexStage]?

    enum CodingKeys: String, CodingKey {
        case schema, repository, games, stages
        case generatedAt = "generated_at"
    }

    public func stage(_ ref: String) -> IndexStage? { stages?.first { $0.ref == ref } }
}

/// A launcher stage as the index lists it: who the launcher is, its kind, and for a bottle
/// stage its Wine and graphics; the games whose recipes use it.
public struct IndexStage: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// `<launcher slug>/<stage id>`, as recipes name it.
    public var ref: String
    public var kind: Stage.Kind
    public var launcher: Stage.Launcher
    public var path: String
    public var name: String?
    public var graphics: String?
    public var runnerFamily: String?
    public var runnerSource: String?
    public var runnerVersion: String?
    public var graphicsVersion: String?
    public var winetricks: [String]?
    public var games: [String]?

    enum CodingKeys: String, CodingKey {
        case id, ref, kind, launcher, path, name, graphics, winetricks, games
        case runnerFamily = "runner_family"
        case runnerSource = "runner_source"
        case runnerVersion = "runner_version"
        case graphicsVersion = "graphics_version"
    }

    /// "Steam · Sikarugir 10.0_8 + D3DMetal" for a bottle stage; the launcher for a launch stage.
    public var label: String {
        guard kind == .bottle, let graphics else { return launcher.title }
        let wine = [runnerSource ?? runnerFamily, runnerVersion].compactMap { $0 }.joined(separator: " ")
        let layer = [GraphicsBackend(rawValue: graphics)?.displayName ?? graphics, graphicsVersion].compactMap { $0 }.joined(separator: " ")
        return "\(launcher.title) · \(wine) + \(layer)"
    }
}

public struct IndexGame: Codable, Equatable, Sendable, Identifiable {
    public var slug: String
    public var title: String
    public var recipes: [IndexRecipe]
    public var publisher: String?
    public var developer: String?
    public var releaseYear: Int?
    public var genres: [String]?
    public var description: String?
    public var website: String?
    public var stores: [IndexStore]?
    /// The official installer when it has a direct link. One with only a download page is
    /// published as `downloadPage` instead, because Distiller 1.0 needs every installer here to
    /// have a url; use `officialInstaller` for either.
    public var installer: PublicInstaller?
    public var downloadPage: String?
    /// The installer from `downloadPage` changes with every update.
    public var downloadPageUpdates: Bool?
    /// Path of the game's detail file, relative to the index: "games/<slug>.json".
    public var detail: String?
    /// Across all its recipes.
    public var summary: ReportSummary?
    /// Graphics layers its recipes use.
    public var graphics: [String]?
    /// Date of the newest report ("2026-11-01").
    public var updated: String?
    /// The game's icon, relative to the index: "media/<slug>/icon.png". See `CommunityRepository.mediaURL`.
    public var icon: String?
    public var id: String { slug }

    /// The official installer: its direct link and page, or only its download page.
    public var officialInstaller: PublicInstaller? {
        installer ?? downloadPage.map { PublicInstaller(url: nil, page: $0, updates: downloadPageUpdates) }
    }

    enum CodingKeys: String, CodingKey {
        case slug, title, recipes, publisher, developer, genres, description, website, stores, installer, detail, summary, graphics, updated, icon
        case releaseYear = "release_year"
        case downloadPage = "download_page"
        case downloadPageUpdates = "download_page_updates"
    }
}

public struct IndexStore: Codable, Equatable, Sendable, Hashable {
    /// "publisher", "steam", "gog", "epic", "microsoft" or "other".
    public var name: String
    public var url: String
}

public struct IndexRecipe: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String?
    /// Repository-relative path, such as "recipes/guild-wars-2/guild-wars-2-3f9a1c07.yaml".
    public var path: String
    public var graphics: String
    public var runnerFamily: String
    public var forkedFrom: String?
    /// The configuration this recipe is (its ID without a variant number), and its variant
    /// (1 for the configuration itself). Schema 4.
    public var configuration: String?
    public var variant: Int?
    /// The published file's revision (first 12 hex of its SHA-256); reports name the one they ran.
    public var revision: String?
    public var runnerSource: String?
    public var runnerVersion: String?
    public var graphicsVersion: String?
    /// Schema 6: a Direct3D wrapper and a Vulkan driver (source tags) and their pinned versions.
    public var wrapper: String?
    public var wrapperVersion: String?
    public var vulkanDriver: String?
    public var vulkanDriverVersion: String?
    public var winetricks: [String]?
    public var target: RecipeTarget?
    public var summary: ReportSummary
    public var byHardware: [String: ReportSummary]
    /// Up to three screenshots from the recipe's community check, cover first, relative to
    /// the index: "media/<slug>/<recipe-id>/1.jpg".
    public var screenshots: [String]?
    public var cover: String? { screenshots?.first }
    /// For a game a launcher installs (1.3): the stages it runs through, bottle stage first.
    public var stages: [StageUse]?

    enum CodingKeys: String, CodingKey {
        case id, name, path, graphics, summary, screenshots, configuration, variant, revision, winetricks, target, stages
        case runnerFamily = "runner_family"
        case forkedFrom = "forked_from"
        case byHardware = "by_hardware"
        case runnerSource = "runner_source"
        case runnerVersion = "runner_version"
        case graphicsVersion = "graphics_version"
        case wrapper
        case wrapperVersion = "wrapper_version"
        case vulkanDriver = "vulkan_driver"
        case vulkanDriverVersion = "vulkan_driver_version"
    }

    /// For a game a launcher installs: the launcher it runs in ("Steam"), from its bottle stage.
    public var launcherName: String? {
        guard let slug = stages?.first?.launcherSlug, !slug.isEmpty else { return nil }
        let known = LauncherKind.allCases.first { $0.stageLauncher.slug == slug }
        return known?.displayName ?? slug.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// "Wine Staging 11.21 + DXVK + MoltenVK 1.10.3": the stack it names.
    public var stackLabel: String {
        let wine = [runnerSource ?? runnerFamily, runnerVersion].compactMap { $0 }.joined(separator: " ")
        // DXVK's name says "+ MoltenVK"; with another Vulkan driver chosen, that's named instead.
        let layerName = vulkanDriver != nil && graphics == GraphicsBackend.dxvk.rawValue ? "DXVK" : GraphicsBackend(rawValue: graphics)?.displayName ?? graphics
        let layer = [layerName, graphicsVersion].compactMap { $0 }.joined(separator: " ")
        let extras = [(wrapper, wrapperVersion), (vulkanDriver, vulkanDriverVersion)].compactMap { tag, version in
            tag.map { GameTrial.extraName($0 + (version.map { "@\($0)" } ?? "")) }
        }
        return ([wine, layer] + extras).joined(separator: " + ")
    }

    /// A heading for lists: its stack, its variant number after the first, and its name when it
    /// says more than the game's title.
    public func heading(gameTitle: String) -> String {
        var parts = [launcherName.map { "\($0) · \(stackLabel)" } ?? stackLabel]
        if let variant, variant > 1 { parts.append("variant \(variant)") }
        if let name, !name.isEmpty, name != gameTitle { parts.append(name) }
        return parts.joined(separator: " · ")
    }

    /// Whether it's built for `hardware` (no target: any Mac).
    public func fits(_ hardware: HardwareProfile) -> Bool {
        target.map { $0.matches(hardware) } ?? true
    }
}

/// What a recipe's (or game's) reports add up to: the average report score from 0 to 100
/// (`rating`; `ReportScore`), the players' average stars, how many reports and how many were
/// measured, and the median measured frame rate. Scores show from the first report.
public struct ReportSummary: Codable, Equatable, Sendable {
    public var reports: Int
    public var measuredReports: Int?
    public var rating: Double?
    /// The rating pulled toward 50 by three reports' worth, for ordering (schema 4): many good
    /// reports outrank one perfect one. The rating is what's shown.
    public var ranked: Double?
    public var stars: Double?
    public var medianFPS: Double?

    enum CodingKeys: String, CodingKey {
        case reports, rating, stars, ranked
        case measuredReports = "measured_reports"
        case medianFPS = "median_fps"
    }

    public init(reports: Int, measuredReports: Int? = nil, rating: Double? = nil, ranked: Double? = nil, stars: Double? = nil, medianFPS: Double? = nil) {
        self.reports = reports
        self.measuredReports = measuredReports
        self.rating = rating
        self.ranked = ranked
        self.stars = stars
        self.medianFPS = medianFPS
    }
}

public struct RankedRecipe: Identifiable, Sendable {
    public var recipe: IndexRecipe
    /// Weighted score from 0 to 100, or nil without any reports.
    public var rating: Double?
    /// Plain-language basis for the score, such as "3 reports from Macs like yours".
    public var evidence: String
    /// Whether the recipe is built for this Mac (its `target`).
    public var fitsThisMac: Bool = true
    /// The order: the weighted score pulled toward 50 by `RecipeRanker.priorWeight` reports.
    public var rankScore: Double?
    public var id: String { recipe.id }
}

/// Ranks a game's recipes for one Mac. Reports from the exact hardware key count fully,
/// reports from the same chip family count half, and all others a quarter. Recipes built for
/// this Mac (their `target`) come first; then the weighted score, pulled toward 50 as if it
/// had `priorWeight` more full reports of 50 (like the index's `ranked`), so many good
/// reports outrank a single perfect one.
public enum RecipeRanker {
    public static let prior = 50.0
    public static let priorWeight = 3.0

    public static func rank(_ recipes: [IndexRecipe], for hardware: HardwareProfile) -> [RankedRecipe] {
        recipes.map { recipe in
            var weightedScore = 0.0
            var totalWeight = 0.0
            var exact = 0
            var sameFamily = 0
            for (key, summary) in recipe.byHardware {
                guard let score = summary.rating, summary.reports > 0 else { continue }
                let weight: Double
                if key == hardware.hardwareKey {
                    weight = 1
                    exact += summary.reports
                } else if key.split(separator: "-").first.map(String.init) == hardware.chipFamily {
                    weight = 0.5
                    sameFamily += summary.reports
                } else {
                    weight = 0.25
                }
                weightedScore += score * weight * Double(summary.reports)
                totalWeight += weight * Double(summary.reports)
            }
            var evidence: String
            if exact > 0 {
                evidence = "\(exact) \(exact == 1 ? "report" : "reports") from Macs like yours"
            } else if sameFamily > 0 {
                evidence = "\(sameFamily) \(sameFamily == 1 ? "report" : "reports") from other \(hardware.chipFamily) Macs"
            } else if recipe.summary.reports > 0 {
                evidence = "\(recipe.summary.reports) \(recipe.summary.reports == 1 ? "report" : "reports") from other Macs"
            } else {
                evidence = "No reports yet"
            }
            let fits = recipe.fits(hardware)
            if !fits, let target = recipe.target { evidence += "; built for \(target.summary.prefix(1).lowercased() + target.summary.dropFirst())" }
            let rankScore = totalWeight > 0 ? (prior * priorWeight + weightedScore) / (priorWeight + totalWeight) : nil
            return RankedRecipe(recipe: recipe, rating: totalWeight > 0 ? weightedScore / totalWeight : nil, evidence: evidence,
                                fitsThisMac: fits, rankScore: rankScore)
        }
        .sorted { a, b in
            if a.fitsThisMac != b.fitsThisMac { return a.fitsThisMac }
            return (a.rankScore ?? -1) > (b.rankScore ?? -1)
        }
    }
}

/// The screenshots on a game's page. Screenshots are stored with the recipe they were captured
/// with (`media/<slug>/<recipe-id>/<n>.jpg`), but a game's page shows them together: every
/// recipe's cover in ranking order first, then their second and third screenshots, up to
/// `maxPictures`. Each picture names the setup it was captured with, since it may not show how
/// another recipe looks.
public enum GameGallery {
    public static let maxPictures = 9

    public struct Picture: Equatable, Sendable {
        public var path: String
        public var recipe: IndexRecipe
    }

    /// `recipes` in the order they're ranked.
    public static func pictures(_ recipes: [IndexRecipe], limit: Int = maxPictures) -> [Picture] {
        let shots = recipes.map { recipe in (recipe.screenshots ?? []).map { Picture(path: $0, recipe: recipe) } }
        let rounds = shots.map(\.count).max() ?? 0
        return Array((0..<rounds).flatMap { round in shots.compactMap { round < $0.count ? $0[round] : nil } }.prefix(limit))
    }
}
