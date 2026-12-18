import Foundation

/// The language the app shows, which the user can change while it runs. Strings
/// looked up through `kitString` (here) and `appString` (in the app) follow it at once;
/// SwiftUI's Text follows the `locale` set on the scenes.
public enum AppLocale {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _current: Locale = .current

    public static var current: Locale {
        get { lock.withLock { _current } }
        set { lock.withLock { _current = newValue } }
    }

    /// The locale of a language choice: macOS's, or the one picked.
    public static func locale(for language: AppLanguage) -> Locale {
        guard language == .system else { return Locale(identifier: language.rawValue) }
        // macOS's choice for this app: the first of its languages the app has.
        let lang = Bundle.main.preferredLocalizations.first ?? "en"
        return Locale(identifier: lang)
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
/// locale. English is the source language, with no table of its own: a table that
/// doesn't exist gives back the English text.
public func localizedString(_ value: String.LocalizationValue, in bundle: Bundle) -> String {
    let locale = AppLocale.current
    let candidates = [locale.identifier.replacingOccurrences(of: "_", with: "-"), locale.language.languageCode?.identifier ?? ""]
    for id in candidates where !id.isEmpty && id != "en" {
        if let path = bundle.path(forResource: id, ofType: "lproj"), let lproj = Bundle(path: path) {
            return String(localized: value, bundle: lproj, locale: locale)
        }
    }
    return String(localized: value, table: "SourceLanguageOnly", bundle: bundle, locale: locale)
}
