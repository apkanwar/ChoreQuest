import SwiftUI

struct AuthenticationView: View {
    @EnvironmentObject private var session: AppSessionViewModel
    @State private var email = ""
    @State private var password = ""
    @State private var authMode: EmailAuthMode = .signIn
    @FocusState private var focusedField: Field?

    private enum Field {
        case email
        case password
    }

    private enum EmailAuthMode {
        case signIn
        case signUp

        var title: String {
            switch self {
            case .signIn: return "Log In with Email"
            case .signUp: return "Create Account"
            }
        }

        var togglePrompt: String {
            switch self {
            case .signIn: return "Need an account?"
            case .signUp: return "Already have an account?"
            }
        }

        var toggleActionTitle: String {
            switch self {
            case .signIn: return "Sign Up"
            case .signUp: return "Log In"
            }
        }
    }

    private var isEmailActionDisabled: Bool {
        session.isProcessing ||
        email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 32) {
            Spacer()
            VStack(spacing: 12) {
                Text("Welcome to ChoreQuest")
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                Text("Sign in to manage chores and rewards with your family.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

            VStack(spacing: 16) {
                Button(action: session.signInWithApple) {
                    Label("Continue with Apple", systemImage: "apple.logo")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(FilledRoundedButtonStyle(background: .black, foreground: .white))
                .disabled(session.isProcessing)

                Button(action: session.signInWithGoogle) {
                    Label {
                        Text("Continue with Google")
                    } icon: {
                        Image("google")
                            .renderingMode(.original)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 20, height: 20)
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(FilledRoundedButtonStyle(
                    background: .white,
                    foreground: .black,
                    borderStyle: AnyShapeStyle(
                        AngularGradient(
                            colors: [
                                Color(red: 66/255, green: 133/255, blue: 244/255), // Google Blue
                                Color(red: 52/255, green: 168/255, blue: 83/255),  // Google Green
                                Color(red: 251/255, green: 188/255, blue: 5/255),  // Google Yellow
                                Color(red: 234/255, green: 67/255, blue: 53/255),  // Google Red
                                Color(red: 66/255, green: 133/255, blue: 244/255)  // Close the loop
                            ],
                            center: .center
                        )
                    ),
                    borderWidth: 3
                ))
                .disabled(session.isProcessing)
            }
            .padding(.horizontal)

            VStack(spacing: 16) {
                Divider()
                    .padding(.horizontal)

                VStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("Email", text: $email)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .focused($focusedField, equals: .email)
                            .submitLabel(SubmitLabel.next)
                            .onSubmit { focusedField = .password }
                            .textFieldStyle(.roundedBorder)

                        SecureField("Password", text: $password)
                            .textContentType(.password)
                            .focused($focusedField, equals: .password)
                            .submitLabel(authMode == .signIn ? SubmitLabel.go : SubmitLabel.join)
                            .onSubmit(submitEmailAction)
                            .textFieldStyle(.roundedBorder)
                    }

                    Button(action: submitEmailAction) {
                        if session.isProcessing {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(.white)
                                .frame(maxWidth: .infinity)
                        } else {
                            Text(authMode.title)
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(FilledRoundedButtonStyle(background: .accentColor, foreground: .white))
                    .disabled(isEmailActionDisabled)

                    Button(role: .cancel) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            toggleAuthMode()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(authMode.togglePrompt)
                                .foregroundStyle(.secondary)
                            Text(authMode.toggleActionTitle)
                                .fontWeight(.semibold)
                        }
                    }
                    .buttonStyle(.plain)

                    if let message = session.errorMessage {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal)
            }

            if authMode == .signUp {
                HStack(spacing: 4) {
                    Text("By signing up, you agree to our")
                        .foregroundStyle(.secondary)
                    Link("Privacy Policy", destination: URL(string: "https://www.rezpoint.xyz/projects/chorequest/privacy-policy")!)
                        .fontWeight(.semibold)
                }
                .font(.footnote)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            }

            Spacer()
        }
        .padding()
    }

    private func submitEmailAction() {
        focusedField = nil
        switch authMode {
        case .signIn:
            session.signInWithEmail(email, password: password)
        case .signUp:
            session.signUpWithEmail(email, password: password)
        }
    }

    private func toggleAuthMode() {
        authMode = authMode == .signIn ? .signUp : .signIn
        session.clearError()
    }
}

struct FilledRoundedButtonStyle: ButtonStyle {
    var background: Color
    var foreground: Color
    var borderStyle: AnyShapeStyle? = nil
    var borderWidth: CGFloat = 1

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding()
            .foregroundStyle(foreground)
            .background(background.opacity(configuration.isPressed ? 0.8 : 1))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(borderStyle ?? AnyShapeStyle(.clear), lineWidth: borderWidth)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
    }
}

#if DEBUG
#Preview("Authentication") {
    let familyVM = FamilyViewModel()
    let choresVM = ChoresViewModel()
    let rewardsVM = RewardsViewModel()
    let session = AppSessionViewModel(
        authService: MockAuthService(),
        firestoreService: MockFirestoreService.shared,
        storageService: MockStorageService(),
        familyViewModel: familyVM,
        choresViewModel: choresVM,
        rewardsViewModel: rewardsVM
    )
    return AuthenticationView()
        .environmentObject(session)
        .environmentObject(familyVM)
        .environmentObject(choresVM)
        .environmentObject(rewardsVM)
}
#endif
