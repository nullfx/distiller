import Foundation
import Yams
import DistillerCore

/// A report of how a recipe ran on this Mac, in the format of the recipes repository's
/// `schema/report.schema.json` (schema 3): the player's rating (0–5 stars), whether the game
/// crashed, and, when they recorded the session (`PerformanceRecord`), its measured frame
/// rates. Sent as an issue (`RecipeSubmitter.fileReport`) or with a recipe's pull request.
public struct ReportDraft: Equatable, Sendable {
    public var stars: Int
    public var crashed: Bool
    /// A recorded session to include; only one measured frame by frame (not an OpenGL
    /// estimate) for at least two minutes counts as measured (`isMeasured`).
    public var recording: PerformanceRecord?
    public var notes: String
    public var wineVersion: String?
    public var graphicsVersion: String?
    /// The published recipe's revision the report is about (`IndexRecipe.revision`); nil when
    /// it comes with the recipe itself, in the same pull request.
    public var revision: String?

    public init(stars: Int, crashed: Bool = false, recording: PerformanceRecord? = nil, notes: String = "",
                wineVersion: String? = nil, graphicsVersion: String? = nil, revision: String? = nil) {
        self.stars = stars
        self.crashed = crashed
        self.recording = recording
        self.notes = notes
        self.wineVersion = wineVersion
        self.graphicsVersion = graphicsVersion
        self.revision = revision
    }

    public static let minimumMeasuredSeconds = 120.0

    /// Whether `record` can make a report measured: timed frame by frame, two minutes or more.
    public static func isMeasured(_ record: PerformanceRecord) -> Bool {
        record.summary.approximate != true && record.summary.seconds >= minimumMeasuredSeconds
    }

    public var measured: PerformanceSummary? {
        recording.flatMap { Self.isMeasured($0) ? $0.summary : nil }
    }

    /// The report's score, as the catalogue will show it.
    public var score: Double { ReportScore.score(stars: stars, crashed: crashed, measured: measured) }
}

/// A report's 0–100 score, the same as the recipes repository's `scripts/scoring.py`:
/// performance 60 (40 × average FPS up to 60 / 60 + 20 × 1% low up to 45 / 45), smoothness 20
/// (share of frames at 30 FPS or faster), stability 10 (unless it crashed), rating 10 (2 per
/// star, 0 to 5 stars). Unmeasured: stability and rating only, scaled to 100.
public enum ReportScore {
    public static func score(stars: Int, crashed: Bool, measured: PerformanceSummary?) -> Double {
        let stability = crashed ? 0.0 : 10.0
        let rating = 2.0 * Double(min(max(stars, 0), 5))
        guard let measured else { return round1((stability + rating) * 5) }
        let performance = 40 * min(measured.fpsAverage, 60) / 60 + 20 * min(measured.fps1PercentLow, 45) / 45
        let smooth = min(100, measured.histogram.prefix(6).reduce(0, +))
        return round1(performance + 20 * smooth / 100 + stability + rating)
    }

    static func round1(_ value: Double) -> Double { (value * 10).rounded() / 10 }
}

