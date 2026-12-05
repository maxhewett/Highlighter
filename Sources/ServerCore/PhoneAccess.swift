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

    public init(settings: PhoneAccessConfiguration, webRoot: String, addresses: [String]? = nil) throws {
        self.settings = settings
        self.addresses = addresses ?? [settings.address]
        guard settings.authenticationRequired else {
            tls = nil
            sessions = nil
            return
        }
        guard let certificate = settings.certificatePath, let keyPath = settings.privateKeyPath,
              let passwordPath = settings.passwordPath else {
            throw PlatformError.invalid("Phone access-code mode requires HTTPS credentials.")
        }
        let files = [certificate, keyPath, passwordPath]
        let publicRoot = URL(fileURLWithPath: webRoot).resolvingSymlinksInPath().standardizedFileURL.path
        for path in files {
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved != publicRoot, !resolved.hasPrefix(publicRoot + "/") else {
                throw PlatformError.invalid("Phone access credentials must be outside the public WebUI.")
            }
        }
        let password = try String(decoding: Self.privateFile(passwordPath), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard (22...128).contains(password.utf8.count),
              password.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw PlatformError.invalid("Generate a phone password using the setup script.")
        }
        let chain = try NIOSSLCertificate.fromPEMFile(certificate)
        let key = try NIOSSLPrivateKey(bytes: Array(Self.privateFile(keyPath)), format: .pem)
        var tls = TLSConfiguration.makeServerConfiguration(certificateChain: chain.map { .certificate($0) }, privateKey: .privateKey(key))
        tls.minimumTLSVersion = .tlsv12
        self.tls = tls
        sessions = PhoneSessions(password: password)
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
        app.on(.POST, "phone", "sign-in", body: .collect(maxSize: "1kb")) { req async throws -> Response in
            let input = try req.content.decode(PhoneSignIn.self)
            switch await sessions.signIn(password: input.password, replacing: Self.token(req)) {
            case .limited:
                let response = Self.signInPage(status: .tooManyRequests, message: "Too many attempts. Try again in one minute.")
                response.headers.replaceOrAdd(name: .retryAfter, value: "60")
                return response
            case .denied:
                return Self.signInPage(status: .unauthorized, message: "That access code didn’t match.")
            case .granted(let token):
                let response = req.redirect(to: "/")
                response.cookies[Self.cookieName] = Self.cookie(token, maxAge: PhoneSessions.lifetime)
                return response
            }
        }
        app.post("phone", "sign-out") { req async -> Response in
            if let token = Self.token(req) { await sessions.signOut(token) }
            let response = req.redirect(to: "/")
            response.cookies[Self.cookieName] = Self.cookie("", maxAge: 0)
            return response
        }
    }

    private static let cookieName = "__Host-highlighter"
    static func token(_ request: Request) -> String? { request.cookies[cookieName]?.string }
    private static func cookie(_ value: String, maxAge: Int) -> HTTPCookies.Value {
        .init(string: value, maxAge: maxAge, path: "/", isSecure: true, isHTTPOnly: true, sameSite: .strict)
    }

    static func signInPage(status: HTTPResponseStatus = .ok, message: String = "") -> Response {
        Response(status: status, headers: ["Content-Type": "text/html; charset=utf-8"], body: .init(string: """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Sign in · Highlighter</title>
        <link rel="icon" type="image/png" href="/brand/icon.png">
        <style>
        :root {font:16px system-ui;color-scheme:dark;background:#111114;color:#f5f4f0}
        body {margin:0;padding:0 24px;min-height:100svh;display:grid;place-items:center}
        main {width:min(100%,360px)} h1 {margin-bottom:.4em} h1 img {display:block;width:220px;height:auto}
        p {line-height:1.5;color:#b8b7c0}
        form,label {display:grid;gap:10px} form {margin-top:24px}
        input,button {box-sizing:border-box;width:100%;border:1px solid #53535d;border-radius:6px;padding:12px;font:inherit}
        button {background:#d21f3c;color:white;border-color:transparent;font-weight:650;cursor:pointer}
        [role=alert] {color:#ffb2be}
        </style>
        </head>
        <body><main>
        <h1><img src="/brand/wordmark.png" alt="Highlighter"></h1>
        <p>Get the access code from Network Access in the Highlighter menu on your Mac.</p>
        \(message.isEmpty ? "" : "<p role=\"alert\">\(message)</p>")
        <form action="/phone/sign-in" method="post">
        <label>Access code
          <input name="password" type="password" autocomplete="current-password" maxlength="128" required>
        </label>
        <button type="submit">Sign in</button>
        </form>
        </main></body>
        </html>
        """))
    }
}

private struct PhoneSignIn: Content { let password: String }

actor PhoneSessions {
    private typealias PasswordMAC = CryptoKit.HMAC<CryptoKit.SHA256>
    enum SignInResult { case granted(String), denied, limited }
    static let lifetime = 12 * 60 * 60
    private let key = CryptoKit.SymmetricKey(size: .bits256)
    private let passwordCode: PasswordMAC.MAC
    private var tokens: [String: ContinuousClock.Instant] = [:]
    private var failedAttempts: [ContinuousClock.Instant] = []
    private let clock = ContinuousClock()

    init(password: String) {
        passwordCode = PasswordMAC.authenticationCode(for: Data(password.utf8), using: key)
    }

    func signIn(password: String, replacing previous: String?) -> SignInResult {
        let now = clock.now
        failedAttempts.removeAll { $0 <= now - .seconds(60) }
        guard failedAttempts.count < 10 else { return .limited }
        guard PasswordMAC.isValidAuthenticationCode(passwordCode, authenticating: Data(password.utf8), using: key) else {
            failedAttempts.append(now)
            return .denied
        }
        failedAttempts.removeAll()
        tokens = tokens.filter { $0.value > now }
        if let previous { tokens[previous] = nil }
        if tokens.count >= 32, let oldest = tokens.min(by: { $0.value < $1.value })?.key {
            tokens[oldest] = nil
        }
        let token = CryptoKit.SymmetricKey(size: .bits256).withUnsafeBytes { bytes in
            Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        tokens[token] = now + .seconds(Self.lifetime)
        return .granted(token)
    }

    func contains(_ token: String?) -> Bool {
        guard let token, let expiry = tokens[token] else { return false }
        if expiry > clock.now { return true }
        tokens[token] = nil
        return false
    }

    func signOut(_ token: String) { tokens[token] = nil }
}
