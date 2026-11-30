import BelayCore
import os
import SwiftUI

/// « Connecter à un serveur » in local mode: the address, the instance's notice, its sign-in, then
/// what this iPhone would send and what the account already holds, and « Envoyer ». Leaving before
/// « Envoyer », or any step failing, ends the session the sign-in opened: nothing else changes.
@MainActor @Observable
final class AttachFlow {
    enum Step: Equatable {
        /// A séance is open: said before the address, nothing asked.
        case busy
        case address
        /// Signed in: the account pulled, then the preview counted.
        case preparing
        case preview(AttachPlan)
        /// Changes the server holds, out of how many.
        case sending(sent: Int, total: Int)
        /// A séance opened meanwhile: the attach waits for its end.
        case waiting
        case refused([AttachRefusal])
        /// Offline or failing: the next launch goes on.
        case later
        /// The notice, the sign-in or the account stopped it: nothing left this phone.
        case nothingSent
        case done
    }

    private(set) var step: Step
    /// Why the address was not taken, or why the sign-in did not end.
    private(set) var addressProblem: InstanceError?
    private(set) var signInFailure: SignInFailure?
    /// The address is being checked or the sign-in is open.
    private(set) var checking = false
    private(set) var instance: Instance?

    private unowned let account: AccountModel
    private let local: LocalAccount
    private var attach: Attach?
    private var userId: String?
    private var consent: AttachConsent?

    private static let log = Logger(subsystem: "cloud.libresoftware.belay", category: "attach")

    init(account: AccountModel, local: LocalAccount, busy: Bool) {
        self.account = account
        self.local = local
        step = busy ? .busy : .address
    }

    /// The host the screens name.
    var host: String { instance?.origin.host() ?? "" }

    /// Changes are going out or the finish holds the store: nothing may leave the screen.
    var running: Bool {
        if case .sending = step { true } else { false }
    }

    func submit(_ address: String) async {
        guard !checking, step == .address else { return }
        checking = true
        addressProblem = nil
        signInFailure = nil
        switch await account.checkAddress(address) {
        case .failure(let problem):
            addressProblem = problem
        case .success(let checked):
            instance = checked
            await account.askAttachConsent(at: checked)
        }
        checking = false
    }

    /// « Refuser » on the notice: back to the address, nothing kept.
    func refused() {
        instance = nil
    }

    /// « J'accepte »: the instance's sign-in, then the account named, the consent recorded, the
    /// account pulled and the preview counted.
    func signIn(at instance: Instance) async {
        guard step == .address else { return }
        checking = true
        defer { checking = false }
        switch await account.authorizeAttach(at: instance) {
        case .failure(let failure):
            signInFailure = failure
            return
        case .success:
            break
        }
        let attach = account.makeAttach(at: instance)
        self.attach = attach
        step = .preparing
        guard case .success(let me) = await attach.identity() else { return await stop(.later) }
        account.rememberForAttach(me)
        userId = me.id
        guard let recorded = await attach.recordConsent(userId: me.id, keeper: account.consentKeeper) else {
            return await stop(.nothingSent)
        }
        consent = recorded
        if let stop = await attach.openPreview(userId: me.id) {
            return await self.stop([.offline, .failed].contains(stop) ? .later : .nothingSent)
        }
        do {
            guard let store = account.store else { return await stop(.later) }
            step = .preview(try attach.plan(local: store, userId: me.id))
        } catch {
            Self.log.error("attach preview not counted: \(String(describing: error), privacy: .public)")
            await stop(.later)
        }
    }

    /// A step before « Envoyer » failed: the session ends, the earlier address stays.
    private func stop(_ outcome: Step) async {
        if let attach, let userId { await attach.cancel(userId: userId) } else { await attach?.endSession() }
        step = outcome
    }

    /// « Envoyer », « Réessayer maintenant », or « Abandonner ces saisies » once confirmed.
    func send(abandoning: Bool = false) async {
        guard let attach, let instance, let userId, !running else { return }
        step = .sending(sent: 0, total: 0)
        let result = await account.runAttach(
            attach, at: instance, userId: userId, consent: consent, abandoning: abandoning,
            progress: { [weak self] sent, total in
                Task { @MainActor in
                    guard let self, case .sending = self.step else { return }
                    self.step = .sending(sent: sent, total: total)
                }
            })
        switch result {
        case .done: step = .done
        case .busy: step = .waiting
        case .refused(let held): step = .refused(held)
        case .stopped(.offline), .stopped(.failed): step = .later
        case .stopped: step = .nothingSent
        }
    }

    /// « Pas maintenant », the ✕, « Les garder sur ce téléphone »: the session ends and the
    /// screen goes. After a stop that resumes at the next launch, the session stays for it.
    func leave() {
        guard !running else { return }
        let ends: Bool
        switch step {
        case .later, .waiting, .done, .nothingSent, .busy: ends = false
        case .address, .preparing, .preview, .refused, .sending: ends = true
        }
        let (attach, userId) = (attach, userId)
        account.closeAttach()
        guard ends, let attach else { return }
        Task {
            if let userId { await attach.cancel(userId: userId) } else { await attach.endSession() }
        }
    }
}
