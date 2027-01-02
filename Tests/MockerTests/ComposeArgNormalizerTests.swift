import Testing
@testable import Mocker

@Suite("ComposeArgNormalizer Tests")
struct ComposeArgNormalizerTests {

    @Test("Relocates repeated -f before the subcommand to after it")
    func relocateRepeatedFile() {
        let out = ComposeArgNormalizer.reorder(["compose", "-f", "a.yaml", "-f", "b.yaml", "pull"])
        #expect(out == ["compose", "pull", "-f", "a.yaml", "-f", "b.yaml"])
    }

    @Test("Leaves flags already after the subcommand untouched")
    func keepsTrailingFlags() {
        let out = ComposeArgNormalizer.reorder(["compose", "pull", "-f", "a.yaml"])
        #expect(out == ["compose", "pull", "-f", "a.yaml"])
    }

    @Test("Relocates --project-name and preserves trailing subcommand flags")
    func relocateProjectName() {
        let out = ComposeArgNormalizer.reorder(["compose", "-p", "proj", "up", "-d"])
        #expect(out == ["compose", "up", "-p", "proj", "-d"])
    }

    @Test("Keeps the equals-form as a single token")
    func equalsForm() {
        let out = ComposeArgNormalizer.reorder(["compose", "-f=a.yaml", "config"])
        #expect(out == ["compose", "config", "-f=a.yaml"])
    }

    @Test("Mixed before/after -f both end up after the subcommand in order")
    func mixedBeforeAfter() {
        let out = ComposeArgNormalizer.reorder(["compose", "-f", "a.yaml", "pull", "-f", "b.yaml"])
        #expect(out == ["compose", "pull", "-f", "a.yaml", "-f", "b.yaml"])
    }

    @Test("Non-compose argv is returned untouched")
    func nonCompose() {
        let out = ComposeArgNormalizer.reorder(["run", "-p", "80:80", "nginx"])
        #expect(out == ["run", "-p", "80:80", "nginx"])
    }

    @Test("Compose with no subcommand verb is returned untouched")
    func noSubcommand() {
        let out = ComposeArgNormalizer.reorder(["compose", "-f", "a.yaml"])
        #expect(out == ["compose", "-f", "a.yaml"])
    }

    @Test("A flag whose value looks like a flag does not swallow the next flag")
    func missingValueNotSwallowed() {
        // No subcommand verb after -f/-p, so it returns unchanged — but the point
        // is that -p is not consumed as the value of -f.
        let out = ComposeArgNormalizer.reorder(["compose", "-f", "-p"])
        #expect(out == ["compose", "-f", "-p"])
    }

    @Test("Relocates a global --dry-run placed before the subcommand")
    func relocateDryRun() {
        let out = ComposeArgNormalizer.reorder(["compose", "--dry-run", "up", "-d"])
        #expect(out == ["compose", "up", "--dry-run", "-d"])
    }

    @Test("Relocates --dry-run alongside value flags")
    func relocateDryRunWithFile() {
        let out = ComposeArgNormalizer.reorder(["compose", "-f", "a.yaml", "--dry-run", "build"])
        #expect(out == ["compose", "build", "-f", "a.yaml", "--dry-run"])
    }

    @Test("-f means follow after logs and force after rm, unless a Compose file follows it", arguments: [
        ("logs -f", "logs --follow"),
        ("logs -f web", "logs --follow web"),
        ("logs web -f", "logs web --follow"),
        ("logs -f --tail 5 web", "logs --follow --tail 5 web"),
        ("logs -ft web", "logs --follow --timestamps web"),
        ("logs -fn 5", "logs --follow -n 5"),
        ("logs -f docker-compose.yaml", "logs -f docker-compose.yaml"),
        ("logs -f a.yml -f", "logs -f a.yml --follow"),
        ("logs -f -", "logs -f -"),
        ("logs -- -f", "logs -- -f"),
        ("logs --file a.txt", "logs --file a.txt"),
        ("rm -f", "rm --force"),
        ("rm -f web", "rm --force web"),
        ("rm -sf web", "rm --stop --force web"),
        ("rm -fsv", "rm --force --stop --volumes"),
        ("rm -s -f", "rm -s --force"),
        ("rm -f compose.yaml", "rm -f compose.yaml"),
        ("rm -sv", "rm -sv"),
        ("up -f web", "up -f web"),
        ("config -f a.yaml", "config -f a.yaml"),
    ])
    func shortF(typed: String, read: String) {
        let split = { (line: String) in ["compose"] + line.split(separator: " ").map(String.init) }
        #expect(ComposeArgNormalizer.reorder(split(typed)) == split(read))
    }

    @Test("Before the subcommand -f stays the Compose file, whatever its name")
    func fileBeforeSubcommand() {
        let out = ComposeArgNormalizer.reorder(["compose", "-f", "stack", "logs", "-f"])
        #expect(out == ["compose", "logs", "-f", "stack", "--follow"])
    }
}
