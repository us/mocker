import Foundation

/// Reorders a top-level `mocker compose` argument vector so that Docker-style
/// global flags placed BEFORE the subcommand (e.g. `compose -f a.yaml -f b.yaml pull`)
/// are relocated to AFTER the subcommand token, where swift-argument-parser's
/// per-subcommand `@OptionGroup` can actually parse them.
///
/// Only the compose-level global options `-f`/`--file`, `-p`/`--project-name`,
/// `--project-directory`, `--profile` and the valueless `--dry-run` are relocated; everything
/// else is left exactly where it is so the parser's normal validation and error
/// messages are preserved. This is a pure function so it can be unit-tested
/// without spawning the CLI.
enum ComposeArgNormalizer {
    /// Flags that take a separate value token and may legitimately appear before
    /// the compose subcommand (Docker places them there).
    private static let valueFlags: Set<String> = [
        "-f", "--file",
        "-p", "--project-name",
        "--project-directory",
        "--profile",
    ]

    /// Valueless global flags Docker also accepts before the subcommand.
    private static let boolFlags: Set<String> = ["--dry-run"]

    /// Subcommands in which Docker reads `-f` as their own flag, with the short flags it
    /// can be combined with. Everywhere else `-f` is the Compose file.
    private static let shortFlags: [String: [Character: String]] = [
        "logs": ["f": "--follow", "t": "--timestamps"],
        "rm": ["f": "--force", "s": "--stop", "v": "--volumes"],
    ]

    /// `logs -f` follows and `rm -f` forces. A file name after `-f` keeps it the Compose file,
    /// as mocker has always read it there.
    private static func expandShortF(_ args: ArraySlice<String>, after subcommand: String) -> [String] {
        guard let flags = shortFlags[subcommand] else { return Array(args) }
        var result: [String] = []
        for index in args.indices {
            let token = args[index]
            if token == "--" { return result + args[index...] }
            let next = index + 1 < args.endIndex ? args[index + 1] : ""
            let namesFile = token == "-f" && (next == "-" || next.hasSuffix(".yml") || next.hasSuffix(".yaml"))
            let letters = token.dropFirst().prefix { flags[$0] != nil }
            let rest = token.dropFirst(1 + letters.count)
            // `-n` takes a value, so in `logs` it may end the group.
            guard !namesFile, token.hasPrefix("-"), letters.contains("f"),
                  rest.isEmpty || (subcommand == "logs" && rest.first == "n") else {
                result.append(token)
                continue
            }
            result += letters.compactMap { flags[$0] }
            if !rest.isEmpty { result.append("-\(rest)") }
        }
        return result
    }

    static func reorder(_ args: [String]) -> [String] {
        guard args.first == "compose" else { return args }

        var relocated: [String] = []   // global flags to move after the subcommand
        var leading: [String] = []      // other pre-subcommand tokens (left untouched)
        var index = 1
        var subcommandIndex: Int?

        while index < args.count {
            let token = args[index]

            // The first non-flag token is the subcommand verb.
            if !token.hasPrefix("-") {
                subcommandIndex = index
                break
            }

            // Equals-form (`--file=a.yaml` / `-f=a.yaml`): relocate as a single token.
            if let eq = token.firstIndex(of: "="),
               valueFlags.contains(String(token[token.startIndex..<eq])) {
                relocated.append(token)
                index += 1
                continue
            }

            if boolFlags.contains(token) {
                relocated.append(token)
                index += 1
                continue
            }

            if valueFlags.contains(token) {
                relocated.append(token)
                // Consume the following value token unless it is itself a flag
                // (missing value — let ArgumentParser report it normally).
                if index + 1 < args.count, !args[index + 1].hasPrefix("-") {
                    relocated.append(args[index + 1])
                    index += 2
                } else {
                    index += 1
                }
                continue
            }

            // Unknown pre-subcommand flag: leave it in place so the parser errors
            // exactly as it does today (no behaviour change for these).
            leading.append(token)
            index += 1
        }

        // No subcommand verb found (e.g. `compose -f a.yaml` with no verb): leave
        // args untouched so ArgumentParser produces its normal help/usage output.
        guard let subIdx = subcommandIndex else { return args }

        var result: [String] = ["compose"]
        result.append(contentsOf: leading)
        result.append(args[subIdx])
        result.append(contentsOf: relocated)
        if subIdx + 1 < args.count {
            result.append(contentsOf: expandShortF(args[(subIdx + 1)...], after: args[subIdx]))
        }
        return result
    }
}
