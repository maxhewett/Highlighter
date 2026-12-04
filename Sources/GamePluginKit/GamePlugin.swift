import SharedModels

public protocol GamePlugin: Sendable { var id: String { get }; var profile: HUDProfile { get }; var supportedEvents: [String] { get } }
public struct TheFinalsPlugin: GamePlugin {
    public let id = "the-finals"; public let profile: HUDProfile
    public let supportedEvents = ["elimination", "assist", "death", "multiKill", "teamWipe", "victory", "defeat", "cashout", "cashoutSteal", "revive"]
    public init(profile: HUDProfile = HUDProfile()) { self.profile = profile }
}
public struct GenericPlugin: GamePlugin {
    public let id = "generic"; public let profile: HUDProfile; public let supportedEvents: [String] = []
    public init() { profile = HUDProfile(id: "generic-uncalibrated", game: "generic") }
}
