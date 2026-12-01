import Foundation
import Synchronization
import Testing

@testable import BelayCore

/// A server that answers from a closure and remembers what it was asked.
private final class FakeServer: HTTPClient, @unchecked Sendable {
  typealias Answer = @Sendable (URLRequest) throws -> (Int, Data)
  private let answer: Answer
  private let lock = NSLock()
  private var seen: [URLRequest] = []

  init(_ answer: @escaping Answer) { self.answer = answer }

  convenience init(status: Int, json: String) {
    self.init { _ in (status, Data(json.utf8)) }
  }

  convenience init(throwing error: Error) {
    self.init { _ in throw error }
  }

  var requests: [URLRequest] { lock.withLock { seen } }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    lock.withLock { seen.append(request) }
    let (status, data) = try answer(request)
    let response = HTTPURLResponse(
      url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    return (data, response)
  }
}

/// An instance's answer, at this build's contract version unless told another.
private func answer(api: String = "\(Bounds.apiVersion)", origin: String = "https://belay.example.org")
  -> String
{
  #"{"app":"belay","api":\#(api),"origin":"\#(origin)"}"#
}

private let belay = answer()
/// Address check, PKCE, the sheet's callback, the code exchange and the session calls.
@Suite enum SignInTests {}

private let instance = Instance(uncheckedOrigin: URL(string: "https://belay.example.org")!)

extension SignInTests {
  @Suite struct AddressCheck {
    @Test func acceptsABelayAnswerOverHTTPSAndAsksAtTheRoot() async throws {
      let server = FakeServer(status: 200, json: belay)
      let result = await Instance.check("  belay.example.org/seances  ", using: server)
      #expect(result == .success(instance))
      let request = try #require(server.requests.first)
      #expect(request.url?.absoluteString == "https://belay.example.org/api/instance")
      #expect(request.timeoutInterval == 10)
    }

    @Test func takesTheOriginTheInstanceSaysItIsServedAt() async {
      let server = FakeServer(status: 200, json: belay)
      let result = await Instance.check("https://www.example.org", using: server)
      #expect(result == .success(instance))
    }

    @Test func refusesPlainHTTPToAnotherMachine() async {
      let server = FakeServer(status: 200, json: belay)
      let result = await Instance.check("http://belay.example.org", using: server, allowsLoopback: true)
      #expect(result == .failure(.insecure))
      #expect(server.requests.isEmpty)
    }

    @Test func refusesPlainHTTPToThisMachineOutsideADebugBuild() async {
      let server = FakeServer(status: 200, json: answer(origin: "http://localhost:3000"))
      let refused = await Instance.check("http://localhost:3000", using: server, allowsLoopback: false)
      #expect(refused == .failure(.insecure))
      let accepted = await Instance.check("http://localhost:3000", using: server, allowsLoopback: true)
      #expect(accepted.map(\.origin.absoluteString) == .success("http://localhost:3000"))
    }

    @Test(arguments: ["", "   ", "ftp://belay.example.org", "https://ana:secret@belay.example.org"])
    func refusesWhatIsNotAnAddress(_ address: String) async {
      let server = FakeServer(status: 200, json: belay)
      #expect(await Instance.check(address, using: server) == .failure(.invalid))
    }

