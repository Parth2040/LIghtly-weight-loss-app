//
//  SignInView.swift
//  Light: Weight Loss Tracker
//
//  Signing in to an account that already exists.
//
//  Onboarding used to have no concept of a returning user. Every run ended at
//  "create a password", so someone reinstalling the app answered all 28 steps,
//  invented a second password, and then hit a silent 409 — at which point the
//  client tried to log in with the password they'd just made up, failed with a
//  401, and threw the credentials away. They were left on a device that looked
//  signed up but had no token and no history.
//
//  Two entry points now lead here:
//
//  1. **"I already have an account"** in the corner of the first screen, for
//     someone who knows they're returning. Email and password together.
//  2. **The email step**, when `POST /auth/check-email` says the address is
//     taken. The email is already known, so only the password is asked for.
//
//  Either way the server is the source of truth: `SyncManager.signIn` rebuilds
//  the local cache from the account and discards anything typed on the way here.
//

import SwiftUI
import PostHog

struct SignInView: View {
    /// Pre-filled and locked when we arrive from the email step — re-typing an
    /// address you entered one screen ago is pure friction.
    var prefilledEmail: String = ""
    var emailIsLocked: Bool = false
    /// Set when `check-email` reported a soft-deleted account. Signing in will
    /// always fail, so say so up front rather than after a failed attempt.
    var isDeletedAccount: Bool = false

    let onSignedIn: () -> Void
    let onCancel: () -> Void

    @State private var email: String = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @FocusState private var focused: Field?

    private enum Field: Hashable { case email, password }

    private var trimmedEmail: String {
        email.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private var canSubmit: Bool {
        !isSubmitting && !password.isEmpty
            && trimmedEmail.contains("@") && trimmedEmail.contains(".")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if isDeletedAccount {
                deletedNotice
                    .padding(.horizontal, 24)
                    .padding(.top, 24)
            } else {
                fields
                    .padding(.horizontal, 24)
                    .padding(.top, 28)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.red)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                    .transition(.opacity)
            }

            Spacer()

            footer
                .padding(.horizontal, 24)
                .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.appSurface.ignoresSafeArea())
        .onAppear {
            email = prefilledEmail
            focused = emailIsLocked ? .password : .email
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(action: onCancel) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.appInk)
                }
                .accessibilityLabel("Back")
                Spacer()
            }
            .padding(.bottom, 20)

            Text(emailIsLocked ? "Welcome back" : "Sign in")
                .font(.system(size: 28, weight: .bold))

            Text(emailIsLocked
                 ? LFormat("You already have an account with %@. Enter your password to pick up where you left off.", trimmedEmail)
                 : L("Enter the email and password you used before. Your weight history and photos will be restored."))
                .font(.system(size: 15))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
    }

    /// A soft-deleted account can't be signed into *or* re-registered — the
    /// email index is unique and `is_deleted` blocks login. Nothing the user can
    /// do from here fixes it, so point them at the one thing that does.
    private var deletedNotice: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Label("This account was deleted", systemImage: "trash.circle.fill")
                .font(.system(size: 15, weight: .semibold))
            Text("The data for this address was removed and it can't be reused. Go back and sign up with a different email address.")
                .font(.system(size: 14))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                .fill(Color.appNeutral.opacity(0.12))
        )
    }

    // MARK: Fields

    private var fields: some View {
        VStack(spacing: 14) {
            if emailIsLocked {
                HStack(spacing: 12) {
                    Image(systemName: "envelope.fill")
                        .font(.system(size: 15))
                        .foregroundColor(.secondary)
                    Text(verbatim: trimmedEmail)
                        .font(.system(size: 16))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color(.systemGray6))
                )
            } else {
                inputRow(icon: "envelope", field: .email) {
                    TextField("Email address", text: $email)
                        .keyboardType(.emailAddress)
                        .textContentType(.username)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($focused, equals: .email)
                        .submitLabel(.next)
                        .onSubmit { focused = .password }
                }
            }

            inputRow(icon: "lock", field: .password) {
                Group {
                    if showPassword {
                        TextField("Password", text: $password)
                    } else {
                        SecureField("Password", text: $password)
                    }
                }
                .textContentType(.password)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($focused, equals: .password)
                .submitLabel(.go)
                .onSubmit { if canSubmit { submit() } }
            } trailing: {
                Button { showPassword.toggle() } label: {
                    Image(systemName: showPassword ? "eye.slash" : "eye")
                        .font(.system(size: 15))
                        .foregroundColor(.secondary)
                }
                .accessibilityLabel(showPassword ? "Hide password" : "Show password")
            }
        }
    }

    private func inputRow<Content: View, Trailing: View>(
        icon: String,
        field: Field,
        @ViewBuilder content: () -> Content,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundColor(.secondary)
            content()
                .font(.system(size: 16))
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .stroke(focused == field ? Color.appInk : Color(.systemGray4), lineWidth: 1)
        )
        .animation(.easeInOut(duration: 0.15), value: focused)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 12) {
            if !isDeletedAccount {
                Button(action: submit) {
                    ZStack {
                        if isSubmitting {
                            ProgressView().tint(.appOnInk)
                        } else {
                            Text("Sign in")
                                .font(.system(size: 17, weight: .semibold))
                        }
                    }
                    .foregroundColor(.appOnInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 14)
                            .fill(canSubmit ? Color.appInk : Color.appInk.opacity(0.25))
                    )
                }
                .disabled(!canSubmit)
                .animation(.easeInOut(duration: 0.15), value: canSubmit)
            }

            Button(action: onCancel) {
                Text(emailIsLocked ? "Use a different email" : "I don't have an account")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: Submit

    private func submit() {
        guard canSubmit else { return }
        focused = nil
        isSubmitting = true
        withAnimation { errorMessage = nil }

        Task {
            do {
                try await SyncManager.shared.signIn(email: trimmedEmail, password: password)
                PostHogSDK.shared.capture("sign_in_completed",
                                          properties: ["from_onboarding": emailIsLocked])
                await MainActor.run {
                    isSubmitting = false
                    Haptics.success()
                    onSignedIn()
                }
            } catch {
                await MainActor.run {
                    isSubmitting = false
                    Haptics.warning()
                    withAnimation { errorMessage = Self.message(for: error) }
                }
            }
        }
    }

    /// Keep the wrong-password case distinct from "we couldn't reach the
    /// server" — they call for completely different reactions from the user.
    private static func message(for error: Error) -> String {
        if case LightAPI.APIError.http(401, _) = error {
            return L("That password doesn't match this account. Try again.")
        }
        if case LightAPI.APIError.network = error, !NetworkMonitor.shared.isConnected {
            return L("You're offline. Connect to the internet to sign in.")
        }
        return L("Couldn't sign you in right now. Please try again in a moment.")
    }
}
