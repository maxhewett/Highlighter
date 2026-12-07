import CBOR
import CryptoKit
import Foundation
import SharedModels
import StorageEngine
import Vapor
import WebAuthn

extension AccountDirectory: @retroactive Content {}
extension AccountInvitation: @retroactive Content {}
extension AccessAccountRequest: @retroactive Content {}
extension AccountRoleRequest: @retroactive Content {}

private struct PasskeyOptions<Options: Codable & Sendable>: Content {
    let ceremony: UUID
    let options: Options
}

private struct PasskeyReply<Credential: Codable & Sendable>: Content {
    let ceremony: UUID
    let credential: Credential
}

private struct InvitationInput: Content { let invite: String }
private struct ClientContext: Decodable { let crossOrigin: Bool?; let topOrigin: String? }

private actor PasskeyChallenges {
    enum Purpose {
        case signIn
        case enroll(account: UUID, invitation: String)
    }

    struct Challenge {
        let bytes: [UInt8]
        let purpose: Purpose
        let expires: ContinuousClock.Instant
    }

    private let clock = ContinuousClock()
    private var pending: [UUID: Challenge] = [:]

    func insert(_ bytes: [UInt8], purpose: Purpose) throws -> UUID {
        let now = clock.now
        pending = pending.filter { $0.value.expires > now }
        guard pending.count < 128 else { throw Abort(.tooManyRequests, reason: "Wait two minutes and try again.") }
        let id = UUID()
        pending[id] = Challenge(bytes: bytes, purpose: purpose, expires: now + .seconds(120))
        return id
    }

    func take(_ id: UUID) throws -> Challenge {
        guard let challenge = pending.removeValue(forKey: id), challenge.expires > clock.now else {
            throw Abort(.unauthorized, reason: "This passkey request expired. Try again.")
        }
        return challenge
    }
}

func registerPasskeys(on app: Application, phone: PhoneAccess, store: LibraryStore) {
    guard let host = phone.passkeyHostname, let authority = phone.passkeyAuthority,
          let sessions = phone.sessions else { return }
    let origin = "https://" + authority
    let manager = WebAuthnManager(configuration: .init(relyingPartyID: host, relyingPartyName: "Highlighter",
                                                        relyingPartyOrigin: origin))
    let challenges = PasskeyChallenges()
    let passkeys = app.grouped("phone", "passkeys")
    app.get("phone", "enroll") { _ in PhoneAccess.signInPage(passkeys: true, accessCode: phone.hasAccessCode) }

    passkeys.post("sign-in", "options") { _ async throws -> PasskeyOptions<PublicKeyCredentialRequestOptions> in
        let options = manager.beginAuthentication(timeout: .seconds(90), userVerification: .required)
        let id = try await challenges.insert(options.challenge, purpose: .signIn)
        return PasskeyOptions(ceremony: id, options: options)
    }

    passkeys.post("sign-in", "finish") { req async throws -> Response in
        let input = try req.content.decode(PasskeyReply<AuthenticationCredential>.self)
        let challenge = try await challenges.take(input.ceremony)
        let reply = input.credential
        guard case .signIn = challenge.purpose, validClient(reply.response.clientDataJSON, origin: origin),
              let id = credentialID(bytes: reply.rawID, encoded: reply.id),
              let key = try await store.storedPasskey(id),
              let account = try await store.accessAccount(key.accountID),
              reply.response.userHandle == account.authenticatorHandle else { throw rejectedPasskey() }
        let verified: VerifiedAuthentication
        do {
            verified = try manager.finishAuthentication(credential: reply, expectedChallenge: challenge.bytes,
                credentialPublicKey: key.publicKey, credentialCurrentSignCount: key.signCount, requireUserVerification: true)
        } catch { throw rejectedPasskey() }
        guard let signedIn = try await store.completePasskeySignIn(id, oldCount: key.signCount, newCount: verified.newSignCount) else {
            throw rejectedPasskey()
        }
        let token = await sessions.issue(for: .account(signedIn.id), replacing: PhoneAccess.token(req))
        return PhoneAccess.passkeySession(token)
    }

    passkeys.post("enroll", "options") { req async throws -> PasskeyOptions<PublicKeyCredentialCreationOptions> in
        let invitation = try req.content.decode(InvitationInput.self).invite
        guard invitation.utf8.count == 43,
              let bytes = URLEncodedBase64(invitation).decodedBytes, bytes.count == 32,
              bytes.base64URLEncodedString().asString() == invitation else { throw invalidInvite() }
        let digest = invitationDigest(invitation)
        guard let account = try await store.invitedAccount(digest: digest, now: Date()) else { throw invalidInvite() }
        let options = manager.beginRegistration(
            user: .init(id: account.authenticatorHandle, name: account.name, displayName: account.name),
            timeout: .seconds(90),
            authenticatorSelection: .init(residentKey: .required, userVerification: .required)
        )
        let id = try await challenges.insert(options.challenge, purpose: .enroll(account: account.id, invitation: digest))
        return PasskeyOptions(ceremony: id, options: options)
    }

    passkeys.post("enroll", "finish") { req async throws -> Response in
        let input = try req.content.decode(PasskeyReply<RegistrationCredential>.self)
        let challenge = try await challenges.take(input.ceremony)
        let reply = input.credential
        guard case let .enroll(account, invite) = challenge.purpose,
              try await store.invitedAccount(digest: invite, now: Date())?.id == account else { throw invalidInvite() }
        guard validClient(reply.attestationResponse.clientDataJSON, origin: origin),
              let id = credentialID(bytes: reply.rawID, encoded: reply.id), attestedIDMatches(reply) else {
            throw rejectedPasskey()
        }
        let verified: WebAuthn.Credential
        do {
            verified = try await manager.finishRegistration(challenge: challenge.bytes, credentialCreationData: reply,
                requireUserVerification: true) { _ in try await store.storedPasskey(id) == nil }
        } catch { throw rejectedPasskey() }
        do {
            try await store.enrollPasskey(.init(id: id, accountID: account, publicKey: verified.publicKey,
                                               signCount: verified.signCount), invitation: invite, now: Date())
        } catch PlatformError.invalid { throw invalidInvite() }
        let token = await sessions.issue(for: .account(account), replacing: PhoneAccess.token(req))
        return PhoneAccess.passkeySession(token)
    }
}

