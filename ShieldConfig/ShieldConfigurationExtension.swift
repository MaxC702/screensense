import ManagedSettings
import ManagedSettingsUI
import UIKit

/// Draws the screen the user actually hits when they open a blocked app.
///
/// The system renders this; we only describe it. Note what is *not* available:
/// there is no way to show the blocked app's name or icon, because all this
/// process receives is an opaque token.
class ShieldConfigurationExtension: ShieldConfigurationDataSource {

    override func configuration(shielding application: Application) -> ShieldConfiguration {
        Self.makeConfiguration()
    }

    override func configuration(
        shielding application: Application,
        in category: ActivityCategory
    ) -> ShieldConfiguration {
        Self.makeConfiguration()
    }

    override func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration {
        Self.makeConfiguration()
    }

    override func configuration(
        shielding webDomain: WebDomain,
        in category: ActivityCategory
    ) -> ShieldConfiguration {
        Self.makeConfiguration()
    }

    // MARK: - Presentation

    /// "a 5-minute break" but "an 8-minute break". Within the 1...30 range the
    /// only numbers that read with a leading vowel sound are 8, 11 and 18.
    private static func article(for minutes: Int) -> String {
        [8, 11, 18].contains(minutes) ? "an" : "a"
    }

    /// Out of breaks outranks cooling down: when both are true the cooldown is
    /// irrelevant, because nothing it is counting towards exists.
    ///
    /// The moon is only honest late on. "They come back at midnight" reads as a
    /// sleep cue at 22:00 and as a non sequitur at 14:00, so before 21:00 the
    /// spent budget gets a lock instead — same message, no implication that the
    /// user should be in bed.
    private static func symbol(studying: Bool, inBlock: Bool, coolingDown: Bool, hasBreaks: Bool, wording: SessionWording, now: Date = .now) -> String {
        if studying { return wording.sessionSymbol }
        if !hasBreaks {
            let hour = Calendar.current.component(.hour, from: now)
            return hour >= 21 ? "moon.zzz.fill" : "lock.fill"
        }
        if inBlock { return "calendar" }
        return coolingDown ? "hourglass" : "hand.raised.fill"
    }

