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
        if let language = Self(rawValue: tag) {
            self = language
            return
        }
        let parts = tag.components(separatedBy: "@")
        guard Self.isValidIdentifier(parts[0]),
              parts.count == 1 || (parts.count == 2 && Self.isValidICUSuffix(parts[1])) else { return nil }

        let code = parts[0].prefix { $0 != "-" && $0 != "_" }
        self.init(rawValue: String(code))
    }

    // Match the cloud's locale rules, including extension values and private use.
    private static func isValidIdentifier(_ identifier: String) -> Bool {
        if identifier.contains("__") {
            // ICU allows an omitted region before a variant, as in de__PHONEBOOK.
            let variant = #"^[a-z]{2}(?:_[a-z]{4})?__[a-z0-9]+(?:_[a-z0-9]+)*$"#
            return identifier.range(of: variant, options: .regularExpression) != nil
        }
        let pattern = #"^[a-z]{2}(?:[-_][a-z0-9]{1,8})*$"#
        guard identifier.range(of: pattern, options: .regularExpression) != nil else { return false }
        let subtags = identifier.split { $0 == "-" || $0 == "_" }
        for (index, subtag) in subtags.enumerated() where subtag.count == 1 {
            guard index + 1 < subtags.count else { return false }
            // Private use permits one-character values for the rest of the tag.
            if subtag == "x" { return true }
            guard subtags[index + 1].count > 1 else { return false }
        }
        return true
    }

    private static func isValidICUSuffix(_ suffix: String) -> Bool {
        if suffix.range(of: #"^[a-z0-9_-]+$"#, options: .regularExpression) != nil { return true }
        let keyword = #"^[a-z0-9_-]+\s*=\s*[a-z0-9_+-]+(?:/[a-z0-9_+-]+)*$"#
        return suffix.components(separatedBy: CharacterSet(charactersIn: ";,")).allSatisfy {
            $0.trimmingCharacters(in: .whitespaces).range(of: keyword, options: .regularExpression) != nil
        }
    }
}
