struct ModelBadgeOptions: OptionSet, Sendable {
    let rawValue: Int

    static let ram = Self(rawValue: 1 << 0)
    static let disk = Self(rawValue: 1 << 1)
    static let tools = Self(rawValue: 1 << 2)
    static let all: Self = [.ram, .disk, .tools]
}

enum ModelBadgePreferences {
    static let installedKey = "modelBadges.installed"
    static let catalogKey = "modelBadges.catalog"
}
