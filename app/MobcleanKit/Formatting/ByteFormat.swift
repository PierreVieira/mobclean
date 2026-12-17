import Foundation

/// Sizes the way the app shows them: decimal units, like Finder, one decimal from GB up.
public enum ByteFormat {
    public static func string(_ bytes: Int64, locale: Locale = .current) -> String {
        let b = Double(max(0, bytes))
        let units: [(Double, String)] = [(1e12, "TB"), (1e9, "GB"), (1e6, "MB"), (1e3, "KB")]
        for (size, unit) in units where b >= size * 0.995 || (unit == "KB" && b >= size) {
            let value = b / size
            let digits = size >= 1e9 ? 1 : 0
            return number(value, fractionDigits: digits, locale: locale) + " " + unit
        }
        return number(b, fractionDigits: 0, locale: locale) + " bytes"
    }

    /// Big round numbers, for free space: "257 GB".
    public static func whole(_ bytes: Int64, locale: Locale = .current) -> String {
        let b = Double(max(0, bytes))
        if b >= 1e12 * 0.995 { return number(b / 1e12, fractionDigits: 1, locale: locale) + " TB" }
        if b >= 1e9 { return number(b / 1e9, fractionDigits: 0, locale: locale) + " GB" }
        return string(bytes, locale: locale)
    }

    static func number(_ value: Double, fractionDigits: Int, locale: Locale) -> String {
        value.formatted(.number.locale(locale).precision(.fractionLength(fractionDigits)).grouping(.automatic))
    }
}
