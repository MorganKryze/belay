import BelayCore
import SafariServices
import SwiftUI

/// « Ton accord »: the instance and who runs it, one row per question the notice answers, the full
/// page a row away in Safari's sheet, then « J'accepte » and « Refuser » at the foot. Built from
/// what `api/instance` serves alone, before any sign-in. An instance that did not answer offers a
/// retry instead.
struct ConsentView: View {
    let account: AccountModel
    let ask: AccountModel.ConsentAsk
    @State private var privacy = false

    private var host: String { ask.instance.origin.host() ?? ask.instance.origin.absoluteString }
    private var page: URL { ask.instance.origin.appending(path: "privacy") }

    var body: some View {
        Group {
            if let notice = ask.notice {
                answers(notice.privacy)
            } else {
                unreachable
            }
        }
        .navigationTitle(Text("Ton accord", tableName: "Account"))
        .navigationBarTitleDisplayMode(.large)
        .navigationBarBackButtonHidden(account.accepting)
        .alert(
            Text("Termine ta séance avant de te déconnecter.", tableName: "Account"),
            isPresented: Binding(get: { account.sessionBlocksRefusal }, set: { account.sessionBlocksRefusal = $0 })
        ) {
            Button(role: .cancel) {} label: { Text("OK", tableName: "Account") }
        }
        .sheet(isPresented: $privacy) {
            SafariPage(url: page)
                .ignoresSafeArea()
        }
    }

    private func answers(_ privacy: Privacy) -> some View {
        List {
            Section {
                ConsentRow(symbol: "server.rack", title: Text(verbatim: Contact.breakable(host)).accessibilityLabel(Text(verbatim: host)), detail: operatorLine(privacy), ink: true)
                    .accessibilityIdentifier("consent-instance")
                // How to reach the operator, then the privacy contact, each on its own line.
                if let reach = privacy.operator {
                    contactRow(Text("Opérateur", tableName: "Account"), Contact(reach)).accessibilityIdentifier("consent-contact")
                }
                if let reach = privacy.contact, reach != privacy.operator {
                    contactRow(Text("Confidentialité", tableName: "Account"), Contact(reach)).accessibilityIdentifier("consent-privacy-contact")
                }
            } footer: {
                Text(
                    "Pour synchroniser tes appareils, Belay enregistre tes données de santé sur cette instance. Rien n’est envoyé avant ton accord.",
                    tableName: "Account")
                    .font(.subheadline)
                    .foregroundStyle(.muted)
            }
            .listRowBackground(Color.surface)

            Section {
                ConsentRow(
                    symbol: "heart.text.square", title: Text("Ce qui est enregistré", tableName: "Account"),
                    // The categories of the instance's privacy page, in its order: identity, profile,
                    // target, records, programs, notes, consent, sessions.
                    detail: Text(
                        "Ton identifiant et ton nom affiché, ton profil (sexe, année de naissance, taille) et ton objectif, tes pesées, mensurations, apports, séances, séries, activités, pas et compléments, tes programmes et tes notes, ainsi que ton accord.",
                        tableName: "Account"))
                    .accessibilityIdentifier("consent-what")
                ConsentRow(
                    symbol: "eye", title: Text("Qui peut les voir", tableName: "Account"),
                    detail: Text(
                        "Toi. La personne qui gère l’instance peut techniquement les lire et s’engage à ne pas le faire. Aucun tiers, aucune publicité.",
                        tableName: "Account"))
                    .accessibilityIdentifier("consent-who")
                ConsentRow(
                    symbol: "mappin.and.ellipse", title: Text("Où", tableName: "Account"),
                    detail: privacy.location.map { Text(verbatim: $0) } ?? Self.unset)
                    .accessibilityIdentifier("consent-where")
                ConsentRow(symbol: "clock", title: Text("Combien de temps", tableName: "Account"), detail: howLong(privacy))
                    .accessibilityIdentifier("consent-howlong")
                ConsentRow(
                    symbol: "person.badge.shield.checkmark", title: Text("Tes droits", tableName: "Account"),
                    detail: Text(
                        "Exporter ou supprimer tes données à tout moment dans Réglages. Retirer ton accord, c’est supprimer ton compte.",
                        tableName: "Account"))
                    .accessibilityIdentifier("consent-rights")
            }
            .listRowBackground(Color.surface)

            Section {
                Button { self.privacy = true } label: {
                    ConsentRow(
                        symbol: "hand.raised", title: Text("Confidentialité", tableName: "Account"),
                        detail: Text("La page complète de cette instance", tableName: "Account"), external: true)
                }
                .buttonStyle(.plain)
                .accessibilityValue(Text(verbatim: page.absoluteString))
                .accessibilityIdentifier("consent-privacy")
            } footer: {
                Text("Retirer ton accord plus tard, c’est supprimer ton compte.", tableName: "Account")
                    .font(.footnote)
                    .foregroundStyle(.muted)
                    .accessibilityIdentifier("consent-withdraw")
            }
            .listRowBackground(Color.surface)
            FootRow { foot }
        }
        .belayList()
        .footActions { foot }
    }

