import Foundation

/// Языки приложения. Исходные тексты русские, остальные лежат в папке Languages.
enum Words {
    /// Код и название на самом языке.
    static let all: [(code: String, name: String)] = [
        ("ru", "Русский"), ("en", "English"), ("ar", "العربية"), ("de", "Deutsch"), ("es", "Español"), ("fr", "Français"),
        ("hi", "हिन्दी"), ("id", "Bahasa Indonesia"), ("it", "Italiano"), ("ja", "日本語"), ("ko", "한국어"), ("nl", "Nederlands"),
        ("pl", "Polski"), ("pt", "Português"), ("tr", "Türkçe"), ("uk", "Українська"), ("vi", "Tiếng Việt"), ("zh", "简体中文"),
    ]
    private(set) static var language = "ru"
    private(set) static var table: [String: String] = [:]

    /// Выбранный язык, а если он не выбран, первый знакомый из языков системы, иначе английский.
    static func choose(_ wanted: String, _ system: [String]) -> String {
        if all.contains(where: { $0.code == wanted }) { return wanted }
        return system.lazy.map { String($0.prefix(2)) }.first { c in all.contains { $0.code == c } } ?? "en"
    }

    /// До первого окна: тексты читаются один раз.
    static func start() {
        let saved = (try? Data(contentsOf: State.file)).flatMap(State.read)?.settings.language ?? ""
        use(choose(saved, Locale.preferredLanguages))
        // системные окна на том же языке; в настройки Mac ничего не пишется
        var args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        args["AppleLanguages"] = [language == "zh" ? "zh-Hans" : language]
        // кнопки и ползунки у нас стоят слева направо на всех языках
        args["AppleTextDirection"] = false
        args["NSForceRightToLeftWritingDirection"] = false
        UserDefaults.standard.setVolatileDomain(args, forName: UserDefaults.argumentDomain)
    }
    static func use(_ code: String, from folder: URL? = Bundle.main.resourceURL?.appendingPathComponent("Languages")) {
        (language, table) = (code, [:])
        guard code != "ru", let f = folder?.appendingPathComponent(code + ".json"), let d = try? Data(contentsOf: f) else { return }
        table = (try? JSONDecoder().decode([String: String].self, from: d)) ?? [:]
    }
}

/// Текст с вставками: «Скачать, {1} МБ» и то, что встанет на место {1}.
struct Phrase: ExpressibleByStringInterpolation {
    struct StringInterpolation: StringInterpolationProtocol {
        var key = "", parts: [String] = []
        init(literalCapacity: Int, interpolationCount: Int) {}
        mutating func appendLiteral(_ s: String) { key += s }
        mutating func appendInterpolation<T>(_ x: T) {
            parts.append("\(x)")
            key += "{\(parts.count)}"
        }
    }
    var key: String, parts: [String] = []
    init(stringLiteral s: String) { key = s }
    init(stringInterpolation s: StringInterpolation) { (key, parts) = (s.key, s.parts) }

    func text(_ table: [String: String]) -> String {
        let t = table[key] ?? key
        if parts.isEmpty { return t }
        // по одному проходу: вставленный текст сам может содержать скобки
        var out = "", rest = Substring(t)
        while let a = rest.firstIndex(of: "{") {
            out += rest[..<a]
            rest = rest[a...]
            if let b = rest.firstIndex(of: "}"), let n = Int(rest[rest.index(after: a)..<b]), parts.indices.contains(n - 1) {
                out += parts[n - 1]
                rest = rest[rest.index(after: b)...]
            } else {
                out += "{"
                rest = rest.dropFirst()
            }
        }
        return out + rest
    }
}

/// Текст на языке приложения.
func L(_ p: Phrase) -> String { p.text(Words.table) }
