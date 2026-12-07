import Foundation

public enum AccountRole: String, Codable, Sendable, CaseIterable {
    case viewer, administrator
}

public struct AccessAccount: Codable, Sendable, Identifiable {
    public let id: UUID
    public let name: String
    public var role: AccountRole

    public init(id: UUID = UUID(), name: String, role: AccountRole) {
        self.id = id
        self.name = name
        self.role = role
    }

    public var authenticatorHandle: [UInt8] {
        withUnsafeBytes(of: id.uuid) { Array($0) }
    }
}

public struct AccountSummary: Codable, Sendable, Identifiable {
    public let account: AccessAccount
    public let passkeyCount: Int
    public var id: UUID { account.id }

    public init(account: AccessAccount, passkeyCount: Int) {
        self.account = account
        self.passkeyCount = passkeyCount
    }
}

public struct AccountDirectory: Codable, Sendable {
    public let accounts: [AccountSummary]
    public let passkeyURL: String?

    public init(accounts: [AccountSummary], passkeyURL: String?) {
        self.accounts = accounts
        self.passkeyURL = passkeyURL
    }
}

public struct AccessAccountRequest: Codable, Sendable {
    public let name: String
    public let role: AccountRole

    public init(name: String, role: AccountRole) {
        self.name = name
        self.role = role
    }
}

public struct AccountRoleRequest: Codable, Sendable {
    public let role: AccountRole

    public init(role: AccountRole) {
        self.role = role
    }
}

public struct AccountInvitation: Codable, Sendable {
    public let url: String
    public let expiresAt: Date

    public init(url: String, expiresAt: Date) {
        self.url = url
        self.expiresAt = expiresAt
    }
}

public struct StoredPasskey: Codable, Sendable {
    public let id: String
    public let accountID: UUID
    public let publicKey: [UInt8]
    public var signCount: UInt32

    public init(id: String, accountID: UUID, publicKey: [UInt8], signCount: UInt32) {
        self.id = id
        self.accountID = accountID
        self.publicKey = publicKey
        self.signCount = signCount
    }
}
