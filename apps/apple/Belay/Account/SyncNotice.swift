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
            row(symbol: "arrow.down.app") { Self.versionGap(.instanceAhead) }
        case .instanceBehind:
            row(symbol: "server.rack") { Self.versionGap(.instanceBehind) }
        case .idle, .syncing:
            EmptyView()
        case .consentRequired:
            // Asked at the root, in a sheet the person must answer.
            EmptyView()
        case .accountDeleted:
            // Not a line under the screen: the deleted account's message takes the whole screen.
            EmptyView()
        }
    }

    /// Who must update for an instance on another contract version: the sync's line, and an
    /// attach's resume held at launch in local mode.
    static func versionGap(_ answer: VersionAnswer) -> Text {
        answer == .instanceAhead
            ? Text(
                "Ton instance est plus récente que cette version de Belay\u{202F}: mets l’app à jour. Tes saisies restent sur ce téléphone en attendant.",
                tableName: "Account")
            : Text(
                "Ton instance doit être mise à jour pour cette version de Belay. Tes saisies restent sur ce téléphone en attendant.",
                tableName: "Account")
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
