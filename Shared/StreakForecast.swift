import Foundation

/// What it would take to reach the next level.
///
/// This follows from how the level is worked out: the average of unblocked
/// minutes over the days of the current run, up to a week, today included. One
/// fewer break of `m` minutes every day lowers it by `m`.
enum StreakForecast {
    struct Reading {
        /// The rated average, in minutes a day.
        let average: Double
        /// Days the average is over.
        let days: Int
        let baseline: Int
        let penalty: Int

        /// The level on show, with any penalty for a lost run taken off.
        func level(atAverage minutes: Double) -> StreakLevel {
            StreakLevel.level(forDailyMinutes: minutes, baseline: baseline).lowered(by: penalty)
        }

        var level: StreakLevel { level(atAverage: average) }
    }

    /// `nil` when no run is going, since then there is no level to move.
    static func reading(state: BreakState, settings: BreakSettings, now: Date = .now) -> Reading? {
        let baseline = settings.effectiveBaselineMinutes
        guard let average = state.ratedAverageMinutes(currentBaseline: baseline, now: now) else { return nil }
        let days = min(state.streakDays(now: now), BreakRules.usageWindowDays)
        guard days > 0 else { return nil }
        return Reading(average: average, days: days, baseline: baseline, penalty: state.activeLevelPenalty(now: now))
    }

    /// How many fewer breaks a day would reach the next level up, and that
    /// level. `nil` at the top, or when even no breaks at all would not be
    /// enough, since then a number of breaks is not the useful answer.
    static func fewerBreaksForNextLevel(
        state: BreakState,
        settings: BreakSettings,
        now: Date = .now
    ) -> (breaks: Int, level: StreakLevel)? {
        guard let reading = reading(state: state, settings: settings, now: now),
              let next = reading.level.next
        else { return nil }
        // The penalty comes off whatever the minutes earn, so the target is the
        // rung that would show as `next` once it is taken off.
        guard let target = StreakLevel(rawValue: next.rawValue + reading.penalty),
              let ceiling = target.ceiling(baseline: reading.baseline)
        else { return nil }
        let over = reading.average - Double(ceiling)
        guard over > 0, settings.breakMinutes > 0 else { return nil }
        let breaks = Int((over / Double(settings.breakMinutes)).rounded(.up))
        guard breaks <= settings.breaksPerDay else { return nil }
        return (breaks, next)
    }
}