func registerAccountManagement(on api: RoutesBuilder, store: LibraryStore, network: NetworkAccessControl?) {
    api.get("access", "accounts") { _ async throws -> AccountDirectory in
        try await AccountDirectory(accounts: store.accessAccounts(), passkeyURL: network?.status().passkeyURL)
    }
    api.post("access", "accounts") { req async throws -> AccountInvitation in
        guard let url = await network?.status().passkeyURL else { throw passkeyListenerRequired() }
        let input = try req.content.decode(AccessAccountRequest.self)
        let name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(name.utf8.count), !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw Abort(.badRequest, reason: "Enter a name of up to 80 bytes.")
        }
        return try await inviteAccount(.init(name: name, role: input.role), url: url, store: store, newAccount: true)
    }
    api.post("access", "accounts", ":account", "invite") { req async throws -> AccountInvitation in
        guard let url = await network?.status().passkeyURL else { throw passkeyListenerRequired() }
        guard let id = req.parameters.get("account", as: UUID.self), let account = try await store.accessAccount(id) else {
            throw Abort(.notFound)
        }
        return try await inviteAccount(account, url: url, store: store, newAccount: false)
    }
    api.patch("access", "accounts", ":account") { req async throws -> HTTPResponseStatus in
        guard let id = req.parameters.get("account", as: UUID.self) else { throw Abort(.notFound) }
        let input = try req.content.decode(AccountRoleRequest.self)
        do { try await store.setAccessAccountRole(id, role: input.role) }
        catch PlatformError.missing { throw Abort(.notFound) }
        return .noContent
    }
    api.delete("access", "accounts", ":account") { req async throws -> HTTPResponseStatus in
        guard let id = req.parameters.get("account", as: UUID.self) else { throw Abort(.notFound) }
        do { try await store.removeAccessAccount(id) }
        catch PlatformError.missing { throw Abort(.notFound) }
        return .noContent
    }
}

private func inviteAccount(_ account: AccessAccount, url: String, store: LibraryStore, newAccount: Bool) async throws -> AccountInvitation {
    let token = CryptoKit.SymmetricKey(size: .bits256).withUnsafeBytes { Array($0).base64URLEncodedString().asString() }
    let expires = Date().addingTimeInterval(30 * 60)
    try await store.saveInvitation(account: account, digest: invitationDigest(token), expires: expires, newAccount: newAccount)
    return AccountInvitation(url: url + "/phone/enroll#invite=" + token, expiresAt: expires)
}

private func invitationDigest(_ token: String) -> String { Data(CryptoKit.SHA256.hash(data: Data(token.utf8))).base64EncodedString() }
private func rejectedPasskey() -> Abort { Abort(.unauthorized, reason: "Highlighter could not verify that passkey.") }
private func invalidInvite() -> Abort { Abort(.unauthorized, reason: "This invitation expired or was already used. Get a fresh link from the host Mac.") }
private func passkeyListenerRequired() -> Abort { Abort(.conflict, reason: "Turn on HTTPS with a configured passkey hostname in Network access first.") }

private func validClient(_ bytes: [UInt8], origin: String) -> Bool {
    guard let context = try? JSONDecoder().decode(ClientContext.self, from: Data(bytes)) else { return false }
    return context.crossOrigin != true && (context.topOrigin == nil || context.topOrigin == origin)
}

private func credentialID(bytes: [UInt8], encoded: URLEncodedBase64) -> String? {
    guard (1...1023).contains(bytes.count) else { return nil }
    let canonical = bytes.base64URLEncodedString().asString()
    return canonical == encoded.asString() ? canonical : nil
}

private func attestedIDMatches(_ response: RegistrationCredential) -> Bool {
    // The package validates the attestation and RP hash. Also bind its embedded ID to the browser's credential ID.
    guard let decoded = try? CBOR.decode(response.attestationResponse.attestationObject, options: .init(maximumDepth: 16)),
          case .byteString(let bytes) = decoded["authData"], bytes.count > 55, bytes[32] & 0x40 != 0 else { return false }
    let length = Int(bytes[53]) * 256 + Int(bytes[54])
    return length == response.rawID.count && bytes.count > 55 + length &&
        bytes[55..<(55 + length)].elementsEqual(response.rawID)
}