/// YAML for the recipes repository, written in a set order with numbers as plain decimals
/// (Yams writes some doubles with exponents, which YAML 1.1 readers can take as text) and
/// strings quoted whenever they'd otherwise read as something else ("27.1").
indirect enum ReportYAML {
    case map([(String, ReportYAML)])
    case list([ReportYAML])
    case string(String)
    case int(Int)
    case number(Double)
    case bool(Bool)

    var node: Node {
        switch self {
        case .map(let pairs):
            return Node.mapping(Node.Mapping(pairs.map { (Node($0.0), $0.1.node) }))
        case .list(let items):
            return Node.sequence(Node.Sequence(items.map(\.node), Tag(.seq), .block))
        case .string(let text):
            return Node(text, Tag(.str), Self.readsAsText(text) ? .any : .singleQuoted)
        case .int(let value):
            return Node(String(value), Tag(.int), .plain)
        case .number(let value):
            let rounded = (value * 100).rounded() / 100
            if rounded == rounded.rounded(), abs(rounded) < 1e15 { return ReportYAML.int(Int(rounded)).node }
            return Node(String(format: "%.2f", rounded).replacingOccurrences(of: #"0$"#, with: "", options: .regularExpression),
                        Tag(.float), .plain)
        case .bool(let value):
            return Node(value ? "true" : "false", Tag(.bool), .plain)
        }
    }

    func text() throws -> String { try Yams.serialize(node: node) }

    /// Whether `text`, written plainly, reads back as text in YAML 1.1 (PyYAML): not a number,
    /// date, true/false word or null.
    static func readsAsText(_ text: String) -> Bool {
        if text.isEmpty || text != text.trimmingCharacters(in: .whitespaces) { return false }
        let implicit = [
            #"^[-+]?[0-9][0-9_]*(\.[0-9_]*)?([eE][-+]?[0-9]+)?$"#, #"^[-+]?\.[0-9]+$"#, #"^0[xXoObB][0-9a-fA-F_]+$"#,
            #"^[-+]?\.(inf|Inf|INF)$"#, #"^\.(nan|NaN|NAN)$"#, #"^[0-9]+(:[0-5]?[0-9])+(\.[0-9_]*)?$"#,
            #"^[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}"#,
            #"^(y|Y|yes|Yes|YES|n|N|no|No|NO|true|True|TRUE|false|False|FALSE|on|On|ON|off|Off|OFF|~|null|Null|NULL)$"#,
        ]
        return !implicit.contains { text.range(of: $0, options: .regularExpression) != nil }
    }
}

extension SubmissionPlan {
    /// The report file, as YAML the recipes repository reads with PyYAML, in the schema's order.
    public static func reportYAML(_ report: ReportDraft, recipe: Recipe, hardware: HardwareProfile, date: Date) throws -> String {
        try reportValue(report, gameSlug: recipe.game.slug, recipeID: recipe.id, hardware: hardware, date: date).text()
    }

    static func reportValue(_ report: ReportDraft, gameSlug: String, recipeID: String, hardware: HardwareProfile, date: Date) -> ReportYAML {
        var hardwareFields: [(String, ReportYAML)] = [
            ("chip", .string(String(hardware.chip.prefix(60)))), ("chip_family", .string(hardware.chipFamily)),
            ("chip_tier", .string(hardware.chipTier)),
        ]
        if let cores = hardware.gpuCores { hardwareFields.append(("gpu_cores", .int(cores))) }
        hardwareFields += [("memory_gb", .int(hardware.memoryGB)), ("macos", .string(hardware.macOS)), ("rosetta", .bool(hardware.rosetta))]

        var object: [(String, ReportYAML)] = [
            ("schema", .int(3)), ("game", .string(gameSlug)), ("recipe", .string(recipeID)),
            ("stars", .int(min(max(report.stars, 0), 5))), ("crashed", .bool(report.crashed)), ("hardware", .map(hardwareFields)),
        ]
        if let revision = report.revision { object.insert(("revision", .string(revision)), at: 3) }
        // A recording says what it actually ran with; the game's current setup may differ.
        var components: [(String, ReportYAML)] = []
        if let wine = report.recording?.wine ?? report.wineVersion { components.append(("wine", .string(String(wine.prefix(80))))) }
        if let graphics = report.recording?.graphics ?? report.graphicsVersion { components.append(("graphics", .string(String(graphics.prefix(80))))) }
        if !components.isEmpty { object.append(("components", .map(components))) }

        if let record = report.recording {
            var settings: [(String, ReportYAML)] = []
            if let detail = record.settings.detail { settings.append(("detail", .string(detail.rawValue))) }
            if let limit = record.settings.frameLimit { settings.append(("frame_limit", .string(limit.rawValue))) }
            if let cap = record.settings.capFPS { settings.append(("cap_fps", .int(cap))) }
            if let window = record.display?.window, PlaySettings.isResolution(window) { settings.append(("window", .string(window))) }
            if let render = record.settings.renderResolution, PlaySettings.isResolution(render) { settings.append(("render", .string(render))) }
            if let upscaling = record.settings.upscaling { settings.append(("upscaling", .string(upscaling.rawValue))) }
            if let hz = record.display?.refreshHz { settings.append(("refresh_hz", .int(hz))) }
            if !settings.isEmpty { object.append(("settings", .map(settings))) }
        }
        if let summary = report.measured {
            var measured: [(String, ReportYAML)] = [
                ("seconds", .number(summary.seconds)), ("fps_avg", .number(summary.fpsAverage)),
                ("fps_1pct_low", .number(summary.fps1PercentLow)), ("fps_01pct_low", .number(summary.fps01PercentLow)),
                ("frame_ms_p50", .number(summary.frameMsMedian)), ("frame_ms_p95", .number(summary.frameMsP95)),
            ]
            if let gpu = summary.gpuMsMedian { measured.append(("gpu_ms_p50", .number(gpu))) }
            measured.append(("histogram", .list(summary.histogram.map(ReportYAML.number))))
            measured.append(("timeline_fps", .list(summary.timelineFPS.prefix(240).map(ReportYAML.number))))
            object.append(("measured", .map(measured)))
        }
        object.append(("date", .string(dayStamp(date))))
        let notes = report.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { object.append(("notes", .string(String(notes.prefix(2000))))) }
        return .map(object)
    }
}

public struct GitHubIssue: Decodable, Equatable, Sendable {
    public var number: Int
    public var htmlURL: String
    enum CodingKeys: String, CodingKey {
        case number
        case htmlURL = "html_url"
    }
}

extension GitHubAPI {
    public func createIssue(_ fullName: String, title: String, body: String) async throws -> GitHubIssue {
        try await call("POST", "/repos/\(fullName)/issues", body: ["title": title, "body": body])
    }
}

extension RecipeSubmitter {
    /// The issue Distiller files for a report: a short summary, then the report as a YAML
    /// block, which the repository's workflow turns into a report file once a maintainer
    /// labels the issue.
    public static func reportIssue(_ report: ReportDraft, gameSlug: String, recipeID: String, gameTitle: String,
                                   hardware: HardwareProfile, date: Date = Date()) throws -> (title: String, body: String) {
        let yaml = try SubmissionPlan.reportValue(report, gameSlug: gameSlug, recipeID: recipeID, hardware: hardware, date: date).text()
        var summary = ["**\(gameTitle)** (`\(gameSlug)/\(recipeID)`) on \(hardware.summary): \(report.stars) of 5 stars"
                       + (report.crashed ? ", crashed" : "") + ", scoring \(Int(report.score.rounded())) of 100."]
        if let measured = report.measured {
            summary.append("Measured for \(Int((measured.seconds / 60).rounded())) min: \(Int(measured.fpsAverage.rounded())) FPS average, \(Int(measured.fps1PercentLow.rounded())) FPS 1% low.")
        } else {
            summary.append("Not measured.")
        }
        let body = summary.joined(separator: " ") + "\n\nFiled by Distiller.\n\n```yaml\n" + yaml + "```\n"
        return ("Report: \(gameSlug)/\(recipeID) on \(hardware.hardwareKey)", body)
    }

    /// Files a report as an issue on the community repository, with the player's GitHub sign-in.
    public func fileReport(_ report: ReportDraft, gameSlug: String, recipeID: String, gameTitle: String,
                           hardware: HardwareProfile) async throws -> URL {
        let issue = try Self.reportIssue(report, gameSlug: gameSlug, recipeID: recipeID, gameTitle: gameTitle, hardware: hardware)
        let created = try await api.createIssue(repository.fullName, title: issue.title, body: issue.body)
        guard let url = URL(string: created.htmlURL) else { throw GitHubError.invalidResponse("GitHub returned no address for the issue.") }
        return url
    }
}