    private static func makeConfiguration() -> ShieldConfiguration {
        // Read fresh: the count may have changed since the last time this
        // extension was spawned.
        let state = BreakStore.loadState()
        let settings = BreakStore.loadSettings()
        let wording = SessionWording.current
        let remaining = state.breaksRemaining(limit: settings.breaksPerDay)
        let minutes = BreakRules.clampMinutes(settings.breakMinutes)

        // A break can be unavailable for two different reasons, and saying which
        // one matters: "come back in 12 minutes" is actionable, "no breaks left"
        // is not.
        let studying = state.isStudying()
        // The shield is down during a break, so being asked to draw during one
        // means it is the redraw `ShieldAction` asks for as a break starts from
        // this screen. iOS keeps that drawing and shows it again when the break
        // ends, so it is drawn as the break will look then: cooling down, with
        // the whole cooldown still to wait.
        let onBreak = state.isOnBreak()
        let coolingDown = onBreak || state.isCoolingDown()
        let hasBreaks = remaining > 0
        // A block in the calendar, judged at the moment the screen will be seen.
        let calendar = BlockCalendar.load()
        let seenAt = onBreak ? (state.breakEndsAt ?? .now) : .now
        let period = calendar.period(at: seenAt)
        let canStart = hasBreaks && !coolingDown && !studying && period == nil

        // The title carries the same distinction as the button. "Not right now"
        // is a *wait* — it only makes sense while the cooldown is running, when
        // coming back shortly does work. Saying it to someone with a break in
        // hand is wrong (they can go right now), and saying it to someone out of
        // breaks is a false promise (nothing changes until midnight).
        let title: String
        let subtitle: String
        // Optional: with the budget spent there is nothing to offer, and a button
        // is a control. Leaving one there — even an inert one — invites a tap and
        // then refuses it. Only "Close" remains.
        let primaryLabel: String?

        // Spending the last break puts you in both states at once. Out-of-breaks
        // has to be tested first, or the cooldown branch wins and offers a "next
        // break" that will not exist until midnight.
        // A session outranks everything else: whatever the budget says, no break
        // can be taken until it ends. The end is given as a clock time rather
        // than "in N minutes", because this screen is drawn once and then shown
        // for as long as the system likes — a time stays true, a countdown does
        // not.
        //
        // It still gets a button, because iOS does not redraw this screen when
        // the session ends: an app left in the background comes back to the
        // "Studying" it was showing, well past the end time. A tap is the one
        // thing that reliably makes the system ask again. Before the end it is
        // refused and the screen is redrawn unchanged; after it, the tap starts
        // a break — which is what the label promises — or, with none left,
        // redraws as "Done for today".
        if let end = state.studyEndsAt, studying {
            let time = end.formatted(date: .omitted, time: .shortened)
            title = wording.running
            subtitle = "Session ends at \(time). Breaks are off until then."
            primaryLabel = hasBreaks && period == nil ? "Next break after \(time)" : "Session ends at \(time)"
        } else if !hasBreaks {
            title = "Done for today"
            subtitle = "No breaks left."
            primaryLabel = nil
        } else if let period {
            // Has a button for the same reason a session does: tapping it after
            // the block has ended starts a break.
            let cooledDown = onBreak
                ? seenAt.addingTimeInterval(TimeInterval(BreakRules.clampCooldownMinutes(settings.cooldownMinutes) * 60))
                : (state.cooldownUntil ?? seenAt)
            let next = calendar.firstFreeTime(from: max(period.end, cooledDown))
            title = "Not right now"
            subtitle = "\(period.name) until \(period.end.blockTimeText()). Breaks are off until then."
            primaryLabel = "Next break at \(next.blockTimeText())"
        } else if coolingDown {
            // A time rather than a wait: this screen is drawn once and cannot
            // tick, so "in 5 minutes" is only true when drawn, while the time
            // stays true however long the screen is up.
            let next = onBreak
                ? state.breakEndsAt.map {
                    $0.addingTimeInterval(TimeInterval(BreakRules.clampCooldownMinutes(settings.cooldownMinutes) * 60))
                }
                : state.cooldownUntil
            title = "Not right now"
            subtitle = "\(remaining) of \(settings.breaksPerDay) breaks left today."
            primaryLabel = next.map { "Next break at \(calendar.firstFreeTime(from: $0).blockTimeText())" }
                ?? "Next break soon"
        } else {
            title = "You blocked this"
            subtitle = "\(remaining) of \(settings.breaksPerDay) breaks left today."
            // Shorter if a block in the calendar is about to start.
            let full = seenAt.addingTimeInterval(TimeInterval(minutes * 60))
            let end = calendar.breakEnd(from: seenAt, minutes: minutes) ?? full
            primaryLabel = end < full
                ? "Take a break until \(end.blockTimeText())"
                : "Take \(Self.article(for: minutes)) \(minutes)-minute break"
        }

        // Recorded so Diagnostics can tell the two failure modes apart: a stale
        // count with no line here means the system never asked and is showing a
        // cached screen; a stale count *with* one means this process read the
        // wrong thing.
        //
        // Only the system log gets this line. This extension's sandbox lets it
        // read the App Group but not write to it, so it never reaches the file
        // Diagnostics reads — `log collect` from a Mac is the way to see it.
        BreakLog.record(
            "shield drawn: \(remaining) of \(settings.breaksPerDay) left, cooling down: \(coolingDown), studying: \(studying), in a block: \(period != nil), on break: \(onBreak)",
            source: "shield"
        )

        return ShieldConfiguration(
            backgroundBlurStyle: .systemUltraThinMaterialDark,
            // The app's `Theme` palette, which this target cannot import: the
            // page, paper-white ink, and the primary button drawn in that ink.
            backgroundColor: UIColor(red: 0.059, green: 0.059, blue: 0.055, alpha: 0.93),
            icon: UIImage(systemName: Self.symbol(studying: studying, inBlock: period != nil, coolingDown: coolingDown, hasBreaks: hasBreaks, wording: wording)),
            title: ShieldConfiguration.Label(
                text: title,
                color: Self.ink
            ),
            subtitle: ShieldConfiguration.Label(
                text: subtitle,
                color: UIColor(red: 0.608, green: 0.604, blue: 0.576, alpha: 1)
            ),
            primaryButtonLabel: primaryLabel.map {
                ShieldConfiguration.Label(
                    text: $0,
                    // Pure black, not the page's near-black: iOS 27 drew the
                    // near-black label as white on the paper-white fill.
                    color: canStart
                        ? .black
                        : Self.ink
                )
            },
            // The waiting button sits darker than the page, not lighter: a grey
            // label on a grey fill was too close in tone to read.
            primaryButtonBackgroundColor: primaryLabel == nil
                ? nil
                : (canStart
                   ? Self.ink
                   : UIColor(red: 0.020, green: 0.020, blue: 0.018, alpha: 1)),
            secondaryButtonLabel: ShieldConfiguration.Label(
                text: "Close",
                color: UIColor(red: 0.608, green: 0.604, blue: 0.576, alpha: 1)
            )
        )
    }

    private static let ink = UIColor(red: 0.925, green: 0.922, blue: 0.902, alpha: 1)
}
