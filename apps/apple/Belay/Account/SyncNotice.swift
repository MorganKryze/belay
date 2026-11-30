import BelayCore
import SwiftUI

/// What the screen says while the queue waits, once and quietly: offline, one line; a refused
/// session, one line and the way back in; a send that failed, one line and a retry, since some
/// failures (a proxy down, a server this build cannot read) never clear on their own; an instance on
/// another contract version, one line saying who must update, with nothing to tap. Nothing while
/// idle; a run under way keeps the line before it. Logging works the same in every case.
struct SyncNotice: View {
    let status: SyncStatus
    let reconnect: () -> Void
    let retry: () -> Void

    var body: some View {
        switch status {
        case .offline:
            row(symbol: "wifi.slash") {
                Text("Hors ligne. Tout est gardé sur ce téléphone.", tableName: "Account")
            }
        case .expired:
            row(symbol: "person.crop.circle.badge.exclamationmark") {
                Text("Ta connexion a expiré.", tableName: "Account")
            } action: {
                button("Se reconnecter", id: "sync-reconnect", action: reconnect)
            }
        case .failed:
            row(symbol: "exclamationmark.circle") {
                Text("L’envoi n’a pas abouti. Tout est gardé sur ce téléphone.", tableName: "Account")
            } action: {
                button("Réessayer", id: "sync-retry", action: retry)
            }
        case .instanceAhead:
            row(symbol: "arrow.down.app") {
                Text(
                    "Ton instance est plus récente que cette version de Belay\u{202F}: mets l’app à jour. Tes saisies restent sur ce téléphone en attendant.",
                    tableName: "Account")
            }
        case .instanceBehind:
            row(symbol: "server.rack") {
                Text(
                    "Ton instance doit être mise à jour pour cette version de Belay. Tes saisies restent sur ce téléphone en attendant.",
                    tableName: "Account")
            }
        case .idle, .syncing:
            EmptyView()
        case .consentRequired:
            // Said once at the root, over every tab and the séance: `ConsentBar`.
            EmptyView()
        case .accountDeleted:
            // Not a line under the screen: the deleted account's message takes the whole screen.
            EmptyView()
        }
    }

    /// Its title from this screen's table, as `PrimaryButton` reads one.
    private func button(_ title: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title, tableName: "Account")
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(.muted)
        .foregroundStyle(.ink)
        .accessibilityIdentifier(id)
    }

    /// One quiet row: a muted symbol, the sentence beside it, on a solid surface so it never sits
    /// on the wall. At large text sizes the action goes under the sentence.
    private func row(
        symbol: String, @ViewBuilder text: () -> some View,
        @ViewBuilder action: () -> some View = { EmptyView() }
    ) -> some View {
        let label = Label {
            text()
                .font(.subheadline)
                .foregroundStyle(.ink)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.muted)
        }
        let action = action()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                label
                Spacer(minLength: 0)
                action
            }
            VStack(alignment: .leading, spacing: 8) {
                label
                action
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sync-notice")
    }
}

/// A missing consent, said over every screen: a slim bar at the top, above the tabs and the open
/// séance alike, so it never sits on a foot's buttons. Nothing is blocked; the queue waits.
struct ConsentBar: View {
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let text = Text("Ton accord est nécessaire pour synchroniser", tableName: "Account")
            .font(.subheadline)
            .foregroundStyle(.ink)
            .fixedSize(horizontal: false, vertical: true)
        let icon = Image(systemName: "hand.raised").foregroundStyle(.muted).accessibilityHidden(true)
        Group {
            // At accessibility sizes the button goes under the sentence, which keeps the width.
            if size.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) { icon; text }
                    button
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.surface, in: .rect(cornerRadius: 20))
            } else {
                HStack(spacing: 10) {
                    icon
                    text
                    Spacer(minLength: 0)
                    button
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 2)
                .background(Color.surface, in: .capsule)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
    }

    private var button: some View {
        Button(action: open) {
            Text("Voir", tableName: "Account")
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(.muted)
        .foregroundStyle(.ink)
        .accessibilityLabel(Text("Voir la notice de l’instance", tableName: "Account"))
        .accessibilityIdentifier("sync-consent")
    }
}
