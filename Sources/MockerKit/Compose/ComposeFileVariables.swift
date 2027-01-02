import Foundation

/// The variables one Compose file can use, and the rules by which `docker compose` fills them in.
struct ComposeVariables {
    /// Values that win over every env file: the shell and what the caller resolved.
    private let fixed: [String: String]
    /// What the env files define.
    private(set) var fromFiles: [String: String] = [:]
    /// Variables that were used without a value and without a default.
    private(set) var unset: Set<String> = []

    init(fixed: [String: String], fromFiles: [String: String] = [:]) {
        self.fixed = fixed
        self.fromFiles = fromFiles
    }

    // MARK: - Compose values

    /// Expand every text in a parsed YAML tree. Keys stay as they are, and an expanded value
    /// stays text: `1.10` must not turn into the number 1.1.
    mutating func expandTree(_ value: Any, at path: String = "") throws -> Any {
        if let text = value as? String {
            do {
                return try expand(text)
            } catch let problem as Problem {
                throw MockerError.composeParseError("\(path): \(problem.text)")
            }
        }
        if let dict = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, item) in dict.sorted(by: { $0.key < $1.key }) {
                result[key] = try expandTree(item, at: path.isEmpty ? key : "\(path).\(key)")
            }
            return result
        }
        if let list = value as? [Any] {
            return try list.enumerated().map { try expandTree($1, at: "\(path)[\($0)]") }
        }
        return value
    }

    /// `KEY:` without a value under `environment` or `build.args`, or `- KEY` in `environment`, takes the value of the shell or
    /// the env file; without one there, the variable is not set.
    func fillInherited(_ file: [String: Any]) -> [String: Any] {
        func fill(_ value: Any?) -> Any? {
            if let list = value as? [Any] {
                return list.compactMap { item -> Any? in
                    guard let key = item as? String, !key.contains("=") else { return item }
                    return lookup(key).map { "\(key)=\($0)" }
                }
            }
            guard let map = value as? [String: Any] else { return value }
            return Dictionary(uniqueKeysWithValues: map.compactMap { key, item in
                item is NSNull ? lookup(key).map { (key, $0 as Any) } : (key, item)
            })
        }
        guard let services = file["services"] as? [String: Any] else { return file }
        var file = file
        file["services"] = services.mapValues { item -> Any in
            guard var service = item as? [String: Any] else { return item }
            service["environment"] = fill(service["environment"])
            if var build = service["build"] as? [String: Any] {
                build["args"] = fill(build["args"])
                service["build"] = build
            }
            return service
        }
        return file
    }

    // MARK: - Text

    struct Problem: Error {
        let text: String
        /// Does not quote the broken text: it may be part of a password.
        static let invalid = Problem(text: "a ${...} that cannot be read, write $$ for a plain $")
    }

    /// Expand `$NAME`, `${NAME}`, the operators `:-` `-` `:?` `?` `:+` `+`, and `$$` for one `$`.
    /// A `$` that starts none of these is kept, as in `$5` or `$(date)`.
    mutating func expand(_ text: String) throws -> String {
        guard text.contains("$") else { return text }
        // Scalars, not characters: "\r\n" or an accent would otherwise hide what follows a `$`.
        let input = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        var index = 0
        while index < input.count {
            let next = index + 1 < input.count ? input[index + 1] : nil
            guard input[index] == "$", let next else {
                output.append(input[index])
                index += 1
                continue
            }
            if next == "$" {
                output.append("$")
                index += 2
            } else if next == "{" {
                guard let end = Self.closingBrace(in: input, from: index + 1) else {
                    throw Problem.invalid
                }
                output.append(contentsOf: try expandBraces(input[(index + 2)..<end]).unicodeScalars)
                index = end + 1
            } else {
                let name = Self.name(at: input[(index + 1)...])
                output.append(contentsOf: name.isEmpty ? "$".unicodeScalars : value(of: name).unicodeScalars)
                index += 1 + name.unicodeScalars.count
            }
        }
        return String(output)
    }

    /// Expand what stands between `${` and `}`.
    private mutating func expandBraces(_ body: ArraySlice<Unicode.Scalar>) throws -> String {
        let name = Self.name(at: body)
        var rest = body.dropFirst(name.unicodeScalars.count)
        guard !name.isEmpty else { throw Problem.invalid }
        if rest.isEmpty { return value(of: name) }

        // With a colon an empty value counts as missing.
        let colon = rest.first == ":"
        if colon { rest = rest.dropFirst() }
        let current = lookup(name)
        let present = current.map { !(colon && $0.isEmpty) } ?? false
        let argument = Self.string(rest.dropFirst())

        // The argument is expanded only when it is used, so a `:?` inside it cannot fail early.
        switch rest.first {
        case "-": return present ? current ?? "" : try expand(argument)
        case "+": return present ? try expand(argument) : ""
        case "?":
            if present { return current ?? "" }
            let message = try expand(argument)
            throw Problem(text: "required variable \(name) is missing a value" + (message.isEmpty ? "" : ": \(message)"))
        default: throw Problem.invalid
        }
    }

    /// Everything that has a value here. A file this one includes sees it, and it wins over that file's own env files.
    var all: [String: String] {
        fromFiles.merging(fixed) { _, new in new }
    }

    private func lookup(_ name: String) -> String? {
        fixed[name] ?? fromFiles[name]
    }

    private mutating func value(of name: String) -> String {
        if let value = lookup(name) { return value }
        unset.insert(name)
        return ""
    }

    private static func name(at input: ArraySlice<Unicode.Scalar>) -> String {
        guard let first = input.first, first == "_" || (first.isASCII && first.properties.isAlphabetic) else { return "" }
        return string(input.prefix { $0 == "_" || ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) })
    }

    /// The `}` that closes the `{` at `start`. Inner braces count; if they do not pair up, the last `}` is taken.
    private static func closingBrace(in input: [Unicode.Scalar], from start: Int) -> Int? {
        var depth = 0
        for index in start..<input.count {
            if input[index] == "{" { depth += 1 }
            if input[index] == "}" {
                depth -= 1
                if depth == 0 { return index }
            }
        }
        return input[start...].lastIndex(of: "}")
    }

    private static func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    // MARK: - Env files

    /// Add the variables of an env file. Later lines and files win, and a value may use the ones before it.
    mutating func read(envFile content: String) throws {
        var rest = Substring(content.replacingOccurrences(of: "\r\n", with: "\n"))
        if rest.first == "\u{FEFF}" { rest.removeFirst() }

        while !rest.isEmpty {
            let line = rest.prefix { $0 != "\n" }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), let separator = line.firstIndex(where: { $0 == "=" || $0 == ":" }) else {
                // A name alone takes the value of the shell or an earlier file.
                if !trimmed.hasPrefix("#"), let value = lookup(trimmed) { fromFiles[trimmed] = value }
                rest = rest[line.endIndex...].dropFirst()
                continue
            }
            var key = line[..<separator].trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("export"), key.dropFirst(6).first?.isWhitespace == true {
                key = key.dropFirst(6).trimmingCharacters(in: .whitespaces)
            }

            let start = line[line.index(after: separator)...].drop { $0 == " " || $0 == "\t" }
            do {
                if let quote = start.first, quote == "\"" || quote == "'" {
                    // A quoted value may go on over several lines.
                    let body = rest[start.startIndex...].dropFirst()
                    guard let end = Self.closingQuote(quote, in: body) else {
                        throw Problem(text: "the quote is never closed")
                    }
                    let after = body[end...].dropFirst().prefix { $0 != "\n" && $0 != "#" }
                    guard !after.contains(where: { $0 == "'" || $0 == "\"" }) else {
                        throw Problem(text: "a quote inside the quotes")
                    }
                    let quoted = String(body[..<end])
                    fromFiles[key] = quote == "'"
                        ? quoted.replacingOccurrences(of: "\\'", with: "'")
                        : try expand(Self.unescape(quoted))
                    rest = body[end...].drop { $0 != "\n" }.dropFirst()
                } else {
                    let value = start.range(of: " #").map { start[..<$0.lowerBound] } ?? start
                    fromFiles[key] = try expand(value.trimmingCharacters(in: .whitespaces))
                    rest = rest[line.endIndex...].dropFirst()
                }
            } catch let problem as Problem {
                if problem.text.hasPrefix("required variable") {
                    throw MockerError.composeParseError("\(key) in the env file: \(problem.text)")
                }
                // Names the key only: the value may be a password.
                throw MockerError.composeParseError(
                    "the value of \(key) in the env file cannot be read: check its quotes and ${...}, and write single quotes around a value with a plain $")
            }
        }
    }

    private static func closingQuote(_ quote: Character, in text: Substring) -> Substring.Index? {
        var escaped = false
        for index in text.indices {
            if escaped {
                escaped = false
            } else if text[index] == "\\" {
                escaped = true
            } else if text[index] == quote {
                return index
            }
        }
        return nil
    }

    /// Resolve the escapes of a double-quoted value. `\$` becomes `$$`, which `expand` turns into one `$`.
    private static func unescape(_ text: String) -> String {
        let known: [Character: String] = ["n": "\n", "r": "\r", "t": "\t", "\\": "\\", "\"": "\"", "$": "$$"]
        var result = ""
        var escaped = false
        for character in text {
            if escaped {
                result += known[character] ?? "\\\(character)"
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                result.append(character)
            }
        }
        return result
    }
}