    @Test(arguments: [
      (200, #"{"app":"other","api":\#(Bounds.apiVersion),"origin":"https://belay.example.org"}"#),
      (200, #"{"app":"belay","api":\#(Bounds.apiVersion)}"#),
      (200, answer(origin: "http://belay.example.org")),
      (200, answer(origin: "https://belay.example.org/app")),
      (200, "<html></html>"),
      (404, belay),
    ])
    func refusesAnAnswerThatIsNotBelay(_ status: Int, _ body: String) async {
      let server = FakeServer(status: status, json: body)
      #expect(await Instance.check("belay.example.org", using: server) == .failure(.notBelay))
    }

    @Test(arguments: [
      (Bounds.apiVersion - 1, InstanceError.instanceBehind),
      (Bounds.apiVersion + 1, .instanceAhead),
    ])
    func refusesAnInstanceOfAnotherVersion(_ api: Int, _ error: InstanceError) async {
      let server = FakeServer(status: 200, json: answer(api: "\(api)"))
      #expect(await Instance.check("belay.example.org", using: server) == .failure(error))
    }

    @Test func placesAVersionAgainstThisBuilds() {
      let ours = Double(Bounds.apiVersion)
      #expect(VersionAnswer(api: ours) == .same)
      #expect(VersionAnswer(api: ours + 1) == .instanceAhead)
      #expect(VersionAnswer(api: ours, against: Bounds.apiVersion + 1) == .instanceBehind)
      #expect(VersionAnswer(api: 0) == .instanceBehind)
      #expect(VersionAnswer(api: -1) == .instanceBehind)
    }

    @Test func anInstanceAnsweringZeroIsRefusedAsBehind() async {
      let server = FakeServer(status: 200, json: answer(api: "0"))
      #expect(await Instance.check("belay.example.org", using: server) == .failure(.instanceBehind))
    }

    @Test(arguments: [(1, InstanceError.instanceBehind), (3, .instanceAhead)])
    func refusesBothOtherVersionsAgainstALaterBuild(_ api: Int, _ error: InstanceError) async {
      let server = FakeServer(status: 200, json: answer(api: "\(api)"))
      let result = await Instance.check("belay.example.org", using: server, ours: 2)
      #expect(result == .failure(error))
    }

    @Test func anInstanceAnsweringOneIsBehind() async {
      let server = FakeServer(status: 200, json: answer(api: "1"))
      #expect(await Instance.check("belay.example.org", using: server) == .failure(.instanceBehind))
      #expect(await Instance.version(at: instance, using: server) == .instanceBehind)
    }

    @Test func takesAnInstanceOfThisVersion() async {
      let server = FakeServer(status: 200, json: answer())
      #expect(await Instance.check("belay.example.org", using: server) == .success(instance))
      #expect(await Instance.version(at: instance, using: server) == .same)
    }

    @Test(arguments: ["\(Bounds.apiVersion).5", "\(Double(Bounds.apiVersion) + 0.001)", "\"1\""])
    func aVersionThatIsNotAnIntegerIsNotBelay(_ api: String) async {
      let server = FakeServer(status: 200, json: answer(api: api))
      #expect(await Instance.check("belay.example.org", using: server) == .failure(.notBelay))
      #expect(await Instance.version(at: instance, using: server) == nil)
    }

    @Test func readsTheVersionWithoutASessionAndOnlyFromABelayAnswer() async throws {
      let ahead = FakeServer(status: 200, json: answer(api: "\(Bounds.apiVersion + 1)"))
      #expect(await Instance.version(at: instance, using: ahead) == .instanceAhead)
      let request = try #require(ahead.requests.first)
      #expect(request.url?.absoluteString == "https://belay.example.org/api/instance")
      #expect(request.httpMethod == "GET")
      #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
      #expect(await Instance.version(at: instance, using: FakeServer(status: 500, json: "")) == nil)
      let down = FakeServer(throwing: URLError(.timedOut))
      #expect(await Instance.version(at: instance, using: down) == nil)
    }

    @Test func theSyncsProbeAsksTheInstanceOnceWithoutASession() async throws {
      let ahead = FakeServer(status: 200, json: answer(api: "\(Bounds.apiVersion + 1)"))
      #expect(await HTTPVersionProbe(instance: instance, client: ahead).version() == .instanceAhead)
      #expect(ahead.requests.count == 1)
      let request = try #require(ahead.requests.first)
      #expect(request.url?.absoluteString == "https://belay.example.org/api/instance")
      #expect(request.httpMethod == "GET")
      #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func saysATimeoutIsUnreachable() async {
      let server = FakeServer(throwing: URLError(.timedOut))
      #expect(await Instance.check("belay.example.org", using: server) == .failure(.unreachable))
    }

    @Test func saysNoNetworkIsOffline() async {
      let server = FakeServer(throwing: URLError(.notConnectedToInternet))
      #expect(await Instance.check("belay.example.org", using: server) == .failure(.offline))
    }

    @Test func readsAStoredOriginOnlyWhenItIsOne() {
      #expect(Instance(storedOrigin: "https://belay.example.org") == instance)
      #expect(Instance(storedOrigin: "https://belay.example.org/app") == nil)
      #expect(Instance(storedOrigin: "http://belay.example.org", allowsLoopback: true) == nil)
      #expect(Instance(storedOrigin: "garbage") == nil)
    }
  }
}

extension SignInTests {
  @Suite struct Verifier {
    // RFC 7636, appendix B. The web's challengeOf computes the same S256: SHA-256, then base64url
    // without padding.
    @Test func computesTheRFCChallenge() {
      #expect(
        PKCE.challenge(of: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
          == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func makesAFreshURLSafeVerifierOf32Bytes() {
      let one = PKCE.verifier()
      let two = PKCE.verifier()
      #expect(one.count == 43)
      #expect(one != two)
      #expect(one.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    }
  }
}

extension SignInTests {
  @Suite struct Flow {
    @Test func opensTheInstancesNativeStartWithTheChallenge() {
      let url = SignInFlow.startURL(instance, challenge: "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
      #expect(
        url.absoluteString
          == "https://belay.example.org/auth/native/start?challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func readsTheCodeFromTheCallback() {
      #expect(SignInFlow.callback(URL(string: "belay://auth?code=abc123")!) == .success("abc123"))
    }

    @Test func refusesACallbackOnAnotherScheme() {
      #expect(SignInFlow.callback(URL(string: "https://auth?code=abc123")!) == .failure(.failed))
    }

    @Test(arguments: [
      ("unavailable", SignInFailure.unavailable), ("expired", .expired), ("failed", .failed),
      ("denied", .denied), ("cancelled", .failed), ("something_new", .failed),
    ])
    func readsEachReason(_ reason: String, _ failure: SignInFailure) {
      #expect(SignInFlow.callback(URL(string: "belay://auth?error=\(reason)")!) == .failure(failure))
    }

    @Test func refusesACallbackWithoutACode() {
      #expect(SignInFlow.callback(URL(string: "belay://auth")!) == .failure(.failed))
    }

    @Test func exchangesTheCodeAndVerifierForAToken() async throws {
      let server = FakeServer(status: 200, json: #"{"token":"t0k3n"}"#)
      let result = await SignInFlow.exchange(code: "c", verifier: "v", at: instance, using: server)
      #expect(result == .success("t0k3n"))
      let request = try #require(server.requests.first)
      #expect(request.url?.absoluteString == "https://belay.example.org/auth/native/token")
      #expect(request.httpMethod == "POST")
      #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
      let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: String]
      #expect(body == ["code": "c", "verifier": "v"])
    }

    @Test(arguments: [
      (400, #"{"error":"invalid_grant"}"#, SignInFailure.expired),
      (500, #"{"error":"server_error"}"#, .failed),
      (200, #"{}"#, .failed),
      (200, #"{"token":42}"#, .failed),
      (200, "not json", .failed),
    ])
    func mapsARefusedExchange(_ status: Int, _ body: String, _ failure: SignInFailure) async {
      let server = FakeServer(status: status, json: body)
      let result = await SignInFlow.exchange(code: "c", verifier: "v", at: instance, using: server)
      #expect(result == .failure(failure))
    }

    @Test func saysANetworkErrorIsUnavailable() async {
      let server = FakeServer(throwing: URLError(.networkConnectionLost))
      let result = await SignInFlow.exchange(code: "c", verifier: "v", at: instance, using: server)
      #expect(result == .failure(.unavailable))
    }
  }
}

extension SignInTests {
  @Suite struct Session {
    @Test func readsWhoTheTokenBelongsTo() async throws {
      let server = FakeServer(status: 200, json: #"{"id":"u1","displayName":"Ana","media":false}"#)
      let result = await me(token: "t0k3n", at: instance, using: server)
      #expect(result == .success(Me(id: "u1", displayName: "Ana")))
      let request = try #require(server.requests.first)
      #expect(request.url?.absoluteString == "https://belay.example.org/api/me")
      #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t0k3n")
    }

    @Test(arguments: [401, 403])
    func saysTheTokenIsRefusedOnlyWhenTheInstanceSaysSo(_ status: Int) async {
      let refused = FakeServer(status: status, json: #"{"error":"unauthenticated"}"#)
      #expect(await me(token: "t", at: instance, using: refused) == .failure(.failed))
    }

    @Test(arguments: [500, 502, 503])
    func keepsTheTokenWhenTheInstanceFails(_ status: Int) async {
      let failing = FakeServer(status: status, json: #"{"error":"server_error"}"#)
      #expect(await me(token: "t", at: instance, using: failing) == .failure(.unavailable))
    }

    @Test func keepsTheTokenWhenTheInstanceDoesNotAnswerInTime() async {
      let slow = FakeServer(throwing: URLError(.timedOut))
      #expect(await me(token: "t", at: instance, using: slow) == .failure(.unavailable))
    }

    @Test func keepsTheTokenWithoutANetwork() async {
      let offline = FakeServer(throwing: URLError(.notConnectedToInternet))
      #expect(await me(token: "t", at: instance, using: offline) == .failure(.unavailable))
    }

    // A captive portal answers 200 with its own page: the instance was never reached.
    @Test func keepsTheTokenWhenSomethingElseAnswers() async {
      let portal = FakeServer(status: 200, json: "<html><body>Wi-Fi login</body></html>")
      #expect(await me(token: "t", at: instance, using: portal) == .failure(.unavailable))
    }

    @Test func endsTheSessionWithTheBearer() async throws {
      let server = FakeServer(status: 200, json: #"{"redirectTo":"https://belay.example.org/"}"#)
      await logout(token: "t0k3n", at: instance, using: server)
      let request = try #require(server.requests.first)
      #expect(request.url?.absoluteString == "https://belay.example.org/auth/logout")
      #expect(request.httpMethod == "POST")
      #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t0k3n")
      // JSON, as the web sends it: the server's cross-site guard stops form posts only.
      #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test func logoutIgnoresAFailure() async {
      await logout(token: "t", at: instance, using: FakeServer(throwing: URLError(.timedOut)))
      await logout(token: "t", at: instance, using: FakeServer(status: 500, json: "{}"))
    }
  }
}

extension SignInTests {
  /// Signing in again over an expired session: the sheet, the exchange and whose the token is,
  /// with nothing kept touched, so the open account stays as it is until all of it succeeds.
  @Suite struct Renewal {
    /// The instance's three answers along a renewal; `me` decides the last one.
    private func server(me: @escaping @Sendable () throws -> (Int, Data)) -> FakeServer {
      FakeServer { request in
        switch request.url?.path {
        case "/auth/native/token": (200, Data(#"{"token":"n3w"}"#.utf8))
        case "/api/me": try me()
        default: (204, Data())
        }
      }
    }

    private let named: @Sendable () -> (Int, Data) = {
      (200, Data(#"{"id":"u1","displayName":"Ana"}"#.utf8))
    }

    @Test func givesTheNewTokenAndWhoseItIs() async throws {
      let server = server(me: named)
      let opened = Mutex<[URL]>([])
      let result = await SignInFlow.renew(at: instance, using: server) { url in
        opened.withLock { $0.append(url) }
        return .success(URL(string: "belay://auth?code=c0d3")!)
      }
      #expect(result == .success(SignInFlow.Renewal(token: "n3w", me: Me(id: "u1", displayName: "Ana"))))
      let start = try #require(opened.withLock { $0.first })
      #expect(start.path == "/auth/native/start")
      #expect(server.requests.map(\.url?.path) == ["/auth/native/token", "/api/me"])
      #expect(server.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer n3w")
    }

    @Test func aClosedSheetAsksTheInstanceNothing() async {
      let server = server(me: named)
      let result = await SignInFlow.renew(at: instance, using: server) { _ in .failure(.cancelled) }
      #expect(result == .failure(.cancelled))
      #expect(server.requests.isEmpty)
    }

    @Test func aRefusedExchangeSaysWhy() async {
      let server = FakeServer(status: 400, json: #"{"error":"invalid_grant"}"#)
      let result = await SignInFlow.renew(at: instance, using: server) { _ in
        .success(URL(string: "belay://auth?code=c0d3")!)
      }
      #expect(result == .failure(.expired))
    }

    /// Kept nowhere, a token whose owner the instance did not name is ended: it would otherwise
    /// stay valid on the server with no one able to sign it out.
    @Test(arguments: [false, true])
    func endsATokenWithoutAKnownOwner(_ offline: Bool) async {
      let server = server {
        if offline { throw URLError(.notConnectedToInternet) }
        return (401, Data(#"{"error":"unauthenticated"}"#.utf8))
      }
      let result = await SignInFlow.renew(at: instance, using: server) { _ in
        .success(URL(string: "belay://auth?code=c0d3")!)
      }
      #expect(result == .failure(offline ? .unavailable : .failed))
      let logout = server.requests.last
      #expect(logout?.url?.path == "/auth/logout")
      #expect(logout?.value(forHTTPHeaderField: "Authorization") == "Bearer n3w")
    }

    private let renewal = SignInFlow.Renewal(token: "n3w", me: Me(id: "u1", displayName: "Ana"))

    /// A token refused with a 409 (the queue's account is not the token's) is still valid: once the
    /// new one is kept, the old one is ended, or it would stay open with nothing left to end it.
    @Test func endsTheOldTokenOnceTheNewOneIsKept() async throws {
      let server = FakeServer(status: 204, json: "")
      let askedBeforeKeep = Mutex<Int?>(nil)
      try await SignInFlow.replace("0ld", with: renewal, at: instance, using: server) {
        askedBeforeKeep.withLock { $0 = server.requests.count }
      }
      #expect(askedBeforeKeep.withLock { $0 } == 0)
      #expect(server.requests.map(\.url?.path) == ["/auth/logout"])
      #expect(server.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer 0ld")
    }

    /// A new token the phone failed to keep is the one ended; the old one stays in use.
    @Test func endsTheNewTokenWhenItIsNotKept() async {
      struct NotKept: Error {}
      let server = FakeServer(status: 204, json: "")
      await #expect(throws: NotKept.self) {
        try await SignInFlow.replace("0ld", with: renewal, at: instance, using: server) { throw NotKept() }
      }
      #expect(server.requests.map(\.url?.path) == ["/auth/logout"])
      #expect(server.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer n3w")
    }
  }
}
