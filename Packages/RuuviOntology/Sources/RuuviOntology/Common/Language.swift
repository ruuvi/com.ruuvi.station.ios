import Foundation

public enum Language: String, CaseIterable {
    case english = "en"
    case finnish = "fi"
    case french = "fr"
    case swedish = "sv"
    case german = "de"
    case polish = "pl"

    public init?(localeTag: String?) {
        guard let localeTag else { return nil }
        let tag = localeTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard tag.range(of: #"^[a-z]{2,3}(?:[-_][a-z0-9]{2,8})*$"#, options: .regularExpression) != nil
        else { return nil }
        let code = tag.prefix { $0 != "-" && $0 != "_" }
        self.init(rawValue: String(code))
    }
}
