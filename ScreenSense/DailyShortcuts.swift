import Foundation

/// An activity that can be added to the end-of-day answer with one tap.
struct DailyShortcut: Identifiable, Equatable {
    /// The id of the matching choice on onboarding's "extra hour" page.
    /// "exercise" covers both the gym and a run.
    let activity: String
    /// On the button.
    let title: String
    /// What is written into the answer, as it reads at the start of a sentence.
    let phrase: String
    /// Typed by the user, so written into the answer exactly as they typed it.
    var isOwn = false

    var id: String { phrase }

    /// In the order they are offered when nothing else decides it.
    static let all = [
        DailyShortcut(activity: "exercise", title: "Gym", phrase: "Went to the gym"),
        DailyShortcut(activity: "exercise", title: "Run", phrase: "Went for a run"),
        DailyShortcut(activity: "read", title: "Reading", phrase: "Read"),
        DailyShortcut(activity: "study", title: "Studying", phrase: "Studied"),
        DailyShortcut(activity: "friends", title: "Friends", phrase: "Saw friends"),
        DailyShortcut(activity: "outside", title: "Outside", phrase: "Spent time outside"),
        DailyShortcut(activity: "make", title: "Making something", phrase: "Made something"),
        DailyShortcut(activity: "sleep", title: "Sleep", phrase: "Got more sleep"),
    ]

    /// The same activity written as its title: "Reading", not "Read". For a
    /// question about now, where "Went to the gym" has not happened yet.
    var asTitle: DailyShortcut {
        DailyShortcut(activity: activity, title: title, phrase: title, isOwn: true)
    }

    static let titleLimit = 30

    /// The shortcut with this title: one of the above, or one of the user's own.
    static func named(_ title: String) -> DailyShortcut {
        all.first { $0.matches(title) }
            ?? DailyShortcut(activity: "", title: title, phrase: title, isOwn: true)
    }

    /// What the user typed, made into a shortcut; `nil` if nothing is left of it.
    ///
    /// Punctuation comes out, because it is what tells one activity in the
    /// answer from the next, and a second tap has to find this one again.
    static func typed(_ text: String) -> DailyShortcut? {
        let words = text.split { $0.isWhitespace || isSeparator($0) }.joined(separator: " ")
        let title = words.prefix(titleLimit).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : named(title)
    }

    private func matches(_ text: String) -> Bool {
        title.caseInsensitiveCompare(text) == .orderedSame
            || phrase.caseInsensitiveCompare(text) == .orderedSame
    }

    /// The ones to offer: most used in past answers first, then those picked in
    /// onboarding, then the rest of the list in order.
    static func suggested(activities: [String], pastAnswers: [String], limit: Int = 3) -> [DailyShortcut] {
        let ranked = all.enumerated().map { index, shortcut in
            (
                shortcut: shortcut,
                uses: pastAnswers.filter { shortcut.isIn($0) || shortcut.asTitle.isIn($0) }.count,
                picked: activities.contains(shortcut.activity),
                index: index
            )
        }
        .sorted { a, b in
            if a.uses != b.uses { return a.uses > b.uses }
            if a.picked != b.picked { return a.picked }
            return a.index < b.index
        }
        return ranked.prefix(limit).map(\.shortcut)
    }

    // MARK: - Editing the answer

    func isIn(_ answer: String) -> Bool { range(in: answer) != nil }

    /// Adds the phrase to the end of the answer, or takes it out if it is
    /// already there. Everything else that was written stays as it is.
    func toggled(in answer: String) -> String {
        if let range = range(in: answer) { return removing(range, from: answer) }

        let written = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = written.last else { return phrase }
        // On a new line, leave the line break the user typed.
        if answer.last(where: { $0 != " " })?.isNewline == true { return answer + phrase }
        if ".!?".contains(last) { return written + " " + phrase }
        let continued = isOwn ? phrase : phrase.prefix(1).lowercased() + phrase.dropFirst()
        return written + (last == "," ? " " : ", ") + continued
    }

    private static func isSeparator(_ character: Character) -> Bool {
        character.isNewline || ",.!?".contains(character)
    }

    /// Where the phrase stands on its own between punctuation. "Read" does not
    /// match "Read a book", which is the user's own wording.
    private func range(in answer: String) -> Range<String.Index>? {
        answer.split(whereSeparator: Self.isSeparator).lazy
            .compactMap { part -> Range<String.Index>? in
                guard let first = part.firstIndex(where: { !$0.isWhitespace }),
                      let last = part.lastIndex(where: { !$0.isWhitespace })
                else { return nil }
                let range = first..<part.index(after: last)
                return answer[range].caseInsensitiveCompare(phrase) == .orderedSame ? range : nil
            }
            .first
    }

    private func removing(_ range: Range<String.Index>, from answer: String) -> String {
        func isGap(_ character: Character) -> Bool {
            character.isWhitespace || Self.isSeparator(character)
        }
        let before = answer[..<range.lowerBound]
        let after = answer[range.upperBound...]

        // What follows, if it now starts a sentence.
        let rest = after.drop(while: isGap)
        let sentence = rest.prefix(1).uppercased() + rest.dropFirst()

        guard let kept = before.lastIndex(where: { !isGap($0) }) else { return sentence }
        let written = before[...kept]
        let ending = before[before.index(after: kept)...].prefix(while: { ".!?".contains($0) })
        // After a comma or line break: drop it along with the phrase.
        if ending.isEmpty { return String(written) + after }
        // After a full sentence: keep its punctuation.
        return String(written) + ending + (sentence.isEmpty ? "" : " " + sentence)
    }
}
