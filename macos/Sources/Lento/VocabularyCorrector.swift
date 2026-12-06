import Foundation

struct VocabularyCorrector: Sendable {
    private let hanTerms: [Int: [String: String]]
    private let hanLengths: [Int]
    private let latinTerms: [(pattern: String, surface: String)]

    init(terms: [String]) {
        var han: [Int: [String: String]] = [:]
        var latin: [(pattern: String, surface: String)] = []
        for term in terms {
            let characters = Array(term)
            if characters.count >= 2, characters.allSatisfy(Self.isHan) {
                for key in Self.keys(for: term, characters: characters) where han[characters.count]?[key] == nil {
                    han[characters.count, default: [:]][key] = term
                }
            } else if !characters.contains(where: Self.isHan), let pattern = Self.latinPattern(for: term) {
                latin.append((pattern, term))
            }
        }
        hanTerms = han
        hanLengths = han.keys.sorted(by: >)
        latinTerms = latin
    }

    func apply(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = hanTerms.isEmpty ? text : replacingHomophones(in: text)
        for term in latinTerms {
            result = result.replacingOccurrences(
                of: term.pattern,
                with: NSRegularExpression.escapedTemplate(for: term.surface),
                options: [.regularExpression, .caseInsensitive]
            )
        }
        return result
    }

    private func replacingHomophones(in text: String) -> String {
        let characters = Array(text)
        var cache: [Character: String] = [:]
        let toned: [String?] = characters.map { character in
            guard Self.isHan(character) else { return nil }
            if let known = cache[character] { return known }
            let reading = Self.reading(of: String(character))
            cache[character] = reading
            return reading
        }
        let toneless = toned.map { $0.map(Self.strippingTones) }
        var output = ""
        output.reserveCapacity(text.utf8.count)
        var index = 0
        while index < characters.count {
            var replaced = false
            for length in hanLengths where index + length <= characters.count {
                let readings = (length == 2 ? toned : toneless)[index..<(index + length)]
                guard readings.allSatisfy({ $0 != nil }) else { continue }
                let key = readings.compactMap { $0 }.joined(separator: " ")
                if let surface = hanTerms[length]?[key] {
                    output.append(surface)
                    index += length
                    replaced = true
                    break
                }
            }
            if !replaced {
                output.append(characters[index])
                index += 1
            }
        }
        return output
    }

    private static func keys(for term: String, characters: [Character]) -> Set<String> {
        let exact = characters.count == 2
        let normalize: (String) -> String = { exact ? $0 : strippingTones($0) }
        var keys: Set<String> = [characters.map { normalize(reading(of: String($0))) }.joined(separator: " ")]
        let contextual = reading(of: term).split(separator: " ")
        if contextual.count == characters.count {
            keys.insert(contextual.map { normalize(String($0)) }.joined(separator: " "))
        }
        return keys
    }

    private static func reading(of text: String) -> String {
        let buffer = NSMutableString(string: text)
        CFStringTransform(buffer, nil, kCFStringTransformMandarinLatin, false)
        return buffer as String
    }

    private static func strippingTones(_ reading: String) -> String {
        let toneMarks: Set<UInt32> = [0x300, 0x301, 0x304, 0x30C]
        var scalars = String.UnicodeScalarView()
        for scalar in reading.decomposedStringWithCanonicalMapping.unicodeScalars where !toneMarks.contains(scalar.value) {
            scalars.append(scalar)
        }
        return String(scalars).precomposedStringWithCanonicalMapping
    }

    private static func isHan(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        }
    }

    private static func latinPattern(for term: String) -> String? {
        let tokens = term
            .split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) })
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !tokens.isEmpty, tokens.joined().count >= 2 else { return nil }
        return "(?<![A-Za-z0-9])" + tokens.joined(separator: "[\\s\\-_.]*") + "(?![A-Za-z0-9])"
    }
}
