import Foundation

/// Numbers turned into the app's language.
///
/// Every string in this app is Polish, so the formatting has to be Polish too — and it cannot be
/// left to the system locale. A Mac set to English with a Polish region reports `en_PL`, which
/// renders "0 bytes" and "512 bytes" in the middle of Polish sentences while still using a comma
/// for decimals. The language of the interface, not the region of the machine, decides here.
public enum Format {

    private static let locale = Locale(identifier: "pl_PL")

    public static func bytes(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file).locale(locale))
    }

    /// Polish counts in three forms — 1 pozycja, 2 pozycje, 5 pozycji — and picking the wrong one
    /// is the difference between an app that was translated and one that was string-replaced.
    public static func count(_ value: Int, _ one: String, _ few: String, _ many: String) -> String {
        "\(value) \(form(value, one, few, many))"
    }

    static func form(_ value: Int, _ one: String, _ few: String, _ many: String) -> String {
        if abs(value) == 1 { return one }
        let lastDigit = abs(value) % 10
        let lastTwoDigits = abs(value) % 100
        // 2–4 takes the "few" form, except in the teens: 22 pozycje, but 12 pozycji.
        if (2...4).contains(lastDigit) && !(12...14).contains(lastTwoDigits) { return few }
        return many
    }
}
