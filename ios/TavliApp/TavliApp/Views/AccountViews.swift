import AuthenticationServices
import UIKit
import SwiftUI
import TavliEngine

// Server v1 accounts (#285): the account sheet — sign-in screen (Sign in with Apple +
// Google), "Choose your name" while the account has none (#303: one self-chosen, unique
// name with a live available / taken check; also shown in place of the server lobby), and
// the account page (name — changeable any time, share —, presence + challenge settings,
// blocked players, sign out, delete with confirmation). Presentation only over the engine's `AuthClient`
// (`AccountStore.shared`, `Online/AccountService.swift`). Reached from Settings →
// "Online account" (everyone, #288) and the online lobby's account button; the signed-out
// lobby shows the same sign-in card inline (`OnlineSignInCard`).

/// The account sheet's root: sign-in, "Choose your name" or account page by the client's state.
struct AccountView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = AccountStore.shared

    var body: some View {
        ZStack {
            ChromeKit.pageColor.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack {
                        Text("Online account")
                            .font(ChromeType.statsTitle)
                            .foregroundStyle(ChromeTheme.ink)
                            .compactSingleLine()
                        Spacer()
                        Button("Done") { dismiss() }
                            .buttonStyle(ChromeButton(role: .secondary))
                    }
                    if let client = store.client {
                        AccountContent(client: client)
                    } else {
                        Text("The online server isn't available yet.")
                            .font(ChromeType.body)
                            .foregroundStyle(ChromeKit.inkSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .chromeCard(padding: 20)
                    }
                    #if DEBUG
                    AccountDeveloperCard(store: store)
                    #endif
                }
                .compactPadding(28, compact: 16)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// Switches on the client's state (observed, so sign-in/out re-renders).
private struct AccountContent: View {
    @ObservedObject var client: AuthClient
    @State private var notice: LocalizedStringKey?

    var body: some View {
        switch client.state {
        case .signedOut, .signingIn:
            SignInCard(client: client, notice: $notice)
        case .signedIn(let account):
            if client.needsName {
                ChooseNameCard(client: client)
            } else {
                AccountPageCard(client: client, account: account, onDeleted: {
                    notice = "Your account was deleted."
                })
            }
        }
    }
}

// MARK: - Sign-in

/// The sign-in card on its own (#288: the signed-out online lobby shows it inline).
struct OnlineSignInCard: View {
    @ObservedObject var client: AuthClient
    @State private var notice: LocalizedStringKey?

    var body: some View { SignInCard(client: client, notice: $notice) }
}

private struct SignInCard: View {
    @ObservedObject var client: AuthClient
    @Binding var notice: LocalizedStringKey?
    @Environment(\.colorScheme) private var colorScheme
    @State private var nonce = AuthNonce()
    @State private var error: LocalizedStringKey?
    @State private var google = GoogleSignIn()

    private var busy: Bool { if case .signingIn = client.state { return true } else { return false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let notice {
                Label(notice, systemImage: "checkmark.circle")
                    .font(ChromeType.callout)
                    .foregroundStyle(ChromeTheme.ink)
            }
            Text("Sign in to play online")
                .font(ChromeType.title3.weight(.semibold))
                .foregroundStyle(ChromeTheme.ink)
            Text("Your account keeps your name and your online matches on every device you sign in on.")
                .font(ChromeType.body)
                .foregroundStyle(ChromeKit.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 12) {
                SignInWithAppleButton(.signIn) { request in
                    nonce = AuthNonce()
                    error = nil
                    notice = nil
                    client.beginSignIn(.apple)
                    AppleSignIn.prepare(request, nonce: nonce)
                } onCompletion: { result in
                    let used = nonce
                    Task { await run { try await AppleSignIn.complete(result, nonce: used, client: client) } }
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(height: 48)
                .clipShape(RoundedRectangle(cornerRadius: ChromeKit.buttonRadius, style: .continuous))
                .accessibilityIdentifier("signInWithApple")

                Button {
                    error = nil
                    notice = nil
                    client.beginSignIn(.google)
                    Task { await run { try await google.signIn(client: client) } }
                } label: {
                    HStack(spacing: 10) {
                        GoogleGlyph()
                        Text("Sign in with Google")
                            .font(ChromeType.body.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(ChromeButton(role: .secondary))
                .accessibilityIdentifier("signInWithGoogle")
            }
            .disabled(busy)
            .overlay { if busy { ProgressView().tint(ChromeTheme.ink) } }

            if let error {
                Text(error)
                    .font(ChromeType.callout)
                    .foregroundStyle(ChromeTheme.surrenderTint)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("We keep only an account ID and the name you choose — no e-mail address.")
                .font(ChromeType.caption)
                .foregroundStyle(ChromeKit.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .chromeCard(padding: 20)
    }

    private func run(_ work: () async throws -> Void) async {
        do {
            try await work()
        } catch {
            client.cancelSignIn()
            self.error = AccountCopy.message(for: error)
        }
    }
}

/// Google's "G", drawn (no SDK, no bundled logo): four arcs in Google's colours.
private struct GoogleGlyph: View {
    var body: some View {
        ZStack {
            Circle().fill(SwiftUI.Color.white)
            Text("G")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundStyle(SwiftUI.Color(red: 0.26, green: 0.52, blue: 0.96))
        }
        .frame(width: 26, height: 26)
        .overlay(Circle().stroke(SwiftUI.Color.black.opacity(0.12), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

// MARK: - Name (#303)

/// The account hasn't chosen its name yet (`needsName`: a new account, or one from before
/// #303): choose the one name others see and find you by, pre-filled from the provider's
/// name, with the live "available / taken" check. Shown in the account sheet and in place of
/// the server lobby — there is no online play without a name.
struct ChooseNameCard: View {
    @ObservedObject var client: AuthClient
    @State private var name = ""
    @State private var availability: ServerAPI.NameAvailability?
    @State private var error: LocalizedStringKey?
    @FocusState private var focused: Bool

    private var canSave: Bool {
        NameRule.problem(name) == nil && availability?.available != false && !client.isWorking
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose your name")
                .font(ChromeType.title3.weight(.semibold))
                .foregroundStyle(ChromeTheme.ink)
            Text("Other players see this name and find you by it. You can change it later.")
                .font(ChromeType.body)
                .foregroundStyle(ChromeKit.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            NameEditor(client: client, text: $name, availability: $availability, focused: $focused)
            if let error {
                Text(error)
                    .font(ChromeType.callout)
                    .foregroundStyle(ChromeTheme.surrenderTint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                Task { await save() }
            } label: {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(ChromeButton(role: .primary))
            .disabled(!canSave)
            .opacity(canSave ? 1 : 0.4)
            .accessibilityIdentifier("saveDisplayName")
            Button {
                Task {
                    await PushRegistrar.shared.unregister(using: client)
                    await client.signOut()
                }
            } label: {
                Text("Sign out").frame(maxWidth: .infinity)
            }
            .buttonStyle(ChromeButton(role: .quiet))
            .disabled(client.isWorking)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .chromeCard(padding: 20)
        .onAppear {
            // Apple's / Google's name (or the old display name) as a start; the player confirms it.
            if name.isEmpty { name = NameRule.suggestion(from: client.account?.displayName ?? "") }
            focused = true
        }
        .onChange(of: name) { _, _ in error = nil }
    }

    private func save() async {
        error = nil
        do {
            try await client.chooseName(name)
        } catch {
            self.error = AccountCopy.message(for: error)
        }
    }
}

/// #303: the name field, the rule as its hint and the live check against the server
/// (`GET /v1/names/{name}`, after typing pauses): Available / Someone else has this name /
/// reserved. `availability` is the answer for the text as it is now (nil while unknown).
struct NameEditor: View {
    @ObservedObject var client: AuthClient
    @Binding var text: String
    @Binding var availability: ServerAPI.NameAvailability?
    var focused: FocusState<Bool>.Binding

    private var normalized: String { NameRule.normalize(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Your name", text: $text)
                .font(ChromeType.body)
                .foregroundStyle(ChromeTheme.ink)
                .textContentType(.nickname)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused(focused)
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .background(ChromeKit.secondaryFill,
                            in: RoundedRectangle(cornerRadius: ChromeKit.buttonRadius, style: .continuous))
                .accessibilityIdentifier("displayNameField")
            status
                .font(ChromeType.caption)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("nameStatus")
        }
        .task(id: normalized) {
            availability = nil
            guard NameRule.problem(normalized) == nil else { return }
            try? await Task.sleep(nanoseconds: 350_000_000)   // one check after typing pauses
            guard !Task.isCancelled else { return }
            let answer = try? await client.checkName(normalized)
            if !Task.isCancelled, answer?.name == normalized { availability = answer }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch NameRule.problem(text) {
        case .invalid?:
            Text("3–20 letters, digits, spaces or _ - .")
                .foregroundStyle(text.isEmpty ? ChromeKit.inkSecondary : ChromeTheme.surrenderTint)
        case .reserved?:
            Text("This name is reserved.").foregroundStyle(ChromeTheme.surrenderTint)
        case nil:
            if let a = availability, a.available {
                Label("Available", systemImage: "checkmark.circle.fill").foregroundStyle(ChromeTheme.doneTint)
            } else if availability?.reason == "taken" {
                Text("Someone else has this name.").foregroundStyle(ChromeTheme.surrenderTint)
            } else {
                Text("3–20 letters, digits, spaces or _ - .").foregroundStyle(ChromeKit.inkSecondary)
            }
        }
    }
}

/// #301: "Show when I'm online", "Who can challenge me" and the blocked players.
private struct PeopleSettingsCard: View {
    @ObservedObject var client: AuthClient
    let account: ServerAPI.Account
    @State private var error: LocalizedStringKey?
    @State private var blocked: [ServerAPI.PlayerCard] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: Binding(get: { account.hidePresence != true },
                                 set: { show in Task { await update { try await client.updateAccount(hidePresence: !show) } } })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Show when I’m online")
                        .font(ChromeType.callout.weight(.semibold))
                        .foregroundStyle(ChromeTheme.ink)
                    Text("Only people you’ve played with see it.")
                        .font(ChromeType.caption)
                        .foregroundStyle(ChromeKit.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(ChromeTheme.undoTint)
            .accessibilityIdentifier("showOnlineToggle")
            VStack(alignment: .leading, spacing: 8) {
                Text("Who can challenge me")
                    .font(ChromeType.callout.weight(.semibold))
                    .foregroundStyle(ChromeTheme.ink)
                SegmentedChoice(options: ChallengePolicyChoice.allCases,
                                selection: Binding(get: { ChallengePolicyChoice(account.challengePolicy) },
                                                   set: { choice in Task { await update { try await client.updateAccount(whoCanChallenge: choice.policy) } } }),
                                label: \.label)
            }
            if !blocked.isEmpty {
                Divider().overlay(ChromeKit.inkDim(0.15))
                Text("Blocked")
                    .font(ChromeType.callout.weight(.semibold))
                    .foregroundStyle(ChromeTheme.ink)
                ForEach(blocked, id: \.playerID) { card in
                    HStack {
                        Text(card.displayName).font(ChromeType.callout).foregroundStyle(ChromeTheme.ink)
                        Spacer()
                        Button("Unblock") { Task { await unblock(card) } }
                            .buttonStyle(ChromeButton(role: .quiet))
                    }
                }
            }
            if let error {
                Text(error)
                    .font(ChromeType.callout)
                    .foregroundStyle(ChromeTheme.surrenderTint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .chromeCard(padding: 20)
        .task { await loadBlocked() }
    }

    private struct Empty: Decodable {}

    private func update(_ work: () async throws -> Void) async {
        error = nil
        do { try await work() } catch { self.error = AccountCopy.message(for: error) }
    }

    private func loadBlocked() async {
        let answer: ServerAPI.PeopleResponse? = try? await client.authorized(method: "GET", path: "/v1/people",
                                                                             body: Optional<Int>.none)
        blocked = answer?.blocked ?? []
    }

    private func unblock(_ card: ServerAPI.PlayerCard) async {
        await update {
            let _: Empty? = try await client.authorized(method: "DELETE", path: "/v1/people/\(card.playerID)/block",
                                                        body: Optional<Int>.none)
            blocked.removeAll { $0.playerID == card.playerID }
        }
    }
}

/// "Who can challenge me" as a segmented choice.
private enum ChallengePolicyChoice: String, CaseIterable, Identifiable {
    case everyone, people
    var id: String { rawValue }
    init(_ policy: ServerAPI.ChallengePolicy) { self = policy == .people ? .people : .everyone }
    var policy: ServerAPI.ChallengePolicy { self == .people ? .people : .everyone }
    var label: String {
        switch self {
        case .everyone: return String(localized: "Everyone")
        case .people: return String(localized: "Only my people")
        }
    }
}

// MARK: - Account page

private struct AccountPageCard: View {
    @ObservedObject var client: AuthClient
    let account: ServerAPI.Account
    let onDeleted: () -> Void
    @State private var name = ""
    @State private var availability: ServerAPI.NameAvailability?
    @State private var error: LocalizedStringKey?
    @State private var saved = false
    @State private var confirmDelete = false
    @FocusState private var focused: Bool

    /// #303: a different, valid name that isn't known to be taken (the name can change any time).
    private var changed: Bool {
        NameRule.normalize(name) != account.displayName && NameRule.problem(name) == nil && availability?.available != false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Name")
                    .font(ChromeType.headline)
                    .foregroundStyle(ChromeKit.inkSecondary)
                    .textCase(.uppercase)
                NameEditor(client: client, text: $name, availability: $availability, focused: $focused)
                HStack(spacing: 12) {
                    Button("Save") { Task { await rename() } }
                        .buttonStyle(ChromeButton(role: .primary))
                        .disabled(!changed || client.isWorking)
                        .opacity(changed && !client.isWorking ? 1 : 0.4)
                        .accessibilityIdentifier("saveName")
                    if saved {
                        Label("Saved", systemImage: "checkmark")
                            .font(ChromeType.callout)
                            .foregroundStyle(ChromeTheme.doneTint)
                    }
                    Spacer(minLength: 4)
                    ShareLink(item: String(localized: "Find me on Tavtav: \(account.displayName) (Play Online → Find player)")) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .buttonStyle(ChromeButton(role: .secondary))
                    .accessibilityLabel(Text("Share name"))
                }
                Text("Friends find you by this name in Play Online → Find player.")
                    .font(ChromeType.caption)
                    .foregroundStyle(ChromeKit.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider().overlay(ChromeKit.inkDim(0.15))
                if let rating = account.rating {
                    AccountRatingBlock(rating: rating)
                    Divider().overlay(ChromeKit.inkDim(0.15))
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(account.providers, id: \.self) { provider in
                        if provider == "google" {
                            Label("Signed in with Google", systemImage: "person.crop.circle")
                        } else {
                            Label("Signed in with Apple", systemImage: "apple.logo")
                        }
                    }
                    Text("Member since \(ServerAPI.date(account.createdAt).formatted(date: .long, time: .omitted))")
                }
                .font(ChromeType.callout)
                .foregroundStyle(ChromeKit.inkSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .chromeCard(padding: 20)

            PeopleSettingsCard(client: client, account: account)

            if let error {
                Text(error)
                    .font(ChromeType.callout)
                    .foregroundStyle(ChromeTheme.surrenderTint)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 14) {
                Button {
                    Task {
                        await PushRegistrar.shared.unregister(using: client)   // #287: no more pushes here
                        await client.signOut()
                    }
                } label: {
                    Text("Sign out").frame(maxWidth: .infinity)
                }
                .buttonStyle(ChromeButton(role: .secondary))
                .accessibilityIdentifier("signOut")
                Button {
                    confirmDelete = true
                } label: {
                    Text("Delete account").frame(maxWidth: .infinity)
                }
                .buttonStyle(ChromeButton(role: .destructive))
                .accessibilityIdentifier("deleteAccount")
                Text("Deleting removes your account and your name from our server, and ends your online matches.")
                    .font(ChromeType.caption)
                    .foregroundStyle(ChromeKit.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(client.isWorking)
            .frame(maxWidth: .infinity, alignment: .leading)
            .chromeCard(padding: 20)
        }
        .onAppear { name = account.displayName }
        .onChange(of: account.displayName) { _, new in name = new }
        .onChange(of: name) { _, _ in saved = false; error = nil }
        .task { try? await client.reloadAccount() }
        .alert("Delete your account?", isPresented: $confirmDelete) {
            Button("Delete account", role: .destructive) { Task { await delete() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your account and your name are removed from our server and your online matches end. This can't be undone.")
        }
    }

    private func rename() async {
        error = nil
        do {
            try await client.chooseName(name)
            focused = false
            saved = true
        } catch {
            self.error = AccountCopy.message(for: error)
        }
    }

    private func delete() async {
        error = nil
        do {
            try await client.deleteAccount()
            onDeleted()
        } catch {
            self.error = AccountCopy.message(for: error)
        }
    }
}

// MARK: - Settings entry

/// Settings card → the account sheet (#285; shown to everyone since #288).
struct AccountSettingsRow: View {
    @ObservedObject private var store = AccountStore.shared
    @State private var show = false

    var body: some View {
        Button { show = true } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Online account")
                        .font(ChromeType.body.weight(.semibold))
                        .foregroundStyle(ChromeTheme.ink)
                    AccountSummary(client: store.client)
                        .font(ChromeType.caption)
                        .foregroundStyle(ChromeKit.inkSecondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                DirectionalSymbol("chevron.right")
                    .font(ChromeType.callout)
                    .foregroundStyle(ChromeKit.iconInk)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .chromeCard(padding: 20)
        .accessibilityIdentifier("accountRow")
        .sheet(isPresented: $show) { AccountView() }
    }
}

private struct AccountSummary: View {
    let client: AuthClient?
    var body: some View {
        if let client { Observed(client: client) } else { Text("Not available yet") }
    }

    private struct Observed: View {
        @ObservedObject var client: AuthClient
        var body: some View {
            if let account = client.state.account {
                Text("Signed in as \(account.displayName)")
            } else {
                Text("Not signed in · preview for the new online server")
            }
        }
    }
}

/// #281: the account page's rating — "Rating 1532", how many rated matches, what counts.
private struct AccountRatingBlock: View {
    let rating: ServerAPI.Rating

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: RatingCopy.line(rating))
                .font(ChromeType.headline.monospacedDigit())
                .foregroundStyle(ChromeTheme.ink)
                .accessibilityLabel(Text(verbatim: RatingCopy.accessibility(rating)))
                .accessibilityIdentifier("accountRating")
            Text(verbatim: RatingCopy.detail(rating))
                .font(ChromeType.caption)
                .foregroundStyle(ChromeKit.inkSecondary)
            Text("One rating for all online games. A match counts when both players are signed in; weighted dice are taken into account.")
                .font(ChromeType.caption)
                .foregroundStyle(ChromeKit.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Copy

enum AccountCopy {
    /// Player-facing text for a failed account action; nil for a cancel.
    static func message(for error: Error) -> LocalizedStringKey? {
        guard let auth = error as? AuthError else { return "Something went wrong. Please try again." }
        switch auth {
        case .cancelled:
            return nil
        case .network:
            return "No connection to the server. Check your internet connection and try again."
        case .providerUnavailable:
            return "Sign in with Google isn't available in this version yet."
        case .invalidName:
            return "3–20 letters, digits, spaces or _ - ."
        case .notSignedIn:
            return "You were signed out. Please sign in again."
        case .providerFailed:
            return "Sign-in didn't work. Please try again."
        case .server:
            switch auth.serverCode {
            case .rateLimited: return "Too many attempts. Wait a minute and try again."
            case .unavailable, .internal: return "The server isn't available right now. Please try again later."
            case .unauthorized, .tokenExpired: return "Sign-in didn't work. Please try again."
            case .upgradeRequired: return "Please update the app to play online."
            case .nameTaken: return "Someone else has that name. Try another one."
            case .nameRequired: return "Choose your name before playing online."
            default: return "Something went wrong. Please try again."
            }
        }
    }
}

// MARK: - DEBUG

#if DEBUG
/// DEBUG: server picker + the development sign-in (`POST /v1/auth/dev`, `wrangler dev` only).
private struct AccountDeveloperCard: View {
    @ObservedObject var store: AccountStore
    @AppStorage(ServerConfig.debugChoiceKey) private var choice: String = ServerConfig.Choice.standard.rawValue
    @State private var status = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: "DEVELOPER")
                .font(ChromeType.headline)
                .foregroundStyle(ChromeKit.inkSecondary)
            Picker(selection: $choice) {
                ForEach(ServerConfig.Choice.allCases) { c in
                    Text(verbatim: c.label).tag(c.rawValue)
                }
            } label: {
                Text(verbatim: "Server")
            }
            .tint(ChromeTheme.undoTint)
            .onChange(of: choice) { _, _ in store.rebuild() }
            Text(verbatim: store.client?.baseURL.absoluteString ?? "no server URL configured")
                .font(ChromeType.caption)
                .foregroundStyle(ChromeKit.inkSecondary)
            if let client = store.client, ServerConfig.isLocal(client.baseURL), client.state.account == nil {
                Button {
                    Task {
                        do {
                            try await client.developmentSignIn(subject: "simulator-\(UUID().uuidString.prefix(8))")
                            status = ""
                        } catch {
                            status = "dev sign-in failed: \(error)"
                        }
                    }
                } label: {
                    Text(verbatim: "Development sign-in").frame(maxWidth: .infinity)
                }
                .buttonStyle(ChromeButton(role: .secondary))
            }
            if !status.isEmpty {
                Text(verbatim: status).font(ChromeType.caption).foregroundStyle(ChromeTheme.surrenderTint)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .chromeCard(padding: 20)
    }
}

/// DEBUG launch arguments for checking the account sheet (#285):
///   `-debugAccount`                 open the sheet at launch
///   `-debugAccountSignOut`          start signed out (clears the stored session)
///   `-debugAccountDevSubject <id>`  development sign-in as `<id>` when signed out (local server)
///   `-debugAccountName <name>`      then choose that name (#303)
enum DebugAccount {
    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-debugAccount") }

    private static func value(after flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    @MainActor
    static func prepare() async {
        guard isRequested, let client = AccountStore.shared.client else { return }
        if ProcessInfo.processInfo.arguments.contains("-debugAccountSignOut") { await client.signOut() }
        if client.state.account == nil, let subject = value(after: "-debugAccountDevSubject") {
            try? await client.developmentSignIn(subject: subject)
        }
        if let name = value(after: "-debugAccountName"), client.needsName {
            try? await client.chooseName(name)
        }
    }
}

private struct DebugAccountModifier: ViewModifier {
    @State private var show = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $show) { AccountView() }
            .task {
                guard DebugAccount.isRequested else { return }
                await DebugAccount.prepare()
                show = true
            }
    }
}

extension View {
    /// DEBUG: `-debugAccount` opens the account sheet at launch (#285).
    func debugAccount() -> some View { modifier(DebugAccountModifier()) }
}
#endif
