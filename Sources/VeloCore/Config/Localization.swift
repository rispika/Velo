import Foundation

public enum VeloLanguage: String, CaseIterable, Sendable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    public func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> VeloLanguage {
        guard self == .system else { return self }
        let match = Bundle.preferredLocalizations(
            from: [Self.english.rawValue, Self.simplifiedChinese.rawValue],
            forPreferences: preferredLanguages
        ).first
        return match == Self.simplifiedChinese.rawValue ? .simplifiedChinese : .english
    }
}

public enum L10n {
    // Keep this personal preference independent of importable window settings.
    public static let preferenceKey = "Velo.InterfaceLanguage"

    public static var language: VeloLanguage {
        let stored = UserDefaults.standard.string(forKey: preferenceKey) ?? VeloLanguage.system.rawValue
        return (VeloLanguage(rawValue: stored) ?? .system).resolved()
    }

    private static let english = localizedBundle(for: .english)
    private static let simplifiedChinese = localizedBundle(for: .simplifiedChinese)

    public static func text(_ key: String) -> String {
        text(key, language: language)
    }

    public static func format(_ key: String, _ arguments: CVarArg...) -> String {
        let language = language
        return String(
            format: text(key, language: language),
            locale: Locale(identifier: language.rawValue),
            arguments: arguments
        )
    }

    private static func text(_ key: String, language: VeloLanguage) -> String {
        let bundle = language == .simplifiedChinese ? simplifiedChinese : english
        let fallback = english?.localizedString(forKey: key, value: nil, table: nil) ?? key
        return bundle?.localizedString(forKey: key, value: fallback, table: nil) ?? fallback
    }

    private static func localizedBundle(for language: VeloLanguage) -> Bundle? {
        Bundle.main.url(forResource: language.rawValue, withExtension: "lproj").flatMap(Bundle.init(url:))
    }
}
