import CryptoKit
import Darwin
import Foundation
import NIOSSL
import SharedModels
import Vapor

public struct PhoneAccess: Sendable {
    let settings: PhoneAccessConfiguration
    let addresses: [String]
    let tls: TLSConfiguration?
    let sessions: PhoneSessions?
    let hasAccessCode: Bool
    var passkeyHostname: String? { settings.proxyHostname ?? settings.passkeyHost }
    var passkeyAuthority: String? {
        guard sessions != nil else { return nil }
        if let proxyHostname = settings.proxyHostname { return proxyHostname }
        return settings.passkeyHost.map { "\($0):\(settings.port)" }
    }
    var allowedHosts: [String] {
        addresses.map { "\($0):\(settings.port)" } + [passkeyAuthority].compactMap { $0 }
    }
    func sessions(for host: String) -> PhoneSessions? {
        settings.authenticationRequired || host == settings.proxyHostname ? sessions : nil
    }

    public init(settings: PhoneAccessConfiguration, webRoot: String, addresses: [String]? = nil) throws {
        self.settings = settings
        self.addresses = addresses ?? [settings.address]
        guard settings.authenticationRequired || settings.proxyHostname != nil else {
            tls = nil
            sessions = nil
            hasAccessCode = false
            return
        }
        let files = [settings.certificatePath, settings.privateKeyPath, settings.passwordPath].compactMap { $0 }
        let publicRoot = URL(fileURLWithPath: webRoot).resolvingSymlinksInPath().standardizedFileURL.path
        for path in files {
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved != publicRoot, !resolved.hasPrefix(publicRoot + "/") else {
                throw PlatformError.invalid("Phone access credentials must be outside the public WebUI.")
            }
        }
        let password = try settings.passwordPath.map {
            try String(decoding: Self.privateFile($0), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let password, !(22...128).contains(password.utf8.count) || !password.utf8.allSatisfy({ (33...126).contains($0) }) {
            throw PlatformError.invalid("Generate an access code using the setup script.")
        }
        hasAccessCode = password != nil
        sessions = PhoneSessions(password: password)
        guard settings.authenticationRequired else { tls = nil; return }
        guard let certificate = settings.certificatePath, let keyPath = settings.privateKeyPath, password != nil else {
            throw PlatformError.invalid("Direct HTTPS requires a certificate, private key, and access code.")
        }
        let chain = try NIOSSLCertificate.fromPEMFile(certificate)
        let key = try NIOSSLPrivateKey(bytes: Array(Self.privateFile(keyPath)), format: .pem)
        var tls = TLSConfiguration.makeServerConfiguration(certificateChain: chain.map { .certificate($0) }, privateKey: .privateKey(key))
        tls.minimumTLSVersion = .tlsv12
        self.tls = tls
    }

    private static func privateFile(_ path: String) throws -> Data {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw PlatformError.invalid("Cannot open a phone access credential file.") }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0, (1...32768).contains(info.st_size) else {
            throw PlatformError.invalid("Phone access credentials must be small, owner-only regular files.")
        }
        guard let data = try file.read(upToCount: 32769), data.count == info.st_size else {
            throw PlatformError.invalid("Phone access credential changed while being read.")
        }
        return data
    }

    func registerAuthentication(on app: Application) {
        guard let sessions else { return }
        if hasAccessCode { app.on(.POST, "phone", "sign-in", body: .collect(maxSize: "1kb")) { req async throws -> Response in
            let input = try req.content.decode(PhoneSignIn.self)
            switch await sessions.signIn(password: input.password, replacing: Self.token(req)) {
            case .limited:
                let response = Self.signInPage(status: .tooManyRequests, message: "Too many attempts. Try again in one minute.",
                                               passkeys: Self.hasPasskeys(req, authority: passkeyAuthority))
                response.headers.replaceOrAdd(name: .retryAfter, value: "60")
                return response
            case .denied:
                return Self.signInPage(status: .unauthorized, message: "That access code didn’t match.",
                                       passkeys: Self.hasPasskeys(req, authority: passkeyAuthority))
            case .granted(let token):
                let response = req.redirect(to: "/")
                response.cookies[Self.cookieName] = Self.cookie(token, maxAge: PhoneSessions.lifetime)
                return response
            }
        } }
        app.post("phone", "sign-out") { req async -> Response in
            if let token = Self.token(req) { await sessions.signOut(token) }
            let response = req.redirect(to: "/")
            response.cookies[Self.cookieName] = Self.cookie("", maxAge: 0)
            return response
        }
    }

    private static let cookieName = "__Host-highlighter"
    static func token(_ request: Request) -> String? { request.cookies[cookieName]?.string }
    static func hasPasskeys(_ request: Request, authority: String?) -> Bool {
        guard let authority else { return false }
        return request.headers.first(name: .host)?.lowercased() == authority
    }
    static func passkeySession(_ token: String) -> Response {
        let response = Response(status: .noContent)
        response.cookies[cookieName] = cookie(token, maxAge: PhoneSessions.lifetime)
        return response
    }
    private static func cookie(_ value: String, maxAge: Int) -> HTTPCookies.Value {
        .init(string: value, maxAge: maxAge, path: "/", isSecure: true, isHTTPOnly: true, sameSite: .strict)
    }

    static func signInPage(status: HTTPResponseStatus = .ok, message: String = "", passkeys: Bool = false,
                           accessCode: Bool = true) -> Response {
        Response(status: status, headers: ["Content-Type": "text/html; charset=utf-8"], body: .init(string: """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Sign in · Highlighter</title>
        <link rel="icon" type="image/png" href="/brand/icon.png">
        <script src="/auth/appearance.js"></script>
        <link rel="stylesheet" href="/auth/afterimage.css">
        <link rel="stylesheet" href="/auth/sign-in.css">
        </head>
        <body><main class="auth-layout">
        <figure class="auth-art" aria-hidden="true">
        <div class="auth-frame"><img src="/embark/arenas/skyway-stadium.jpg" alt=""></div>
        <figcaption>Skyway Stadium <span>Embark Studios</span></figcaption>
        </figure>
        <div class="auth-content">
        <h1><img class="auth-logo" src="/brand/wordmark.png" alt="Highlighter"><span class="auth-afterimage-heading">Sign in</span></h1>
        \(passkeys ? """
        <p id="passkey-hint">Sign in with your saved passkey.</p>
        <button type="button" id="use-passkey">Sign in with a passkey</button>
        <button type="button" id="create-passkey" hidden>Create a passkey</button>
        <p id="passkey-status" role="status" aria-live="polite"></p>
        <script type="module" src="/auth/passkeys.js"></script>
        """ : "<p>Get the access code from Network Access in the Highlighter menu on your Mac.</p>")
        \(message.isEmpty ? "" : "<p role=\"alert\">\(message)</p>")
        \(passkeys && !accessCode ? "<p>For a new account, ask the host for an invitation.</p>" : "")
        \(passkeys && accessCode ? "<details><summary>Use the Mac access code</summary>" : "")
        \(accessCode ? """
        <form action="/phone/sign-in" method="post" id="access-code-form">
        <label>Access code
          <input name="password" type="password" autocomplete="current-password" maxlength="128" required>
        </label>
        <button type="submit">Sign in</button>
        </form>
        """ : "")
        \(passkeys && accessCode ? "</details>" : "")
        <footer class="auth-appearance">
        <button class="auth-theme" type="button" data-appearance-toggle>
        <span class="auth-theme-afterimage">Try Afterimage theme</span><span class="auth-theme-classic">Switch to Classic theme</span>
        </button>
        <label class="auth-color">Color scheme
          <select data-color-preference-control><option value="system">System</option><option value="light">Light</option><option value="dark">Dark</option></select>
        </label>
        </footer>
        </div></main></body>
        </html>
        """))
    }
}

private struct PhoneSignIn: Content { let password: String }

actor PhoneSessions {
    private typealias PasswordMAC = CryptoKit.HMAC<CryptoKit.SHA256>
    enum SignInResult { case granted(String), denied, limited }
    enum Identity: Sendable { case owner, account(UUID) }
    private struct Session {
        let expiry: ContinuousClock.Instant
        let identity: Identity
    }
    static let lifetime = 12 * 60 * 60
    private let key = CryptoKit.SymmetricKey(size: .bits256)
    private let passwordCode: PasswordMAC.MAC?
    private var tokens: [String: Session] = [:]
    private var failedAttempts: [ContinuousClock.Instant] = []
    private let clock = ContinuousClock()

    init(password: String?) {
        let key = self.key
        passwordCode = password.map { PasswordMAC.authenticationCode(for: Data($0.utf8), using: key) }
    }

    func signIn(password: String, replacing previous: String?) -> SignInResult {
        let now = clock.now
        failedAttempts.removeAll { $0 <= now - .seconds(60) }
        guard failedAttempts.count < 10 else { return .limited }
        guard let passwordCode, PasswordMAC.isValidAuthenticationCode(passwordCode, authenticating: Data(password.utf8), using: key) else {
            failedAttempts.append(now)
            return .denied
        }
        failedAttempts.removeAll()
        return .granted(issue(for: .owner, replacing: previous))
    }

    func issue(for identity: Identity, replacing previous: String?) -> String {
        let now = clock.now
        tokens = tokens.filter { $0.value.expiry > now }
        if let previous { tokens[previous] = nil }
        if tokens.count >= 64, let oldest = tokens.min(by: { $0.value.expiry < $1.value.expiry })?.key {
            tokens[oldest] = nil
        }
        let token = CryptoKit.SymmetricKey(size: .bits256).withUnsafeBytes { bytes in
            Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        tokens[token] = Session(expiry: now + .seconds(Self.lifetime), identity: identity)
        return token
    }

    func identity(_ token: String?) -> Identity? {
        guard let token, let session = tokens[token] else { return nil }
        if session.expiry > clock.now { return session.identity }
        tokens[token] = nil
        return nil
    }

    func contains(_ token: String?) -> Bool { identity(token) != nil }

    func signOut(_ token: String) { tokens[token] = nil }
}
