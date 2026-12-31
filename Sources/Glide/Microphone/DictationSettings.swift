import Foundation

struct DictationSettings: Codable, Equatable {
    enum Capitalization: String, Codable, CaseIterable {
        case automatic = "Automatic"
        case lowercase = "Lowercase"
        case uppercase = "Uppercase"
    }

    enum Punctuation: String, Codable, CaseIterable {
        case automatic = "Automatic"
        case noFinalPeriod = "No final period"
        case none = "None"
    }

    var capitalization: Capitalization = .automatic
    var punctuation: Punctuation = .automatic
    var trailingSpace = false
    var keywords = ""

    // Preview and history never include the extra space used when pasting.
    func formatted(_ input: String) -> String {
        let text = punctuation == .none ? Self.removingSentencePunctuation(input) : input
        var line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if punctuation == .noFinalPeriod {
            while let last = line.last, ".… ".contains(last) { line.removeLast() }
        }
        switch capitalization {
        case .automatic: return line
        case .lowercase: return line.lowercased()
        case .uppercase: return line.uppercased()
        }
    }

    private static func removingSentencePunctuation(_ input: String) -> String {
        let characters = Array(input)
        var output = ""
        var needsSpace = false
        for (index, character) in characters.enumerated() {
            if ".,:;!?…。，：；！？".contains(character) {
                let left: Character = index > 0 ? characters[index - 1] : " "
                let right: Character = index + 1 < characters.count ? characters[index + 1] : " "
                // Keep decimal points, thousands separators, times and dotted names.
                let numeric = ".,:".contains(character) && left.isNumber && right.isNumber
                let dotted = character == "." && (left.isLetter || left.isNumber) && (right.isLetter || right.isNumber)
                if !numeric && !dotted {
                    needsSpace = output.last.map { $0.isLetter || $0.isNumber } ?? false
                    continue
                }
            }
            if needsSpace && (character.isLetter || character.isNumber) { output.append(" ") }
            needsSpace = false
            output.append(character)
        }
        return output
    }

    var keywordEntries: [String] {
        var seen = Set<String>()
        return keywords.split { $0.isNewline || $0 == "," || $0 == ";" || $0 == "\0" }
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty && seen.insert($0.folding(options: .caseInsensitive, locale: nil)).inserted }
    }

    var keywordError: String? {
        let entries = keywordEntries
        if entries.count > 32 { return "Use up to 32 keywords." }
        if entries.contains(where: { $0.count > 80 }) { return "Limit each keyword to 80 characters." }
        return nil
    }

    private static let defaultsKey = "dictationSettings"

    var normalized: Self? {
        guard keywordError == nil else { return nil }
        var settings = self
        settings.keywords = keywordEntries.joined(separator: "\n")
        return settings
    }

    func save(to defaults: UserDefaults) {
        guard let normalized, let data = try? JSONEncoder().encode(normalized) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    static func load(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: defaultsKey),
              let settings = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return settings.normalized ?? Self()
    }
}
