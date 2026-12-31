import Foundation

/// One note written after a session: the log for students, the
/// journal for everyone else. Same shape for both; `subject` (the class) is
/// only asked of students and is empty otherwise.
struct JournalEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    /// When the session ended, or when the entry was written if it was added
    /// by hand.
    var date: Date
    /// How long the session actually ran. 0 for an entry added by hand.
    var minutes: Int
    var subject: String = ""
    var text: String = ""
    var endedEarly = false
    /// `.daily` for an answer to the end-of-day question, `.instead` for one to
    /// the notification sent after the block screen. `nil` for every other entry, including ones written before this existed.
    var kind: Kind?

    enum Kind: String, Codable {
        case daily
        case instead
    }

    var isDaily: Bool { kind == .daily }

    var isEmpty: Bool {
        subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// A session that ended and has not been written up or skipped yet.
///
/// Written by whichever process ends the session — often the monitor
/// extension, with ScreenSense closed — so the app can ask about it the next
/// time it opens.
struct FinishedSession: Codable, Equatable, Identifiable {
    var startedAt: Date
    var endedAt: Date
    var endedEarly: Bool

    var id: Date { endedAt }
    var minutes: Int { max(0, Int((endedAt.timeIntervalSince(startedAt) / 60).rounded())) }
}

/// The entries live in their own file in the App Group, written only by the
/// app. The unanswered session gets a separate file, because the extensions
/// write that one and should never be able to clobber the entries.
///
/// The App Group container is part of the phone's backup, so the entries
/// survive an app update and come back with a restored phone. Deleting the app
/// deletes them, which is what the export on the journal screen is for.
enum JournalStore {
    private static let entriesFile = "journal.v1.json"
    private static let pendingFile = "finished-session.v1.json"

    static func loadEntries() -> [JournalEntry] {
        guard let url = url(entriesFile),
              let data = try? Data(contentsOf: url),
              let entries = try? decoder.decode([JournalEntry].self, from: data)
        else { return [] }
        return entries.sorted { $0.date > $1.date }
    }

    static func saveEntries(_ entries: [JournalEntry]) {
        guard let url = url(entriesFile), let data = try? encoder.encode(entries) else { return }
        // Keep the last good copy beside it. If a write is ever cut short or a
        // later build fails to decode the file, the entries are not gone.
        if let old = try? Data(contentsOf: url), !old.isEmpty,
           let backup = self.url(entriesFile + ".bak") {
            try? old.write(to: backup, options: .atomic)
        }
        try? data.write(to: url, options: .atomic)
    }

    static func loadPending() -> FinishedSession? {
        guard let url = url(pendingFile), let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(FinishedSession.self, from: data)
    }

    /// Ignores sessions under a minute: there is nothing to write about, and a
    /// prompt for one would only be in the way.
    static func recordFinished(_ session: FinishedSession) {
        guard session.minutes >= 1,
              let url = url(pendingFile),
              let data = try? encoder.encode(session) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func clearPending() {
        guard let url = url(pendingFile) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func url(_ file: String) -> URL? {
        BreakStore.containerURL?.appendingPathComponent(file, isDirectory: false)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
