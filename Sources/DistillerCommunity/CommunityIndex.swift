import Foundation
import DistillerCore

/// The shape of `index.json`, as written by `scripts/build_index.py` in distiller-recipes.
/// Schema 2 added each game's details (from `games/<slug>.yaml`), a summary across its
/// recipes, and `detail` (the path of `games/<slug>.json`). Schema 3 scores reports 0–100
/// (`rating`) with the players' stars, instead of medal tiers. Older files still decode
/// (without scores).
public struct CommunityIndex: Codable, Equatable, Sendable {
    public var schema: Int
    public var generatedAt: String
    public var repository: String
    public var games: [IndexGame]

    enum CodingKeys: String, CodingKey {
        case schema, repository, games
        case generatedAt = "generated_at"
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
    /// Repository-relative path, such as "recipes/example-dx11-game/d3dmetal.yaml".
    public var path: String
    public var graphics: String
    public var runnerFamily: String
    public var forkedFrom: String?
    public var summary: ReportSummary
    public var byHardware: [String: ReportSummary]
    /// Up to three screenshots from the recipe's community check, cover first, relative to
    /// the index: "media/<slug>/<recipe-id>/1.jpg".
    public var screenshots: [String]?
    public var cover: String? { screenshots?.first }

    enum CodingKeys: String, CodingKey {
        case id, name, path, graphics, summary, screenshots
        case runnerFamily = "runner_family"
        case forkedFrom = "forked_from"
        case byHardware = "by_hardware"
    }
}

/// What a recipe's (or game's) reports add up to: the average report score from 0 to 100
/// (`rating`; `ReportScore`), the players' average stars, how many reports and how many were
/// measured, and the median measured frame rate. Scores show from the first report.
public struct ReportSummary: Codable, Equatable, Sendable {
    public var reports: Int
    public var measuredReports: Int?
    public var rating: Double?
    public var stars: Double?
    public var medianFPS: Double?

    enum CodingKeys: String, CodingKey {
        case reports, rating, stars
        case measuredReports = "measured_reports"
        case medianFPS = "median_fps"
    }

    public init(reports: Int, measuredReports: Int? = nil, rating: Double? = nil, stars: Double? = nil, medianFPS: Double? = nil) {
        self.reports = reports
        self.measuredReports = measuredReports
        self.rating = rating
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
    public var id: String { recipe.id }
}

/// Ranks a game's recipes for one Mac. Reports from the exact hardware key count fully,
/// reports from the same chip family count half, and all others a quarter.
public enum RecipeRanker {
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
            let evidence: String
            if exact > 0 {
                evidence = "\(exact) \(exact == 1 ? "report" : "reports") from Macs like yours"
            } else if sameFamily > 0 {
                evidence = "\(sameFamily) \(sameFamily == 1 ? "report" : "reports") from other \(hardware.chipFamily) Macs"
            } else if recipe.summary.reports > 0 {
                evidence = "\(recipe.summary.reports) \(recipe.summary.reports == 1 ? "report" : "reports") from other Macs"
            } else {
                evidence = "No reports yet"
            }
            return RankedRecipe(recipe: recipe, rating: totalWeight > 0 ? weightedScore / totalWeight : nil, evidence: evidence)
        }
        .sorted { ($0.rating ?? -1) > ($1.rating ?? -1) }
    }
}
