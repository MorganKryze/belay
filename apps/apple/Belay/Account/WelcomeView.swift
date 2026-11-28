import SwiftUI

/// The first screen of a phone that keeps no account and no local store: « Utilisation locale »,
/// recommended because it never blocks a later sync, or « Connecter à un serveur », which leads to
/// the sign-in. A phone that kept an instance's address opens on its sign-in, one step back from
/// here, so signing out still leaves the way to local mode.
struct WelcomeView: View {
    let account: AccountModel
    @State private var path: [Step] = []

    private enum Step: Hashable {
        case signIn
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    WelcomeMark(side: 64).padding(.bottom, 6)
                    Text("Bienvenue dans Belay", tableName: "Account")
                        .font(.displayCard)
                        .foregroundStyle(.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text("Où veux-tu garder tes données\u{202F}?", tableName: "Account")
                        .font(.title3)
                        .foregroundStyle(.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 10)
                    Button(action: account.startLocal) {
                        ChoiceCard(
                            symbol: "iphone", title: Text("Utilisation locale", tableName: "Account"),
                            tag: Text("Recommandé", tableName: "Account"),
                            lines: [
                                Text("Tes données restent sur cet iPhone, rien n’est envoyé.", tableName: "Account"),
                                Text("Tu pourras connecter un serveur plus tard sans rien perdre.", tableName: "Account"),
                            ], blue: true)
                    }
                    .buttonStyle(PressCard())
                    .accessibilityIdentifier("welcome-local")
                    NavigationLink(value: Step.signIn) {
                        ChoiceCard(
                            symbol: "server.rack", title: Text("Connecter à un serveur", tableName: "Account"), tag: nil,
                            lines: [
                                Text(
                                    "Le serveur Belay que quelqu’un héberge pour toi, ou que tu héberges toi-même.",
                                    tableName: "Account")
                            ],
                            blue: false)
                    }
                    .buttonStyle(PressCard())
                    .accessibilityIdentifier("welcome-server")
                }
                .padding(.horizontal, 20)
                .padding(.top, 36)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background { Wall() }
            .toolbarVisibility(.hidden, for: .navigationBar)
            .navigationDestination(for: Step.self) { _ in SignInView(account: account) }
        }
        .onAppear {
            if path.isEmpty, !account.lastAddress.isEmpty { path = [.signIn] }
        }
        // The account was deleted from another device or the web: its copy here is gone.
        .alert(
            Text("Compte supprimé", tableName: "Account"),
            isPresented: Binding(get: { account.deletedElsewhere }, set: { account.deletedElsewhere = $0 })
        ) {
            Button(role: .cancel) {} label: { Text("OK", tableName: "Account") }
        } message: {
            Text("Ce compte a été supprimé\u{202F}: ses données ont été effacées de cet appareil.", tableName: "Account")
        }
    }
}

/// A whole card as one button; the recommended one holds the screen's blue in its tile.
private struct ChoiceCard: View {
    let symbol: String
    let title: Text
    let tag: Text?
    let lines: [Text]
    let blue: Bool
    @ScaledMetric(relativeTo: .title3) private var tile: CGFloat = 44
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(blue ? Color.onMark : Color.ink)
                    .frame(width: tile, height: tile)
                    .background(blue ? Color.mark : Color.track, in: .rect(cornerRadius: 12))
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.muted)
                    .accessibilityHidden(true)
            }
            // The tag goes under the title at the accessibility sizes. One layout, not ViewThatFits:
            // the branch it leaves out stays in the tree, clipped, and the audit reports it.
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
            layout { heading }
            ForEach(lines.indices, id: \.self) { index in
                lines[index]
                    .font(.subheadline)
                    .foregroundStyle(.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface, in: .rect(cornerRadius: 22))
        .contentShape(.rect(cornerRadius: 22))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var heading: some View {
        title.font(.title3.weight(.semibold)).foregroundStyle(.ink).fixedSize(horizontal: false, vertical: true)
        if let tag {
            tag
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.ink)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.track, in: .capsule)
        }
    }
}

/// The press tint of a whole card.
private struct PressCard: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
