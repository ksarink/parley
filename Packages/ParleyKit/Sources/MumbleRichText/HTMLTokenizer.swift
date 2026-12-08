/// A forgiving HTML tokenizer for the small HTML subset Mumble clients send (Qt rich text).
/// Never fails: anything it doesn't understand becomes text or is skipped.
enum HTMLToken: Equatable {
    case text(String)
    case open(String, attributes: [String: String], selfClosing: Bool)
    case close(String)
}

enum HTMLTokenizer {
    static func tokenize(_ html: String) -> [HTMLToken] {
        var tokens: [HTMLToken] = []
        let characters = Array(html.unicodeScalars)
        var index = 0
        var text = ""

        func flushText() {
            if !text.isEmpty {
                tokens.append(.text(HTMLEntities.decode(text)))
                text = ""
            }
        }

        while index < characters.count {
            let character = characters[index]
            guard character == "<", index + 1 < characters.count else {
                text.unicodeScalars.append(character)
                index += 1
                continue
            }
            let next = characters[index + 1]
            if next == "!" || next == "?" {
                // Comment, doctype or processing instruction: skip it.
                flushText()
                let isComment = index + 3 < characters.count && characters[index + 2] == "-" && characters[index + 3] == "-"
                index = isComment ? skip(past: "-->", in: characters, from: index + 4) : skip(past: ">", in: characters, from: index + 2)
                continue
            }
            let isClose = next == "/"
            let nameStart = index + (isClose ? 2 : 1)
            guard nameStart < characters.count, isLetter(characters[nameStart]) else {
                text.unicodeScalars.append(character) // a lone "<" in text
                index += 1
                continue
            }
            flushText()
            var cursor = nameStart
            var name = ""
            while cursor < characters.count, isNameCharacter(characters[cursor]) {
                name.unicodeScalars.append(characters[cursor])
                cursor += 1
            }
            name = name.lowercased()
            let (attributes, selfClosing, end) = parseAttributes(characters, from: cursor)
            index = end
            tokens.append(isClose ? .close(name) : .open(name, attributes: attributes, selfClosing: selfClosing))
        }
        flushText()
        return tokens
    }

    /// Parses `name="value" name='value' name=value name` up to `>`; returns the index after it.
    private static func parseAttributes(_ characters: [Unicode.Scalar], from start: Int)
        -> (attributes: [String: String], selfClosing: Bool, end: Int) {
        var attributes: [String: String] = [:]
        var index = start
        var selfClosing = false
        while index < characters.count {
            let character = characters[index]
            if character == ">" { return (attributes, selfClosing, index + 1) }
            if character == "/" {
                selfClosing = true
                index += 1
                continue
            }
            if character.properties.isWhitespace {
                index += 1
                continue
            }
            selfClosing = false
            var name = ""
            while index < characters.count, !characters[index].properties.isWhitespace,
                  !"=>/".unicodeScalars.contains(characters[index]) {
                name.unicodeScalars.append(characters[index])
                index += 1
            }
            while index < characters.count, characters[index].properties.isWhitespace { index += 1 }
            var value = ""
            if index < characters.count, characters[index] == "=" {
                index += 1
                while index < characters.count, characters[index].properties.isWhitespace { index += 1 }
                if index < characters.count, characters[index] == "\"" || characters[index] == "'" {
                    let quote = characters[index]
                    index += 1
                    while index < characters.count, characters[index] != quote {
                        value.unicodeScalars.append(characters[index])
                        index += 1
                    }
                    index += 1
                } else {
                    while index < characters.count, !characters[index].properties.isWhitespace, characters[index] != ">" {
                        value.unicodeScalars.append(characters[index])
                        index += 1
                    }
                }
            }
            if !name.isEmpty { attributes[name.lowercased()] = HTMLEntities.decode(value) }
        }
        return (attributes, selfClosing, index)
    }

    private static func skip(past terminator: String, in characters: [Unicode.Scalar], from start: Int) -> Int {
        let pattern = Array(terminator.unicodeScalars)
        var index = start
        while index + pattern.count <= characters.count {
            if Array(characters[index..<index + pattern.count]) == pattern { return index + pattern.count }
            index += 1
        }
        return characters.count
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    private static func isNameCharacter(_ scalar: Unicode.Scalar) -> Bool {
        isLetter(scalar) || ("0"..."9").contains(scalar)
    }
}

enum HTMLEntities {
    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "copy": "©", "reg": "®", "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–",
        "laquo": "«", "raquo": "»", "bull": "•", "middot": "·", "euro": "€", "deg": "°",
        "auml": "ä", "ouml": "ö", "uuml": "ü", "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß",
    ]

    static func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "&", let semicolon = text[index...].prefix(12).firstIndex(of: ";") else {
                result.append(text[index])
                index = text.index(after: index)
                continue
            }
            let entity = text[text.index(after: index)..<semicolon]
            if let decoded = decodeEntity(entity) {
                result += decoded
                index = text.index(after: semicolon)
            } else {
                result.append("&")
                index = text.index(after: index)
            }
        }
        return result
    }

    private static func decodeEntity(_ entity: Substring) -> String? {
        if entity.hasPrefix("#") {
            let digits = entity.dropFirst()
            let value = digits.hasPrefix("x") || digits.hasPrefix("X")
                ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
            return value.flatMap(Unicode.Scalar.init).map { String($0) }
        }
        return named[String(entity)]
    }
}
