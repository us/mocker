import ArgumentParser
import MockerKit

struct ImageListOptions: ParsableArguments {
    @Flag(name: .shortAndLong, help: "Only show image IDs")
    var quiet = false

    @Flag(name: .shortAndLong, help: "Show all images (default hides intermediate images)")
    var all = false

    @Option(name: .shortAndLong, parsing: .singleValue, help: "Filter output based on conditions provided")
    var filter: [String] = []

    @Option(name: .long, help: "Format output using a custom template")
    var format: String?

    @Flag(name: .long, help: "Show digests")
    var digests = false

    @Flag(name: .customLong("no-trunc"), help: "Don't truncate output")
    var noTrunc = false

    @Flag(name: .long, help: "List images in tree format (experimental)")
    var tree = false

    func render() async throws {
        // --all/--digests/--tree are accepted for Docker compatibility but are no-ops;
        // ImageInfo has no intermediate-image, digest, or parent-tree data. Wire them
        // up when ImageManager surfaces that data.
        let config = MockerConfig()
        let manager = try ImageManager(config: config)
        let images = try filtered(try await manager.list())

        if quiet {
            for image in images {
                print(noTrunc ? image.id : image.shortID)
            }
            return
        }

        if let format, format != "table" {
            for line in try formatted(images, format) { print(line) }
            return
        }

        let headers = ["Repository", "Tag", "Image ID", "Created", "Size"]
        let rows = images.map { img in
            [
                img.repository,
                img.tag,
                noTrunc ? img.id : img.shortID,
                img.createdAgo,
                img.sizeString,
            ]
        }
        TableFormatter.print(headers: headers, rows: rows)
    }

    /// Render the images through a `--format` template. Pure; safe to unit-test.
    func formatted(_ images: [ImageInfo], _ format: String) throws -> [String] {
        try ListFormat.lines(format, records: images.map { img in
            [
                "ID": noTrunc ? img.id : img.shortID, "Repository": img.repository, "Tag": img.tag,
                "Digest": "<none>", "CreatedAt": img.createdAgo, "CreatedSince": img.createdAgo, "Size": img.sizeString,
                "Labels": img.labels.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ","),
            ]
        }, headings: [
            "ID": "Image ID", "Repository": "Repository", "Tag": "Tag", "Digest": "Digest",
            "CreatedAt": "Created At", "CreatedSince": "Created", "Size": "Size", "Labels": "Labels",
        ])
    }

    /// Apply Docker-style `--filter` predicates. Pure; safe to unit-test.
    func filtered(_ images: [ImageInfo]) throws -> [ImageInfo] {
        var images = images
        for (key, values) in try ListFilter.grouped(filter, supported: ["dangling", "reference", "label"]) {
            switch key {
            case "dangling":
                // The same set `image prune` removes, so `rmi $(images -qf dangling=true)`
                // deletes only untagged builds. Any other value must fail rather than match all.
                let wanted: [Bool] = try values.map { value in
                    switch value.lowercased() {
                    case "true", "1": true
                    case "false", "0": false
                    default: throw MockerError.operationFailed("invalid filter 'dangling=\(value)'")
                    }
                }
                images = images.filter { wanted.contains(ImageManager.isDangling($0)) }
            case "reference":
                // Docker matches a bare repo (any tag) or an exact repo:tag, by the name
                // it shows: a pulled `alpine` is stored as `docker.io/library/alpine`.
                // Glob (`*`) is not supported.
                images = images.filter { image in
                    [image.repository, Self.familiar(image.repository)].contains {
                        values.contains($0) || values.contains("\($0):\(image.tag)")
                    }
                }
            case "label":
                images = images.filter { image in values.allSatisfy { ListFilter.labels(image.labels, match: $0) } }
            default:
                break  // unreachable: `parse` rejected every other key
            }
        }
        return images
    }

    /// `alpine` for `docker.io/library/alpine`, `acme/app` for `docker.io/acme/app`.
    private static func familiar(_ repository: String) -> String {
        for prefix in ["docker.io/library/", "docker.io/"] where repository.hasPrefix(prefix) {
            return String(repository.dropFirst(prefix.count))
        }
        return repository
    }
}
