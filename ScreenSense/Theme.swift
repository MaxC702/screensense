import SwiftUI

/// Small palette so the app and the shield extension read as the same product.
///
/// A study desk rather than a dashboard: warm graphite, paper-white ink, and one
/// ember colour kept back for the streak. Nothing on a screen is coloured unless
/// it is the streak or it is telling you blocking is on, so the colour that is
/// there gets read.
enum Theme {
    static let background = Color(red: 0.059, green: 0.059, blue: 0.055)
    /// A step up from the background, for the disabled button and anything else
    /// that has to sit on the page without being part of it.
    static let surface = Color(red: 0.094, green: 0.094, blue: 0.086)
    /// The secondary button's fill — visible against the page, quieter than ink.
    static let raised = Color(red: 0.133, green: 0.133, blue: 0.122)
    static let hairline = Color(red: 0.165, green: 0.165, blue: 0.153)
    static let foreground = Color(red: 0.925, green: 0.922, blue: 0.902)
    static let muted = Color(red: 0.608, green: 0.604, blue: 0.576)
    static let faint = Color(red: 0.400, green: 0.396, blue: 0.373)
    /// The streak's own colour, and the only warm thing in the palette, so it is
    /// a different currency from everything else on screen at a glance. Doubles
    /// as the Flame rung of `StreakLevel`.
    static let streak = Color(red: 0.910, green: 0.573, blue: 0.353)
    /// Blocking is on. Green so it means what a status light means, and muted so
    /// it does not compete with the streak for being the colour on the screen.
    static let ok = Color(red: 0.561, green: 0.749, blue: 0.541)

    /// Display face for the wordmark, headings and big numerals.
    ///
    /// New York, the serif that ships with iOS, so this bundles no font files and
    /// needs no licence. Headings and figures set in it read as a page someone
    /// wrote rather than as a control panel — which is the entire reason for it,
    /// since SF is what every other app on the phone already looks like. Body
    /// text, values and captions stay on SF Pro, where legibility at small sizes
    /// matters more than character.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    /// The big figures — breaks left, a countdown, the streak. Light and
    /// fixed-width, so a ticking clock does not shuffle sideways every second.
    static func numeral(_ size: CGFloat) -> Font {
        .system(size: size, weight: .light, design: .serif).monospacedDigit()
    }
}

/// The ladder's tints, kept out of `StreakLevel` itself because that type is
/// compiled into every target and `Theme` only into the app and the widget.
///
/// They run the way a fire actually heats — dull red, amber, gold, white, blue —
/// so climbing the ladder looks like climbing it, and the flame in the header
/// says how hard a streak is before its name is read anywhere.
extension StreakLevel {
    var tint: Color {
        switch self {
        case .ember: return Color(red: 0.851, green: 0.384, blue: 0.290)
        case .flame: return Theme.streak
        case .blaze: return Color(red: 0.929, green: 0.761, blue: 0.369)
        case .whiteHeat: return Color(red: 0.961, green: 0.937, blue: 0.867)
        case .blueFlame: return Color(red: 0.459, green: 0.792, blue: 0.918)
        }
    }
}
