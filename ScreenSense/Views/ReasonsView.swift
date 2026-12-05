import SwiftUI

/// The answers to "why did you get ScreenSense", editable after onboarding,
/// because the reasons someone has in week one are not always the ones they
/// have in month three.
struct ReasonsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ScreenTitle("Your reasons")
                Text("Pick any. The block screen shows them back to you.")
                    .font(.system(size: 15))
                    .lineSpacing(3)
                    .foregroundColor(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, -12)
                    .padding(.bottom, 24)
                ReasonList()
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 48)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background.ignoresSafeArea())
        .pushedScreen("Your reasons")
    }
}

extension UserProfile {
    /// The reasons in a few words for a settings row: the first two, then a
    /// count of the rest.
    var reasonsSummary: String {
        let titles = reasons.map { reason in
            reason == .other ? (typedReason ?? reason.title) : reason.title
        }
        switch titles.count {
        case 0: return "None picked"
        case 1, 2: return titles.joined(separator: ", ")
        default: return titles.prefix(2).joined(separator: ", ") + " and \(titles.count - 2) more"
        }
    }
}

/// "Which sounds most like you?" from onboarding, changeable later. Students
/// get study sessions and a log; everyone else gets focus periods and
/// a journal. Entries already written are kept either way.
struct RoleView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ScreenTitle("What you do")
                Text("This decides what your sessions are called and what you write after them. Entries you already wrote are kept.")
                    .font(.system(size: 15))
                    .lineSpacing(3)
                    .foregroundColor(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, -12)
                    .padding(.bottom, 24)
                VStack(spacing: 0) {
                    Rule()
                    ForEach(UserProfile.Role.allCases) { role in
                        OptionRow(
                            title: role.title,
                            subtitle: role.summary,
                            selected: model.profile.role == role,
                            shape: .circle,
                            height: 72
                        ) { model.updateProfile { $0.role = role } }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 48)
        }
        .background(Theme.background.ignoresSafeArea())
        .pushedScreen("What you do")
    }
}
