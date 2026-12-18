import Foundation

/// The language the app shows, which the user can change while it runs. Strings
/// looked up through `kitString` (here) and `appString` (in the app) follow it at once;
/// SwiftUI's Text follows the `locale` set on the scenes. The region stays the user's,
/// so numbers and dates keep their format.
public enum AppLocale {
    /// The localizations the app has.
    public static let supported = ["en", "pt-BR", "es"]

    private static let lock = NSLock()
    nonisolated(unsafe) private static var _language = "en"
    nonisolated(unsafe) private static var lprojCache: [String: Bundle?] = [:]

    /// Tests set the language for their own task only, so tests running side by side
    /// don't see each other's.
    @TaskLocal public static var override: String?

    /// The app's localization now: "en", "pt-BR" or "es".
    public static var language: String { override ?? lock.withLock { _language } }

    /// The locale strings, sizes and lists use: the app's language, the user's region.
    public static var current: Locale { locale(language: language) }

    /// Makes a choice the app's language.
    public static func apply(_ choice: AppLanguage) {
        let lang = resolve(choice)
        lock.withLock { _language = lang }
    }

    /// The localization a choice means. For macOS's, the first of the user's languages
    /// the app has, read from the system's own list: the app's AppleLanguages may still
    /// hold a language picked earlier.
    public static func resolve(_ choice: AppLanguage, systemLanguages: [String]? = nil) -> String {
        guard choice == .system else { return choice.rawValue }
        let system = systemLanguages
            ?? UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
            ?? Locale.preferredLanguages
        return Bundle.preferredLocalizations(from: supported, forPreferences: system).first ?? "en"
    }

    /// A language with the user's region: English with a German region still writes "2,1 GB".
    public static func locale(language: String) -> Locale {
        var components = Locale.Components(locale: .current)
        components.languageComponents = Locale.Language.Components(identifier: language)
        // "pt-BR" carries a region of its own; without this the user's region would be lost.
        components.region = Locale.current.region
        return Locale(components: components)
    }

    public static func locale(for choice: AppLanguage) -> Locale { locale(language: resolve(choice)) }

    /// The `.lproj` of `language` in `bundle`, found once.
    static func lproj(_ bundle: Bundle, _ language: String) -> Bundle? {
        let key = bundle.bundlePath + "|" + language
        if let cached = lock.withLock({ lprojCache[key] }) { return cached }
        let found = bundle.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
        lock.withLock { lprojCache[key] = found }
        return found
    }
}

extension Bundle {
    /// MobcleanKit's own bundle, which holds its strings.
    static let kit = Bundle(for: KitBundleToken.self)
}

private final class KitBundleToken {}

/// A string of MobcleanKit, in the app's current language.
func kitString(_ value: String.LocalizationValue) -> String {
    localizedString(value, in: .kit)
}

/// `value` looked up in `bundle`'s localization for the app's current language, not
/// the one macOS picked at launch: String(localized:locale:) only formats with its
/// locale. English has a table only for its plurals ("1 item", "2 items"); a bundle
/// with none, and any key not in it, gives back the English text.
public func localizedString(_ value: String.LocalizationValue, in bundle: Bundle) -> String {
    let language = AppLocale.language
    let locale = AppLocale.current
    if let lproj = AppLocale.lproj(bundle, language) {
        return String(localized: value, bundle: lproj, locale: locale)
    }
    return String(localized: value, table: "SourceLanguageOnly", bundle: bundle, locale: locale)
}
