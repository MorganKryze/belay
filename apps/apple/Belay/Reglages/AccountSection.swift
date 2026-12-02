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
                    LinkRow(title: "Confidentialité", symbol: "hand.raised", trailing: "arrow.up.right")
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
            NavigationLink {
                DeleteAccountView(account: account)
            } label: {
                Text("Supprimer mon compte", tableName: "Account")
                    .foregroundStyle(.danger)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .accessibilityIdentifier("account-delete")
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

/// « Supprimer mon compte »: what goes and what stays, the export first, then the red
/// row and its centred confirmation. A séance still open comes first, as for a sign-out.
struct DeleteAccountView: View {
    let account: AccountModel
    @State private var confirming = false
    @State private var failed = false
    @State private var sessionOpen = false
    @State private var wrongAccount = false
    @ScaledMetric private var iconWidth: CGFloat = 28

    var body: some View {
        List {
            Section {
                line(
                    "server.rack", Text("Tout ce que tu as enregistré sur \(account.lastAddress)", tableName: "Account"),
                    Text("Tout de suite et pour de bon", tableName: "Account"))
                line(
                    "iphone", Text("La copie de cet iPhone et de ta montre", tableName: "Account"),
                    Text("Tes autres appareils effacent la leur à leur prochaine connexion", tableName: "Account"))
            } header: {
                header(Text("Ce qui est effacé", tableName: "Account"))
            }
            Section {
                line(
                    "heart", Text("Ce que Belay a écrit dans Santé", tableName: "Account"),
                    Text("Tes séances et pesées y restent", tableName: "Account"))
                line(
                    "doc", Text("Les fichiers que tu as exportés", tableName: "Account"),
                    Text("Ils sont à toi", tableName: "Account"))
                line(
                    "externaldrive", Text("Les sauvegardes de l’instance", tableName: "Account"),
                    Text("Elles expirent d’elles-mêmes, au plus tard au bout de la durée que dit son avis", tableName: "Account"))
            } header: {
                header(Text("Ce qui reste", tableName: "Account"))
            }
            Section {
                NavigationLink {
                    ExportView(account: account)
                } label: {
                    Label { Text("Exporter mes données", tableName: "Account") } icon: { Image(systemName: "square.and.arrow.up") }
                        .foregroundStyle(.ink)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .accessibilityIdentifier("delete-export")
            } header: {
                header(Text("D’abord", tableName: "Account"))
            } footer: {
                Text(
                    "Avec le fichier, tu pourras tout réimporter dans un nouveau compte ou sur une autre instance.",
                    tableName: "Account")
                    .font(.footnote)
                    .foregroundStyle(.muted)
                    .accessibilityIdentifier("delete-export-note")
            }
            Section {
                Button(role: .destructive, action: ask) {
                    HStack {
                        Text("Supprimer mon compte", tableName: "Account")
                        if account.deleting { ProgressView() }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .foregroundStyle(.danger)
                .disabled(account.deleting)
                .accessibilityIdentifier("delete-account")
            } footer: {
                Text("Retirer ton accord, c’est supprimer ton compte.", tableName: "Account")
                    .font(.footnote)
                    .foregroundStyle(.muted)
            }
        }
        .listRowBackground(Color.surface)
        .navigationTitle(Text("Supprimer mon compte", tableName: "Account"))
        .navigationBarTitleDisplayMode(.inline)
        // The answer decides what this phone erases: the page stays until it comes.
        .navigationBarBackButtonHidden(account.deleting)
        .alert(
            Text("Supprimer ton compte sur \(account.lastAddress)\u{202F}?", tableName: "Account"), isPresented: $confirming
        ) {
            Button(role: .cancel) {} label: { Text("Annuler", tableName: "Account") }
            Button(role: .destructive) { Task { await delete() } } label: { Text("Supprimer", tableName: "Account") }
                .accessibilityIdentifier("delete-confirm")
        } message: {
            Text(
                "Tout ce que tu as enregistré sera effacé du serveur et de cet iPhone, tout de suite et pour de bon. Ce que Belay a écrit dans Santé y reste.",
                tableName: "Account")
        }
        .alert(Text("Ton compte n’a pas pu être supprimé.", tableName: "Account"), isPresented: $failed) {
            Button(role: .cancel) {} label: { Text("OK", tableName: "Account") }
        } message: {
            Text("Réessaie quand le serveur répond. Rien n’a été effacé sur cet iPhone.", tableName: "Account")
        }
        .alert(Text("Ton compte n’a pas pu être supprimé.", tableName: "Account"), isPresented: $wrongAccount) {
            Button(role: .cancel) {} label: { Text("OK", tableName: "Account") }
        } message: {
            Text("L’instance a répondu pour un autre compte que le tien. Rien n’a été effacé.", tableName: "Account")
        }
        .alert(Text("Termine ou supprime ta séance en cours d’abord.", tableName: "Account"), isPresented: $sessionOpen) {
            Button(role: .cancel) {} label: { Text("OK", tableName: "Account") }
        }
    }

    private func ask() {
        if account.hasOpenSession { sessionOpen = true } else { confirming = true }
    }

    private func delete() async {
        switch await account.deleteAccount() {
        case .deleted: break
        case .failed: failed = true
        case .sessionOpen: sessionOpen = true
        case .wrongAccount: wrongAccount = true
        }
    }

    private func header(_ text: Text) -> some View {
        text.textCase(nil).foregroundStyle(.ink)
    }

    /// A symbol, a line and the muted line under it, read as one.
    private func line(_ symbol: String, _ title: Text, _ detail: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            // One width for every symbol, so the texts share a column at every size.
            Image(systemName: symbol).foregroundStyle(.muted).frame(width: iconWidth).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title.foregroundStyle(.ink).fixedSize(horizontal: false, vertical: true)
                detail.font(.subheadline).foregroundStyle(.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Réglages' Compte in local mode: « Utilisation locale », the notice that the data stays on this
/// iPhone and rides its backup, the project's privacy text, and « Effacer les données de cet
/// appareil », which asks first. « Connecter à un serveur » opens the attach: this iPhone's data
/// sent to an account, once the person has seen what goes.
struct LocalAccountSection: View {
    let account: AccountModel
    @State private var erasing = false
    @State private var privacy = false
    /// « Exporter d’abord », from the erase confirmation: asked there, shown once the alert is gone,
    /// as a sheet does not present while the alert is still leaving.
    @State private var exportAsked = false
    /// Presented from the list, as « Signaler un problème » is.
    @Binding var exporting: Bool

    /// The project's own privacy text, the one local mode answers to.
    private static let privacyText = URL(string: "https://github.com/MorganKryze/belay/blob/main/PRIVACY.md")!

    var body: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Utilisation locale", tableName: "Account").foregroundStyle(.ink)
                    Text("Sur cet iPhone, sans serveur", tableName: "Account").font(.subheadline).foregroundStyle(.muted)
                }
            } icon: {
                Image(systemName: "iphone").foregroundStyle(.ink).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("local-line")
            // Opens the attach, which covers the app from the root.
            Button { account.beginAttach() } label: {
                row("Connecter à un serveur", symbol: "server.rack", trailing: "chevron.right")
            }
            .buttonStyle(.plain)
            .disabled(account.attaching)
            .accessibilityIdentifier("local-connect")
            // A launch goes on with an attach a stop cut short: said, so the row waiting reads why.
            if account.attaching {
                Text("Envoi de tes données vers ton serveur en cours", tableName: "Account")
                    .font(.subheadline).foregroundStyle(.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("local-attaching")
            } else if let held = account.attachHeld {
                SyncNotice.versionGap(held)
                    .font(.subheadline).foregroundStyle(.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("local-attach-held")
            }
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
        .onChange(of: erasing) {
            guard !erasing, exportAsked else { return }
            exportAsked = false
            exporting = true
        }
        .alert(Text("Effacer toutes les données de cet appareil\u{202F}?", tableName: "Account"), isPresented: $erasing) {
            Button(role: .cancel) {} label: { Text("Annuler", tableName: "Account") }
            Button { exportAsked = true } label: { Text("Exporter d’abord", tableName: "Account") }
                .accessibilityIdentifier("local-erase-export")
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
        LinkRow(title: title, symbol: symbol, trailing: trailing)
    }
}

/// A row of Compte that opens something: its symbol, its title, the way it opens. At accessibility
/// sizes the title goes under the symbol and takes the row's whole width, so a long word such as
/// « Confidentialité » fits whole rather than break or end in « … ».
struct LinkRow: View {
    let title: LocalizedStringKey
    let symbol: String
    let trailing: String?
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Group {
            if size.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: symbol)
                        Spacer(minLength: 8)
                        arrow
                    }
                    Text(title, tableName: "Account").fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
            } else {
                HStack(spacing: 12) {
                    Label { Text(title, tableName: "Account") } icon: { Image(systemName: symbol) }
                    Spacer(minLength: 8)
                    arrow
                }
            }
        }
        .foregroundStyle(.ink)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
    }

    @ViewBuilder private var arrow: some View {
        if let trailing {
            Image(systemName: trailing)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.muted)
                .accessibilityHidden(true)
        }
    }
}
