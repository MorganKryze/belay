import BelayCore
import os
import SwiftUI

/// Réglages' Compte: the name the instance gives and its address, with no participle that would
/// guess a gender, « Se déconnecter » in red, and the installed version opening its release notes.
/// Signing out asks first in a centred alert, in the web's words for what still waits to be sent,
/// since it leaves with the next sign-in of this account only (A30, A31). With Belay on a paired
/// watch, the footer says the watch goes with the sign-out.
struct AccountSection: View {
    let account: AccountModel
    /// What the queue holds now; throws when the store cannot say.
    let pending: () throws -> Int
    @State private var asking = false
    @State private var privacy = false
    /// What waits to be sent when the person asked; nil when the store could not say.
    @State private var waiting: Int?

    private static let log = Logger(subsystem: "cloud.libresoftware.belay", category: "settings")

    var body: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "server.rack").foregroundStyle(.muted).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: account.displayName ?? account.lastAddress).foregroundStyle(.ink)
                    Text(verbatim: account.lastAddress).font(.subheadline).foregroundStyle(.muted)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("account-line")
            if let page = account.privacyPage {
                Button { privacy = true } label: {
                    HStack(spacing: 12) {
                        Label { Text("Confidentialité", tableName: "Account") } icon: { Image(systemName: "hand.raised") }
                            .foregroundStyle(.ink)
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.up.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.muted)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text("La page de cette instance", tableName: "Account"))
                .accessibilityIdentifier("account-privacy")
                .sheet(isPresented: $privacy) { SafariPage(url: page).ignoresSafeArea() }
            }
            Button(role: .destructive, action: ask) {
                Text("Se déconnecter", tableName: "Account").frame(maxWidth: .infinity, minHeight: 44)
            }
            .foregroundStyle(.danger)
            .accessibilityIdentifier("signout")
        } header: {
            Text("Compte", tableName: "Account").textCase(nil).foregroundStyle(.ink)
        } footer: {
            VStack(spacing: 4) {
                Text("Retirer ton accord, c’est supprimer ton compte.", tableName: "Account")
                    .font(.footnote)
                    .foregroundStyle(.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("account-withdraw")
                if account.watchAppInstalled {
                    Text("Ta montre utilise cette connexion\u{202F}: te déconnecter ici la déconnecte aussi.", tableName: "Account")
                        .font(.footnote)
                        .foregroundStyle(.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("watch-line")
                }
                versionLine
            }
        }
        .headerProminence(.increased)
        .listRowBackground(Color.surface)
        .alert(Text("Se déconnecter\u{202F}?", tableName: "Account"), isPresented: $asking) {
            Button(role: .cancel) {} label: { Text("Annuler", tableName: "Account") }
            Button(role: .destructive) {
                Task { await account.signOut() }
            } label: {
                if waiting == 0 {
                    Text("Se déconnecter", tableName: "Account")
                } else {
                    Text("Se déconnecter quand même", tableName: "Account")
                }
            }
            .accessibilityIdentifier("signout-confirm")
        } message: {
            message
        }
    }

    /// « Belay 0.1 · notes de version », the installed app's, opening its release notes as the
    /// web's `releaseUrl` builds them.
    private var versionLine: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let words = Text("Belay \(version) · notes de version", tableName: "Account")
            .font(.footnote)
            .foregroundStyle(.muted)
            .frame(maxWidth: .infinity, minHeight: 44)
        return Group {
            if let notes = URL(string: "https://github.com/MorganKryze/belay/releases/tag/v\(version)") {
                Link(destination: notes) { words }
            } else {
                words
            }
        }
        .accessibilityIdentifier("version-line")
    }

    private var message: Text {
        switch waiting {
        case 0: Text("Rien n’attend d’être envoyé.", tableName: "Account")
        case let count?:
            Text(
                "\(count) saisies pas encore envoyées\u{202F}: elles partiront à ta prochaine connexion sur cet appareil.",
                tableName: "Account")
        case nil:
            Text(
                "Des saisies n’ont peut-être pas encore été envoyées\u{202F}: elles partiront à ta prochaine connexion sur cet appareil.",
                tableName: "Account")
        }
    }

    private func ask() {
        do {
            waiting = try pending()
        } catch {
            Self.log.error("queue not read: \(AccountStore.logLabel(error), privacy: .public)")
            waiting = nil
        }
        asking = true
    }
}

/// Réglages' Compte in local mode: « Utilisation locale », the notice that the data stays on this
/// iPhone and rides its backup, the project's privacy text, and « Effacer les données de cet
/// appareil », which asks first. « Connecter à un serveur » shows the way to come, dimmed and
/// said « Bientôt disponible »: attaching this iPhone's data to an account is not built yet.
struct LocalAccountSection: View {
    let account: AccountModel
    @State private var erasing = false
    @State private var privacy = false

    /// The project's own privacy text, the one local mode answers to.
    private static let privacyText = URL(string: "https://github.com/MorganKryze/belay/blob/main/PRIVACY.md")!

    var body: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "iphone").foregroundStyle(.ink).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Utilisation locale", tableName: "Account").foregroundStyle(.ink)
                    Text("Sur cet iPhone, sans serveur", tableName: "Account").font(.subheadline).foregroundStyle(.muted)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("local-line")
            Button {} label: {
                row("Connecter à un serveur", symbol: "server.rack", trailing: nil)
            }
            .buttonStyle(.plain)
            .disabled(true)
            .accessibilityHint(Text("Bientôt disponible", tableName: "Account"))
            .accessibilityIdentifier("local-connect")
            Button { privacy = true } label: {
                row("Confidentialité", symbol: "hand.raised", trailing: "arrow.up.right")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("local-privacy")
            Button(role: .destructive) { erasing = true } label: {
                Text("Effacer les données de cet appareil", tableName: "Account")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .foregroundStyle(.danger)
            .accessibilityIdentifier("local-erase")
        } header: {
            Text("Compte", tableName: "Account").textCase(nil).foregroundStyle(.ink)
        } footer: {
            Text(
                "Tes données restent sur cet iPhone\u{202F}: rien n’est envoyé. Elles suivent la sauvegarde de ton iPhone (iCloud ou ordinateur).",
                tableName: "Account")
                .font(.footnote)
                .foregroundStyle(.muted)
                .accessibilityIdentifier("local-notice")
        }
        .headerProminence(.increased)
        .listRowBackground(Color.surface)
        .sheet(isPresented: $privacy) { SafariPage(url: Self.privacyText).ignoresSafeArea() }
        .alert(Text("Effacer toutes les données de cet appareil\u{202F}?", tableName: "Account"), isPresented: $erasing) {
            Button(role: .cancel) {} label: { Text("Annuler", tableName: "Account") }
            Button(role: .destructive) { account.eraseLocal() } label: { Text("Effacer", tableName: "Account") }
                .accessibilityIdentifier("local-erase-confirm")
        } message: {
            Text(
                "Rien ne pourra être récupéré. Exporte-les d’abord pour les garder. Ce que Belay a écrit dans Santé y reste.",
                tableName: "Account")
        }
    }

    /// A row's label; `trailing` names its end symbol, none for a row that leads nowhere yet.
    private func row(_ title: LocalizedStringKey, symbol: String, trailing: String?) -> some View {
        HStack(spacing: 12) {
            Label { Text(title, tableName: "Account") } icon: { Image(systemName: symbol) }
                .foregroundStyle(.ink)
            Spacer(minLength: 8)
            if let trailing {
                Image(systemName: trailing)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.muted)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(.rect)
    }
}