    private var foot: some View {
        VStack(spacing: 2) {
            PrimaryButton(
                title: account.accepting ? "Un instant…" : "J’accepte", place: .foot, tableName: "Account"
            ) {
                Task { await account.acceptConsent() }
            }
            .disabled(account.accepting)
            .accessibilityIdentifier("consent-accept")
            Button {
                Task { await account.refuseConsent() }
            } label: {
                Text("Refuser", tableName: "Account")
                    .font(.headline)
                    .foregroundStyle(.ink)
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.plain)
            .disabled(account.accepting)
            .accessibilityIdentifier("consent-refuse")
        }
    }

    /// A retry, and a way out that decides nothing.
    @ViewBuilder private var retryFoot: some View {
        VStack(spacing: 2) {
            PrimaryButton(
                title: account.accepting ? "Un instant…" : "Réessayer", place: .foot, tableName: "Account"
            ) {
                Task { await account.retryConsent() }
            }
            .disabled(account.accepting)
            .accessibilityIdentifier("consent-retry")
            // Nothing was read, so nothing is decided: no tap forgotten, no one signed out.
            // An account already in the app puts it off, so an unreadable notice never locks the app.
            if ask.next == .record {
                Button(action: account.putConsentOff) {
                    Text("Plus tard", tableName: "Account")
                        .font(.headline)
                        .foregroundStyle(.ink)
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("consent-later")
            } else {
                Button(action: account.dismissConsent) {
                    Text("Annuler", tableName: "Account")
                        .font(.headline)
                        .foregroundStyle(.ink)
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("consent-refuse")
            }
        }
    }

    /// Not reached: the notice cannot be shown, so nothing can be accepted yet.
    private var unreachable: some View {
        List {
            Section {
                Label {
                    Text(
                        "Impossible de lire les conditions de cette instance. Vérifie ta connexion et réessaie.",
                        tableName: "Account")
                        .foregroundStyle(.ink)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.danger)
                }
                .accessibilityIdentifier("consent-unreachable")
            }
            .listRowBackground(Color.surface)
            FootRow { retryFoot }
        }
        .belayList()
        .footActions { retryFoot }
    }

    /// « Gérée par <operator> · <contact> », each as the instance serves it; the contact is a link
    /// only when it is an e-mail or an https page.
    private func operatorLine(_ privacy: Privacy) -> Text {
        let name = privacy.operatorName.map { Text(verbatim: $0) } ?? Self.unset
        return Text("Gérée par \(name)", tableName: "Account")
    }

    /// How to reach the operator, on its own row: a link for an e-mail or an https page, words
    /// otherwise, never cut by a hyphen.
    /// A contact under its small heading, read together; the address breaks only at its separators.
    @ViewBuilder private func contactRow(_ heading: Text, _ contact: Contact) -> some View {
        let words = VStack(alignment: .leading, spacing: 2) {
            heading.font(.footnote).foregroundStyle(.muted)
            // Breaks only after @ . / -, never mid-word nor cut short; read as served.
            Text(verbatim: contact.wrapped)
                .font(.subheadline)
                .foregroundStyle(contact.link == nil ? Color.ink : Color.mark)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text(verbatim: contact.shown))
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        Group {
            if let link = contact.link {
                Link(destination: link) { words }
            } else {
                words
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func howLong(_ privacy: Privacy) -> Text {
        guard let days = privacy.backupDays else {
            return Text(
                "Tant que ton compte existe, puis le temps des sauvegardes, non renseigné par l’opérateur de cette instance.",
                tableName: "Account")
        }
        return Text("Tant que ton compte existe, puis \(days) jours au plus dans les sauvegardes.", tableName: "Account")
    }

    private static let unset = Text("Non renseigné par l’opérateur de cette instance.", tableName: "Account")
}

/// One answer of the notice: a symbol, the question, then the instance's answer under it.
private struct ConsentRow: View {
    let symbol: String
    let title: Text
    let detail: Text
    var ink = false
    var external = false
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 28

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(ink ? Color.ink : Color.muted)
                .frame(width: iconWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title.font(.body.weight(.medium)).foregroundStyle(.ink)
                detail.font(.subheadline).foregroundStyle(.muted).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if external {
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.muted)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 2)
        .frame(minHeight: 44)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Safari's own sheet on `url`: the page reads in the app, with Safari's reader and its share.
struct SafariPage: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        #if DEBUG
            // Safari's sheet draws out of the app: the tests read the page it was made for instead.
            Fixture.shownPage.withLock { $0 = url.absoluteString }
        #endif
        return SFSafariViewController(url: url)
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
