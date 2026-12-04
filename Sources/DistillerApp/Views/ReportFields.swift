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

/// Zero to five stars, between "Unplayable" (0) and "Excellent" (5). Both ends are buttons, with
/// their number beneath, so it's clear 0 is a choice: "Unplayable" clears every star,
/// "Excellent" lights all five. Clicking a star rates; clicking the only lit star again goes
/// back to 0.
struct StarRatingPicker: View {
    @Binding var stars: Int

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            end("Unplayable", value: 0)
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
            end("Excellent", value: 5)
        }
    }

    /// An end of the scale: its word with its number centred beneath, choosing that rating.
    private func end(_ title: String, value: Int) -> some View {
        Button {
            stars = value
        } label: {
            VStack(spacing: 0) {
                Text(title).font(.caption)
                Text("\(value)").font(.caption2).monospacedDigit()
            }
            .foregroundStyle(stars == value ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(value == 0 ? "0 stars: clears every star" : "5 stars")
        .accessibilityLabel("\(title), \(value) stars")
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
