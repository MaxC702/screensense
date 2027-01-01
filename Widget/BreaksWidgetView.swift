import SwiftUI
import WidgetKit

struct BreaksWidgetView: View {
    let entry: BreaksEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            CircularBreaks(entry: entry).widgetPage(Color.clear, padding: 0)
        case .accessoryRectangular:
            RectangularBreaks(entry: entry).widgetPage(Color.clear, padding: 0)
        case .accessoryInline:
            Text(entry.headline)
        case .systemMedium:
            MediumBreaks(entry: entry).widgetPage(Theme.background, padding: 16)
        default:
            SmallBreaks(entry: entry).widgetPage(Theme.background, padding: 16)
        }
    }
}

private extension View {
    /// iOS 17 adds the margins and wants the background declared separately, so
    /// that it can take it away in StandBy and on tinted Home Screens. iOS 16
    /// does neither.
    @ViewBuilder
    func widgetPage(_ background: Color, padding: CGFloat) -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(background, for: .widget)
        } else {
            self.padding(padding)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(background)
        }
    }
}

// MARK: - Words

extension BreaksEntry {
    /// The end of whatever is running or being waited for.
    var countdownEnd: Date? {
        switch status {
        case .onBreak(let end), .coolingDown(let end), .inSession(let end): return end
        case .ready, .usedUp, .inBlock, .blockingOff: return nil
        }
    }

    var breaksLeftText: String {
        switch breaksLeft {
        case 0: return "No breaks left"
        case 1: return "1 break left"
        default: return "\(breaksLeft) breaks left"
        }
    }

    /// The one-line version.
    var headline: String {
        switch status {
        case .blockingOff: return "Blocking is off"
        case .onBreak(let end): return "Break ends \(end.formatted(date: .omitted, time: .shortened))"
        case .inSession(let end): return "\(sessionName) ends \(end.formatted(date: .omitted, time: .shortened))"
        case .ready, .coolingDown, .inBlock, .usedUp: return breaksLeftText
        }
    }

    /// What comes next, under the headline. Nothing once the breaks are gone.
    var detail: Text? {
        switch status {
        case .ready: return Text("\(breakMinutes) min each")
        case .coolingDown: return Text("Next in ") + countdown
        case .inBlock(let end): return Text("Next at \(end.blockTimeText(now: date))")
        case .usedUp: return nil
        case .onBreak: return Text(breaksLeftText)
        case .inSession: return Text("No breaks until it ends")
        case .blockingOff: return Text("Turn it on in Settings")
        }
    }

    /// Ticks by itself, without a new entry every second.
    var countdown: Text {
        guard let end = countdownEnd, end > date else { return Text("0:00") }
        return Text(timerInterval: date...end, countsDown: true)
    }
}

// MARK: - Ring

/// The ring from Home: breaks left as a figure, or the clock while a break or a
/// session is running.
///
/// Regular weight, not the light one `Theme.numeral` uses: widgets draw the
/// light serif as plain SF.
private struct BreaksRing: View {
    let entry: BreaksEntry
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(Theme.hairline, lineWidth: 3)
            if entry.ringFraction > 0 {
                Circle()
                    .trim(from: 0, to: entry.ringFraction)
                    .stroke(Theme.foreground, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .widgetAccentable()
            }
            figure
        }
        .padding(2)
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var figure: some View {
        switch entry.status {
        case .onBreak, .inSession:
            entry.countdown
                .font(Theme.display(size * 0.25))
                .multilineTextAlignment(.center)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundColor(Theme.foreground)
                .padding(.horizontal, size * 0.1)
        case .blockingOff:
            Image(systemName: "lock.open")
                .font(.system(size: size * 0.26, weight: .light))
                .foregroundColor(Theme.muted)
        case .ready, .coolingDown, .inBlock, .usedUp:
            Text("\(entry.breaksLeft)")
                .font(Theme.display(size * 0.46))
                .foregroundColor(entry.status == .ready ? Theme.foreground : Theme.muted)
        }
    }
}

// MARK: - Home Screen

private struct SmallBreaks: View {
    let entry: BreaksEntry

    var body: some View {
        VStack(spacing: 10) {
            BreaksRing(entry: entry, size: 92)
            caption
                .font(.system(size: 13))
                .foregroundColor(Theme.muted)
                .multilineTextAlignment(.center)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var caption: Text? {
        switch entry.status {
        case .ready, .usedUp: return Text(entry.breaksLeft == 1 ? "break left" : "breaks left")
        case .coolingDown, .inBlock: return entry.detail
        case .onBreak: return Text("On a break")
        case .inSession: return Text(entry.sessionName)
        case .blockingOff: return Text("Blocking is off")
        }
    }
}

private struct MediumBreaks: View {
    let entry: BreaksEntry

    var body: some View {
        HStack(spacing: 20) {
            BreaksRing(entry: entry, size: 108)

            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(Theme.display(22))
                    .foregroundColor(Theme.foreground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                entry.detail
                    .font(.system(size: 14))
                    .foregroundColor(Theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.top, 4)

                Rectangle()
                    .fill(Theme.hairline)
                    .frame(height: 1)
                    .padding(.vertical, 12)

                streak
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The ring already has the clock in it, so this names what is running.
    private var title: String {
        switch entry.status {
        case .onBreak: return "On a break"
        case .inSession: return entry.sessionName
        case .ready, .coolingDown, .inBlock: return "\(entry.breaksLeft) of \(entry.breaksPerDay) breaks left"
        case .usedUp, .blockingOff: return entry.headline
        }
    }

    private var streak: some View {
        let lit = entry.streakDays > 0
        return HStack(spacing: 6) {
            Image(systemName: lit ? "flame.fill" : "flame")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(lit ? entry.level.tint : Theme.faint)
                .widgetAccentable()
            Text(lit ? "\(entry.streakDays) day\(entry.streakDays == 1 ? "" : "s")" : "No streak")
                .foregroundColor(lit ? Theme.foreground : Theme.muted)
            if lit {
                Text(entry.level.name).foregroundColor(entry.level.tint)
            }
        }
        .font(.system(size: 14))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

// MARK: - Lock Screen

private struct CircularBreaks: View {
    let entry: BreaksEntry

    var body: some View {
        Gauge(value: entry.ringFraction) {
            EmptyView()
        } currentValueLabel: {
            switch entry.status {
            case .onBreak, .inSession:
                entry.countdown.multilineTextAlignment(.center)
            case .blockingOff:
                Image(systemName: "lock.open")
            case .ready, .coolingDown, .inBlock, .usedUp:
                Text("\(entry.breaksLeft)")
            }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .widgetAccentable()
        .accessibilityLabel(entry.headline)
    }
}

private struct RectangularBreaks: View {
    let entry: BreaksEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(entry.headline)
                .font(.headline)
                .widgetAccentable()
            entry.detail
                .foregroundStyle(.secondary)
            if entry.streakDays > 0 {
                Label("\(entry.streakDays) day streak", systemImage: "flame.fill")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
