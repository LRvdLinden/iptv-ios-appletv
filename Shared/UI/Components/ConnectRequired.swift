import SwiftUI

/// Build 201: "Verbinding vereist". Voor een ingelogd account zonder geldig toegangsrecht (de server heeft nog nooit
/// geantwoord, de bewaarde stand is verlopen of `stream_start` kreeg geen antwoord). Het toegangsrecht wordt alleen
/// door de server bevestigd; zonder verbinding komt hier niets doorheen. Gegevens blijven bewaard. Zie `Build201`.
struct ConnectRequiredView: View {
    @EnvironmentObject var account: AccountService
    @ObservedObject private var ent = EntitlementsService.shared
    @State private var checking = false
    @State private var confirmSignOut = false
    @State private var showSupport = false

    /// build 222: de server antwoordde wel (weigerde of faalde): geen "Connect to the internet"
    private var serverReached: Bool {
        ent.lastFailure.map(Build222.serverReached) ?? false
    }

    var body: some View {
        ZStack {
            AuthBackdrop()
            ScrollView {
                VStack(spacing: tvScaled(20)) {
                    BingrLogo(size: tvScaled(34)).padding(.top, tvScaled(24))
                    VStack(spacing: tvScaled(8)) {
                        Text(serverReached ? L("Can't check your account") : L("Connection required"))
                            .font(.system(size: tvScaled(30), weight: .bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                        Text(serverReached
                             ? L("Bingr reached the server, but it couldn't confirm your account right now. This is usually temporary. Try again in a moment. Your servers, lists, profiles and settings are saved.")
                             : L("Bingr needs to check your plan. Connect to the internet and try again. Your servers, lists, profiles and settings are saved."))
                            .font(.system(size: tvScaled(15)))
                            .foregroundStyle(Theme.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        if let code = ent.failureCode {   // build 222: korte foutcode, zonder persoonsgegevens
                            Text(L("Code: %@", code))
                                .font(.system(size: tvScaled(11), design: .monospaced))
                                .foregroundStyle(Theme.secondary.opacity(0.8))
                        }
                        if let email = account.email {
                            Text(L("Signed in as %@", email))
                                .font(.system(size: tvScaled(13)))
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                    VStack(spacing: tvScaled(10)) {
                        WideButton(title: L("Try again"), icon: "arrow.clockwise") { check() }
                        WideButton(title: L("Support"), icon: "questionmark.circle") { showSupport = true }
                        WideButton(title: L("Sign out"), icon: "rectangle.portrait.and.arrow.right") { confirmSignOut = true }
                            .confirmationDialog(L("Sign out of Bingr on this device?"), isPresented: $confirmSignOut,
                                                titleVisibility: .visible) {
                                Button(L("Sign out"), role: .destructive) { Task { await account.signOut() } }
                                Button(L("Cancel"), role: .cancel) {}
                            }
                        if checking {
                            HStack { Spacer(); ProgressView(); Spacer() }
                        }
                    }
                    .disabled(checking)
                }
                .padding(.horizontal, Theme.edge)
                .padding(.bottom, tvScaled(32))
                .frame(maxWidth: tvScaled(600))
                .frame(maxWidth: .infinity)
            }
        }
        .task { check() }
        .sheet(isPresented: $showSupport) {
            NavigationStack {
                SupportView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            BarButton202(L("Done"), icon: "checkmark") { showSupport = false }
                        }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 600)
            #endif
        }
    }

    /// Het toegangsrecht opnieuw ophalen; lukt dat, dan verdwijnt dit scherm vanzelf.
    private func check() {
        guard !checking else { return }
        checking = true
        Task { @MainActor in
            await ent.refresh(force: true)
            checking = false
        }
    }
}
