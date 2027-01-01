import SwiftUI

/// How the daily average turns into a level: the minutes each level allows,
/// where the user is, and how many fewer minutes a day the others would take.
/// Opened from the daily average on the Streak tab.
struct LevelSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    /// The average the level is judged on; `nil` while no streak is running.
    private var average: Double? { model.ratedAverageMinutes }
    private var level: StreakLevel { model.earnedStreakLevel }
    private var days: Int { min(model.streakDays, BreakRules.usageWindowDays) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ScreenTitle("Your level")
                    summary.padding(.top, 20)
                    levels.padding(.top, 40)
                    if average != nil { week.padding(.top, 40) }
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background(Theme.background.ignoresSafeArea())
            .pushedScreen("Your level")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundColor(Theme.foreground)
                }
            }
        }
        .foregroundColor(Theme.foreground)
        .tint(Theme.muted)
    }

    // MARK: - Where you are

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let average {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(text(average)).font(Theme.numeral(44))
                    Text("min a day")
                        .font(.system(size: 15))
                        .foregroundColor(Theme.muted)
                    Spacer(minLength: 4)
                    Text(level.name)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(level.tint)
                }
                .accessibilityElement(children: .combine)

                Text(advice(average))
                    .font(.system(size: 17))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                note(days == 1
                     ? "This is the time you have spent on your blocked apps today. As your streak goes on, it becomes the average of your last \(BreakRules.usageWindowDays) days."
                     : "This is the average time you spent on your blocked apps over the last \(days) days, including today.")

                if model.weekSpansBaselineChange {
                    note("You changed where you started during these days, so the earlier ones are converted to your new levels. That is why this can differ from your daily average.")
                }
                if model.isRelighting {
                    note("You are shown as \(model.streakLevel.name) for now because your last streak ended. You move up to \(level.name) in \(model.daysToRelight) day\(model.daysToRelight == 1 ? "" : "s").")
                }
            } else {
                note("Your level is based on the average time you spend on your blocked apps each day. You will see yours here once a streak is running.")
            }
        }
    }

    private func advice(_ average: Double) -> String {
        guard let next = level.next, let less = minutesLess(for: next, from: average) else {
            let most = level.ceiling(baseline: model.baselineMinutes) ?? 0
            return "You are at the highest level. Stay at \(most) min a day or less to keep it."
        }
        var line = "To reach \(next.name), spend \(less) fewer minute\(less == 1 ? "" : "s") a day."
        let length = model.settings.breakMinutes
        let breaks = Int((Double(less) / Double(max(1, length))).rounded(.up))
        if breaks <= model.settings.breaksPerDay {
            line += " You can do that by taking \(breaks) fewer \(length)-minute break\(breaks == 1 ? "" : "s") a day, or by ending breaks early."
        }
        return line
    }

    // MARK: - The levels

    private var levels: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel("Minutes a day for each level")
            RuledList {
                ForEach(StreakLevel.allCases.reversed(), id: \.rawValue) { row($0) }
            }
            note("These numbers depend on where you started: \(model.baselineBand.phrase).")
                .padding(.top, 12)
        }
    }

    private func row(_ rung: StreakLevel) -> some View {
        let isHere = average != nil && rung == level

        return HStack(spacing: 12) {
            StreakFlame(size: 17, lit: true, tint: rung.tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(rung.name)
                    .font(.system(size: 17, weight: isHere ? .semibold : .regular))
                Text(range(rung))
                    .font(.system(size: 14))
                    .foregroundColor(Theme.muted)
            }
            Spacer(minLength: 8)
            if isHere {
                Text("You are here")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(rung.tint)
            } else if rung > level, let average, let less = minutesLess(for: rung, from: average) {
                Text("\(less) min less a day")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.foreground)
            }
        }
        .ruledRow(padding: 12)
        .accessibilityElement(children: .combine)
    }

    private func range(_ rung: StreakLevel) -> String {
        let least = rung.floor(baseline: model.baselineMinutes)
        guard let most = rung.ceiling(baseline: model.baselineMinutes) else { return "More than \(least) min" }
        return least == 0 ? "\(most) min or less" : "\(least) to \(most) min"
    }

    /// Rounded up, so that spending that much less is always enough.
    private func minutesLess(for rung: StreakLevel, from average: Double) -> Int? {
        guard let most = rung.ceiling(baseline: model.baselineMinutes), average > Double(most) else { return nil }
        return Int((average - Double(most)).rounded(.up))
    }

    // MARK: - The days behind the average

    private var week: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel("Minutes you spent")
            RuledList {
                ForEach(model.dailyLevels(days: days).reversed(), id: \.key) { day in
                    HStack {
                        Text(Calendar.current.isDate(day.date, inSameDayAs: model.now)
                             ? "Today so far"
                             : day.date.formatted(.dateTime.weekday(.wide)))
                        Spacer(minLength: 8)
                        if let level = day.level {
                            Text(level.name).foregroundColor(level.tint)
                        }
                        Text("\(day.minutes ?? 0) min")
                            .foregroundColor(Theme.muted)
                            .frame(minWidth: 64, alignment: .trailing)
                    }
                    .font(.system(size: 15))
                    .ruledRow(padding: 12)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: - Pieces

    private func text(_ minutes: Double) -> String {
        let rounded = (minutes * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded))" : String(format: "%.1f", rounded)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14))
            .lineSpacing(3)
            .foregroundColor(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
