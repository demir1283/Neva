import Foundation

/// The languages the app speaks. Turkish and English are written in the code (`M.t`); the
/// rest are in Resources/lang/<code>.json, by the English text.
enum AppLanguage: String, CaseIterable {
    case tr, en, de, es, fr, it, pt, ru, ja, ko

    /// Its name in itself, for the list in Settings.
    var name: String {
        switch self {
        case .tr: return "Türkçe"
        case .en: return "English"
        case .de: return "Deutsch"
        case .es: return "Español"
        case .fr: return "Français"
        case .it: return "Italiano"
        case .pt: return "Português (Brasil)"
        case .ru: return "Русский"
        case .ja: return "日本語"
        case .ko: return "한국어"
        }
    }

    /// As macOS writes it (AppleLanguages, the bundle's .lproj folders: build.sh).
    var tag: String { self == .pt ? "pt-BR" : rawValue }
    var locale: Locale { Locale(identifier: self == .tr ? "tr_TR" : (self == .en ? "en_US" : (self == .pt ? "pt_BR" : rawValue))) }

    /// "pt-BR", "de_AT", "ja" → the language; nil when the app doesn't speak it.
    static func of(_ tag: String) -> AppLanguage? {
        AppLanguage(rawValue: String(tag.lowercased().prefix { $0 != "-" && $0 != "_" }))
    }

    /// The first of the Mac's languages the app speaks, else English.
    static func preferred(_ tags: [String]) -> AppLanguage { tags.lazy.compactMap(of).first ?? .en }

    /// Which written form a number takes: one / other, one / few / many for Russian, a
    /// single form for Japanese and Korean.
    func form(_ n: Int) -> Int {
        switch self {
        case .ja, .ko: return 0
        case .fr, .pt: return n < 2 ? 0 : 1
        case .ru:
            let ten = n % 10, hundred = n % 100
            if ten == 1, hundred != 11 { return 0 }
            return (2...4).contains(ten) && !(12...14).contains(hundred) ? 1 : 2
        default: return n == 1 ? 0 : 1
        }
    }
}

/// One language's texts, as kept in its file.
struct Translations: Decodable {
    /// By the English text; "{0}", "{1}" stand for the values put into it.
    let phrases: [String: String]
    /// By "song|songs" (M.count): the forms, in the order of AppLanguage.form.
    let counts: [String: [String]]
    /// The few messages of the data script (Tools/bridge), by their English text.
    let bridge: [String: String]

    static func load(_ language: AppLanguage) -> Translations? {
        guard language != .tr, language != .en else { return nil }
        let places = [
            Bundle.main.resourceURL?.appendingPathComponent("lang/\(language.rawValue).json"),
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Resources/lang/\(language.rawValue).json"),
        ]
        for case let url? in places {
            if let data = try? Data(contentsOf: url), let read = try? JSONDecoder().decode(Translations.self, from: data) { return read }
        }
        EngineLog.write("Çeviri dosyası okunamadı: \(language.rawValue)")
        return nil
    }

    /// `template` with the values in their places.
    static func fill(_ template: String, _ values: [String]) -> String {
        guard !values.isEmpty, template.contains("{") else { return template }
        var out = "", rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            let after = rest[rest.index(after: open)...]
            if let close = after.firstIndex(of: "}"), let n = Int(after[..<close]), values.indices.contains(n) {
                out += values[n]
                rest = after[after.index(after: close)...]
            } else {
                out += "{"
                rest = after
            }
        }
        return out + rest
    }
}

/// A text written in the code, with the values put into it kept apart ("{0} songs"), so its
/// translation can be found and filled in.
struct Phrase: ExpressibleByStringInterpolation {
    let text: String
    let template: String
    let values: [String]

    init(stringLiteral value: String) {
        text = value
        template = value
        values = []
    }

    init(stringInterpolation parts: StringInterpolation) {
        text = parts.text
        template = parts.template
        values = parts.values
    }

    struct StringInterpolation: StringInterpolationProtocol {
        var text = ""
        var template = ""
        var values: [String] = []

        init(literalCapacity: Int, interpolationCount: Int) { text.reserveCapacity(literalCapacity) }

        mutating func appendLiteral(_ literal: String) {
            text += literal
            template += literal
        }

        mutating func appendInterpolation<T>(_ value: T) {
            let written = String(describing: value)
            text += written
            template += "{\(values.count)}"
            values.append(written)
        }
    }
}
