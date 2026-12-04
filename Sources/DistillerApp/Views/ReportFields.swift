import SwiftUI
import DistillerCommunity
import DistillerCore

/// The player's part of a report: their rating (0–5 stars), whether the game crashed, which
/// recorded session (Record Performance) to include, and notes. Shared by Report How It Ran…
/// and the Submit window.
struct ReportFields: View {
    @Environment(AppModel.self) private var model
    let game: Game
    @Binding var stars: Int
    @Binding var crashed: Bool
    @Binding var recordingID: String?
    @Binding var notes: String

    private var recordings: [PerformanceRecord] {
        (model.engine?.performanceRecords(for: game.id) ?? []).filter(ReportDraft.isMeasured)
            .sorted { $0.recordedAt > $1.recordedAt }
    }

    var body: some View {
        LabeledContent("Your rating") {
            StarRatingPicker(stars: $stars)
        }
        Toggle("It crashed or had to be quit", isOn: $crashed)
        Picker("Measured session", selection: $recordingID) {
            Text("None (not measured)").tag(String?.none)
            ForEach(recordings) { record in
                Text("\(record.recordedAt.formatted(date: .abbreviated, time: .shortened)): \(Int(record.summary.fpsAverage.rounded())) FPS average, \(Int((record.summary.seconds / 60).rounded())) min")
                    .tag(Optional(record.id))
            }
        }
        if recordings.isEmpty {
            Text("No recorded session yet: choose Record Performance… for \(game.title) and record two minutes or more of play to include measured frame rates. Games drawing with OpenGL can't be measured yet.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        TextField("Notes for other players (optional)", text: $notes, axis: .vertical)
            .lineLimit(2...5)
    }

    /// The most recent measured session, chosen by default.
    static func latestRecordingID(for game: Game, engine: DistillerEngine?) -> String? {
        (engine?.performanceRecords(for: game.id) ?? []).filter(ReportDraft.isMeasured).max { $0.recordedAt < $1.recordedAt }?.id
    }
}

/// Zero to five stars, between "Unplayable" and "Excellent": click a star to rate; click the only
/// lit star again, or "Unplayable", for 0 (no stars lit).
struct StarRatingPicker: View {
    @Binding var stars: Int

    var body: some View {
        HStack(spacing: 6) {
            Button("Unplayable") { stars = 0 }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(stars == 0 ? Color.primary : Color.secondary)
                .help("0 stars")
            HStack(spacing: 4) {
                ForEach(1...5, id: \.self) { value in
                    Button {
                        stars = (value == 1 && stars == 1) ? 0 : value
                    } label: {
                        Image(systemName: value <= stars ? "star.fill" : "star")
                            .foregroundStyle(value <= stars ? Color.yellow : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("\(value) star\(value == 1 ? "" : "s")")
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Rating")
            .accessibilityValue("\(stars) of 5 stars")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: stars = min(stars + 1, 5)
                case .decrement: stars = max(stars - 1, 0)
                @unknown default: break
                }
            }
            Text("Excellent").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A recipe's score (0–100) and stars, or "Not rated", for lists and pages.
struct ScoreBadge: View {
    let summary: ReportSummary?

    var body: some View {
        if let rating = summary?.rating, let reports = summary?.reports, reports > 0 {
            HStack(spacing: 4) {
                Text("\(Int(rating.rounded()))").font(.callout.weight(.semibold)).monospacedDigit()
                if let stars = summary?.stars {
                    Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                    Text(stars.formatted(.number.precision(.fractionLength(1)))).font(.caption).monospacedDigit()
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color(nsColor: Self.color(for: rating)).opacity(0.2), in: Capsule())
            .help("Score \(Int(rating.rounded())) of 100 from \(reports) report\(reports == 1 ? "" : "s")"
                  + ((summary?.measuredReports ?? 0) < reports ? " (\(summary?.measuredReports ?? 0) measured)" : ""))
        } else {
            Text("Not rated").font(.caption).foregroundStyle(.secondary)
        }
    }

    static func color(for rating: Double) -> NSColor {
        rating >= 75 ? .systemGreen : rating >= 50 ? .systemYellow : .systemOrange
    }
}
