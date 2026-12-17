import CBOR
import CryptoKit
import Foundation
import JobEngine
import MediaIngestion
import SharedModels
import StorageEngine
import Testing
import Vapor
import VaporTesting
import WebAuthn
@testable import ServerCore

private struct Ceremony<Options: Decodable>: Decodable {
    let ceremony: UUID
    let options: Options
}
private struct SignedReply<Credential: Encodable>: Encodable {
    let ceremony: UUID
    let credential: Credential
}

@Test func proxiedHostnameRequiresHttpsAndSignInWhileRoutedLANStillWorks() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let code = root.appendingPathComponent("recovery")
    try Data("synthetic-test-owner-recovery-code".utf8).write(to: code)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: code.path)
    var config = ServerConfiguration()
    config.storagePath = root.path
    config.webRoot = root.appendingPathComponent("web").path
    let auth = root.appendingPathComponent("web/auth")
    try FileManager.default.createDirectory(at: auth, withIntermediateDirectories: true)
    try Data("/* public appearance fixture */".utf8).write(to: auth.appendingPathComponent("sign-in.css"))
    try Data("/* protected fixture */".utf8).write(to: auth.appendingPathComponent("private.css"))
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    let host = "highlighter.example.test"
    let settings = PhoneAccessConfiguration(address: "auto", port: 8798, passwordPath: code.path, proxyHostname: host)
    try settings.validate(localPort: config.port)
    let phone = try PhoneAccess(settings: settings, webRoot: config.webRoot, addresses: ["192.168.2.8"])
    let app = try await Application.make(.testing)

    func send(_ method: HTTPMethod, _ path: String, _ headers: HTTPHeaders, peer: String = "127.0.0.1",
              body: String? = nil) async throws -> Response {
        let request = Request(application: app, method: method, url: URI(string: path), headers: headers,
            collectedBody: body.map { ByteBuffer(string: $0) },
            remoteAddress: try .init(ipAddress: peer, port: 51900), on: app.eventLoopGroup.next())
        return try await app.responder.respond(to: request).get()
    }

    do {
        try configure(app, configuration: config, store: store, ingestor: FolderIngestor(store: store, configuration: config),
                      worker: JobWorker(store: store) { _ in }, phone: phone)
        try await app.asyncBoot()
        let origin = "https://\(host)"
        var headers: HTTPHeaders = ["Host": host, "X-Forwarded-Proto": "https"]
        let page = try await send(.GET, "/", headers)
        #expect(page.status == .ok)
        #expect(page.body.string?.contains("Sign in with a passkey") == true)
        #expect(page.body.string?.contains("/auth/sign-in.css") == true)
        #expect(try await send(.GET, "/auth/sign-in.css", headers).status == .ok)
        #expect(try await send(.GET, "/auth/private.css", headers).status == .unauthorized)
        #expect(page.headers.first(name: .cacheControl) == "private, no-store")
        #expect(try await send(.GET, "/api/v1/library", headers).status == .unauthorized)
        #expect(try await send(.GET, "/api/v1/library", ["Host": host]).status == .forbidden)
        #expect(try await send(.GET, "/", headers, peer: "192.168.1.50").status == .forbidden)
        let lanHeaders: HTTPHeaders = ["Host": "192.168.2.8:8798"]
        #expect(try await send(.GET, "/api/v1/library", lanHeaders).status == .forbidden)
        #expect(try await send(.GET, "/api/v1/library", lanHeaders, peer: "10.1.2.3").status == .ok)

        headers.replaceOrAdd(name: .origin, value: "https://other.example.test")
        headers.replaceOrAdd(name: .contentType, value: "application/json")
        let options = "/phone/passkeys/sign-in/options"
        #expect(try await send(.POST, options, headers, body: "{}").status == .forbidden)
        headers.replaceOrAdd(name: .origin, value: origin)
        let challenge = try await send(.POST, options, headers, body: "{}")
        #expect(challenge.status == .ok)
        #expect(try challenge.content.decode(Ceremony<PublicKeyCredentialRequestOptions>.self).options.relyingPartyID == host)
        let login = try await send(.POST, "/phone/sign-in", headers, body: #"{"password":"synthetic-test-owner-recovery-code"}"#)
        #expect(login.status == .seeOther)
        let cookie = try #require(login.cookies["__Host-highlighter"])
        #expect(cookie.isSecure && cookie.isHTTPOnly)
        headers.replaceOrAdd(name: .cookie, value: "__Host-highlighter=\(cookie.string)")
        #expect(try await send(.GET, "/api/v1/library", headers).status == .ok)
        #expect(try await send(.GET, "/api/v1/access/accounts", headers).status == .notFound)
        let changes = #"{"stabilitySeconds":20,"scanIntervalSeconds":60,"automaticHighlights":false}"#
        #expect(try await send(.PUT, "/api/v1/settings/folder-processing", headers, body: changes).status == .ok)
        #expect(try await send(.PUT, "/api/v1/settings/instances", headers, body: #"{"role":"child"}"#).status == .ok)
        let issued = try await send(.POST, "/api/v1/settings/instances/key", headers)
        let key = try #require(issued.content.decode([String: String].self)["key"])
        let sharing: HTTPHeaders = ["Host": host, "X-Forwarded-Proto": "https", "Authorization": "Bearer " + key]
        let manifest = "/api/v1/instance-share/session?start=1000&end=2000&dateBasis=recorded"
        #expect(try await send(.GET, manifest, sharing).status == .ok)
        #expect(try await send(.GET, "/api/v1/library", sharing).status == .unauthorized)
        #expect(try await send(.GET, "/api/v1/logs", sharing).status == .unauthorized)
        let instanceStatus = try await send(.GET, "/api/v1/settings/instances", headers)
        #expect(instanceStatus.body.string?.contains(key) == false)
        #expect(try await send(.GET, "/api/v1/logs", headers).status == .ok)
        try await app.asyncShutdown()
    } catch {
        try await app.asyncShutdown()
        throw error
    }
}

