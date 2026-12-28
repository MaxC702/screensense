import Foundation

/// What a session and its notes are called, which depends on who is using the
/// app. Students get study sessions and a log; everyone else gets
/// focus periods and a journal. The timer and the rules behind it are the same.
///
/// In Shared because the block screen says what is running too.
struct SessionWording {
    let isStudent: Bool

    init(role: UserProfile.Role?) {
        isStudent = role?.isStudent ?? false
    }

    /// Read fresh from the App Group, for the extensions and the engine.
    static var current: SessionWording { SessionWording(role: BreakStore.loadProfile().role) }

    /// "Study session" / "Focus period".
    var sessionName: String { isStudent ? "Study session" : "Focus period" }
    /// For the middle of a sentence.
    var sessionNameLower: String { isStudent ? "study session" : "focus period" }
    /// The section heading on Home.
    var sectionLabel: String { isStudent ? "Study" : "Focus" }
    /// The title while one is running.
    var running: String { isStudent ? "Studying" : "Focusing" }
    var keepGoing: String { isStudent ? "Keep studying" : "Keep focusing" }
    var endEarly: String { isStudent ? "End session early" : "End focus period early" }

    /// The tab and the screen that lists the entries.
    var logName: String { isStudent ? "Log" : "Journal" }
    var tabName: String { isStudent ? "Log" : "Journal" }
    var tabSymbol: String { isStudent ? "book.closed" : "text.book.closed" }
    /// The block screen's icon while a session runs.
    var sessionSymbol: String { isStudent ? "book.fill" : "scope" }

    /// The question asked when a session ends.
    var entryQuestion: String { isStudent ? "What did you work on?" : "What did you get done?" }
    var entryPlaceholder: String {
        isStudent ? "Problem set 4, read chapter 6…" : "Finished the draft, cleared my inbox…"
    }
    var emptyLog: String {
        isStudent
            ? "Nothing logged yet. Once a day you'll be asked what you did instead of your blocked apps, and after a study session what you worked on."
            : "Nothing written yet. Once a day you'll be asked what you did instead of your blocked apps."
    }
}

extension UserProfile.Role {
    var isStudent: Bool { self == .school || self == .college }

    var title: String {
        switch self {
        case .school: return "In high school"
        case .college: return "In college or university"
        case .work: return "Working"
        case .other: return "Something else"
        }
    }

    /// What picking it changes, in a few words.
    var summary: String {
        isStudent ? "Study sessions and a log, by class" : "Focus periods and a journal"
    }
}
