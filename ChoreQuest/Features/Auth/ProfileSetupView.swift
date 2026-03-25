import SwiftUI

struct ProfileSetupView: View {
    let user: AuthenticatedUser
    @EnvironmentObject private var session: AppSessionViewModel
    @State private var displayName: String = ""

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            VStack(spacing: 8) {
                Text("Welcome!")
                    .font(.largeTitle.bold())
                Text("Let’s get to know you. What should we call you?")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

            TextField("First Name", text: $displayName)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Button {
                session.completeProfileSetup(displayName: displayName)
            } label: {
                Text("Continue")
                    .bold()
                    .frame(maxWidth: .infinity)
                    .padding()
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal)
            .disabled(displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Spacer()
        }
        .padding()
        .task {
            guard displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if let providerFirstName = providerFirstName(from: user) {
                displayName = providerFirstName
            }
        }
    }
}

private extension ProfileSetupView {
    func providerFirstName(from user: AuthenticatedUser) -> String? {
        guard let rawDisplayName = user.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawDisplayName.isEmpty else {
            return nil
        }

        let formatter = PersonNameComponentsFormatter()
        if let givenName = formatter.personNameComponents(from: rawDisplayName)?.givenName?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !givenName.isEmpty {
            return givenName
        }

        let firstToken = rawDisplayName
            .split(whereSeparator: \.isWhitespace)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (firstToken?.isEmpty == false) ? firstToken : nil
    }
}

#if DEBUG
#Preview("Profile Setup") {
    ProfileSetupView(user: AuthenticatedUser(id: "123", displayName: nil, email: "preview@example.com"))
        .environmentObject(
            AppSessionViewModel(
                familyViewModel: FamilyViewModel(),
                choresViewModel: ChoresViewModel(),
                rewardsViewModel: RewardsViewModel()
            )
        )
}
#endif