@Test func passkeyInviteAndSignInVerifyTheHostRoleAndRevocation() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let certificate = root.appendingPathComponent("certificate.pem").path
    let keyFile = root.appendingPathComponent("tls-key.pem").path
    let code = root.appendingPathComponent("recovery")
    try Data("synthetic-test-owner-recovery-code".utf8).write(to: code)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: code.path)
    let openssl = Process()
    openssl.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
    openssl.arguments = ["req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
                         "-nodes", "-days", "1", "-subj", "/CN=fixture.home.arpa", "-keyout", keyFile, "-out", certificate]
    openssl.standardOutput = FileHandle.nullDevice
    openssl.standardError = FileHandle.nullDevice
    try openssl.run()
    openssl.waitUntilExit()
    try #require(openssl.terminationStatus == 0)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile)

    let host = "fixture.home.arpa"
    let authority = host + ":8798"
    let origin = "https://" + authority
    let store = try LibraryStore(path: root.appendingPathComponent("library.sqlite").path)
    var config = ServerConfiguration()
    config.storagePath = root.path
    config.webRoot = root.appendingPathComponent("web").path
    let phone = try PhoneAccess(settings: .init(address: "192.168.1.51", port: 8798, requireAuthentication: true,
        certificatePath: certificate, privateKeyPath: keyFile, passwordPath: code.path, passkeyHost: host), webRoot: config.webRoot)
    let network = NetworkAccessControl(status: {
        NetworkAccessStatus(settings: .init(enabled: true, requireAuthentication: true), urls: [origin], httpsAvailable: true, passkeyURL: origin)
    }, update: { _ in throw Abort(.notImplemented) })
    let local = try await Application.make(.testing)
    let remote = try await Application.make(.testing)
    let ingestion = FolderIngestor(store: store, configuration: config)
    let worker = JobWorker(store: store) { _ in }
    do {
        try configure(local, configuration: config, store: store, ingestor: ingestion, worker: worker, network: network)
        try configure(remote, configuration: config, store: store, ingestor: ingestion, worker: worker, phone: phone, network: network)
        let localHeaders: HTTPHeaders = ["Host": "127.0.0.1:8797", "Content-Type": "application/json"]
        let secureHeaders: HTTPHeaders = ["Host": authority, "Origin": origin, "Content-Type": "application/json"]
        let accountRoute = "/api/v1/access/accounts"
        let enrollment = "/phone/passkeys/enroll/"
        let authentication = "/phone/passkeys/sign-in/"
        let inviteResponse = try await local.testing().sendRequest(.POST, accountRoute, headers: localHeaders,
            body: ByteBuffer(string: #"{"name":"Fixture Viewer","role":"viewer"}"#))
        let invitation = try inviteResponse.content.decode(AccountInvitation.self)
        let token = try #require(invitation.url.split(separator: "=").last)
        #expect(invitation.url.hasPrefix(origin + "/phone/enroll#invite="))
        let anonymous = try await remote.testing().sendRequest(.GET, "/api/v1/status", headers: secureHeaders)
        #expect(anonymous.status == .unauthorized)
        let loginPage = try await remote.testing().sendRequest(.GET, "/", headers: secureHeaders)
        #expect(loginPage.body.string.contains("Sign in with a passkey"))
        let numericIP = try await remote.testing().sendRequest(.POST, authentication + "options",
            headers: ["Host": "192.168.1.51:8798", "Origin": "https://192.168.1.51:8798"])
        #expect(numericIP.status == .notFound)
        let wrongOrigin = try await remote.testing().sendRequest(.POST, authentication + "options",
            headers: ["Host": authority, "Origin": "https://other.home.arpa:8798"])
        #expect(wrongOrigin.status == .forbidden)

        let inviteJSON = ByteBuffer(string: "{\"invite\":\"\(token)\"}")
        let options = try await remote.testing().sendRequest(.POST, enrollment + "options", headers: secureHeaders, body: inviteJSON)
            .content.decode(Ceremony<PublicKeyCredentialCreationOptions>.self)

        // A synthetic software authenticator for the test. No physical passkey is enrolled.
        let signer = CryptoKit.P256.Signing.PrivateKey()
        let publicKey = Array(signer.publicKey.x963Representation.dropFirst())
        let cose = CBOR.map([
            .unsignedInt(1): .unsignedInt(2), .unsignedInt(3): .negativeInt(6), .negativeInt(0): .unsignedInt(1),
            .negativeInt(1): .byteString(Array(publicKey.prefix(32))), .negativeInt(2): .byteString(Array(publicKey.suffix(32))),
        ]).encode()
        let identifier = Array(repeating: UInt8(42), count: 32)
        let encodedID = identifier.base64URLEncodedString()
        let rpHash = Array(CryptoKit.SHA256.hash(data: Data(host.utf8)))
        let registrationData = rpHash + [0x45, 0, 0, 0, 0] + Array(repeating: 0, count: 16) + [0, 32] + identifier + cose
        let attestation = CBOR.map([
            .textString("fmt"): .textString("none"), .textString("attStmt"): .map([:]),
            .textString("authData"): .byteString(registrationData),
        ]).encode()
        func client(_ type: String, _ challenge: [UInt8], origin: String) throws -> [UInt8] {
            Array(try JSONSerialization.data(withJSONObject: ["type": type, "challenge": challenge.base64URLEncodedString().asString(),
                                                                "origin": origin, "crossOrigin": false]))
        }
        let attestationResponse = AuthenticatorAttestationResponse(
            clientDataJSON: try client("webauthn.create", options.options.challenge, origin: origin), attestationObject: attestation)
        let registration = RegistrationCredential(id: encodedID, type: .publicKey, rawID: identifier, attestationResponse: attestationResponse)
        let enrollmentBody = ByteBuffer(data: try JSONEncoder().encode(SignedReply(ceremony: options.ceremony, credential: registration)))
        let registered = try await remote.testing().sendRequest(.POST, enrollment + "finish", headers: secureHeaders, body: enrollmentBody)
        try #require(registered.status == .noContent)
        let registeredCookie = try #require(registered.headers.first(name: .setCookie))
        #expect(registeredCookie.contains("Secure"))
        #expect(registeredCookie.contains("HttpOnly"))
        #expect(registeredCookie.contains("SameSite=Strict"))
        #expect(try await remote.testing().sendRequest(.POST, enrollment + "options", headers: secureHeaders, body: inviteJSON).status == .unauthorized)

        let opts = try await remote.testing().sendRequest(.POST, authentication + "options", headers: secureHeaders)
            .content.decode(Ceremony<PublicKeyCredentialRequestOptions>.self)
        let assertionData = rpHash + [0x05, 0, 0, 0, 1]
        let assertionClient = try client("webauthn.get", opts.options.challenge, origin: origin)
        let signature = try signer.signature(for: Data(assertionData + CryptoKit.SHA256.hash(data: Data(assertionClient))))
        let response = AuthenticatorAssertionResponse(clientDataJSON: assertionClient, authenticatorData: assertionData,
            signature: Array(signature.derRepresentation), userHandle: options.options.user.id, attestationObject: nil)
        let assertion = AuthenticationCredential(id: encodedID, rawID: identifier, response: response,
                                                  authenticatorAttachment: nil, type: .publicKey)
        let loginBody = ByteBuffer(data: try JSONEncoder().encode(SignedReply(ceremony: opts.ceremony, credential: assertion)))
        let signedIn = try await remote.testing().sendRequest(.POST, authentication + "finish", headers: secureHeaders, body: loginBody)
        try #require(signedIn.status == .noContent)
        #expect(try await remote.testing().sendRequest(.POST, authentication + "finish", headers: secureHeaders, body: loginBody).status == .unauthorized)
        let cookie = try #require(signedIn.headers.first(name: .setCookie)?.split(separator: ";").first)
        var viewer = secureHeaders
        viewer.add(name: .cookie, value: String(cookie))
        let status = try await remote.testing().sendRequest(.GET, "/api/v1/status", headers: viewer)
            .content.decode(ServerStatus.self)
        #expect(status.canManageSettings == false)
        #expect(try await remote.testing().sendRequest(.POST, "/api/v1/scan", headers: viewer).status == .forbidden)
        #expect(try await remote.testing().sendRequest(.GET, accountRoute, headers: viewer).status == .notFound)
        let account = try #require(await store.accessAccounts().first)
        #expect(account.passkeyCount == 1)
        let accountPath = accountRoute + "/" + account.id.uuidString
        let administrator = ByteBuffer(string: #"{"role":"administrator"}"#)
        let playback = ByteBuffer(string: #"{"role":"viewer"}"#)
        #expect(try await local.testing().sendRequest(.PATCH, accountPath, headers: localHeaders, body: administrator).status == .noContent)
        let promoted = try await remote.testing().sendRequest(.GET, "/api/v1/status", headers: viewer).content.decode(ServerStatus.self)
        #expect(promoted.canManageSettings == true)
        #expect(try await remote.testing().sendRequest(.PATCH, accountPath, headers: viewer, body: playback).status == .notFound)
        let settings = "/api/v1/settings/folder-processing"
        let processing = ByteBuffer(string: #"{"stabilitySeconds":20,"scanIntervalSeconds":60,"automaticHighlights":false}"#)
        #expect(try await remote.testing().sendRequest(.PUT, settings, headers: viewer, body: processing).status == .ok)
        #expect(try await local.testing().sendRequest(.PATCH, accountPath, headers: localHeaders, body: playback).status == .noContent)
        #expect(try await remote.testing().sendRequest(.PUT, settings, headers: viewer, body: processing).status == .forbidden)
        #expect(try await remote.testing().sendRequest(.GET, "/api/v1/library", headers: viewer).status == .ok)
        let demoted = try #require(await store.accessAccounts().first)
        #expect(demoted.id == account.id && demoted.passkeyCount == 1 && demoted.account.role == .viewer)
        #expect(try await local.testing().sendRequest(.DELETE, accountPath, headers: localHeaders).status == .noContent)
        #expect(try await local.testing().sendRequest(.PATCH, accountPath, headers: localHeaders, body: administrator).status == .notFound)
        #expect(try await remote.testing().sendRequest(.GET, "/api/v1/status", headers: viewer).status == .unauthorized)
        #expect(try await store.storedPasskey(encodedID.asString()) == nil)
        try await remote.asyncShutdown()
        try await local.asyncShutdown()
    } catch {
        try? await remote.asyncShutdown()
        try? await local.asyncShutdown()
        throw error
    }
}
