import Foundation
import Testing

@testable import SafeStorageCore

@Suite("RuleCatalog")
struct RuleCatalogTests {

    private func loadCatalog() throws -> (RuleCatalog, Denylist) {
        (try RuleCatalog.bundled(), try Denylist.bundled())
    }

    /// The single most important test in the project: the shipped catalog must not contain a
    /// rule that would delete something the denylist protects.
    @Test("The shipped catalog has no defects")
    func catalogIsClean() throws {
        let (catalog, denylist) = try loadCatalog()
        let defects = catalog.defects(against: denylist)
        #expect(defects.isEmpty, "\(defects.map(\.description))")
    }

    @Test("Every rule cites a source URL")
    func everyRuleHasASource() throws {
        let (catalog, _) = try loadCatalog()
        for rule in catalog.rules {
            #expect(rule.source.hasPrefix("https://"), "rule '\(rule.id)' has no https source")
        }
    }

    @Test("Every rule explains what is lost")
    func everyRuleExplainsTheCost() throws {
        let (catalog, _) = try loadCatalog()
        for rule in catalog.rules {
            #expect(!rule.reclaims.isEmpty, "rule '\(rule.id)' does not say what it costs")
            #expect(!rule.title.isEmpty, "rule '\(rule.id)' has no title")
            #expect(!rule.app.isEmpty, "rule '\(rule.id)' has no app label")
        }
    }

    @Test("Rule identifiers are unique")
    func identifiersAreUnique() throws {
        let (catalog, _) = try loadCatalog()
        #expect(Set(catalog.rules.map(\.id)).count == catalog.rules.count)
    }

    @Test("No rule shells out")
    func noShellExecution() throws {
        let (catalog, _) = try loadCatalog()
        for rule in catalog.rules {
            for bin in rule.action.bins ?? [] {
                let name = (bin as NSString).lastPathComponent
                #expect(
                    !["sh", "bash", "zsh", "env", "open", "osascript"].contains(name),
                    "rule '\(rule.id)' runs through '\(name)'")
            }
        }
    }

    @Test("Every command rule offers at least one absolute executable candidate")
    func commandsAreAbsolute() throws {
        let (catalog, _) = try loadCatalog()
        for rule in catalog.rules where rule.action.kind == .command {
            let bins = try #require(rule.action.bins, "rule '\(rule.id)' has no bins")
            #expect(!bins.isEmpty)
            for bin in bins {
                #expect(
                    FilePath.lexical(bin).hasPrefix("/"),
                    "rule '\(rule.id)' has non-absolute candidate '\(bin)'")
            }
        }
    }

    /// Regression: the shipped catalog had two `executablePath` matchers whose values were not
    /// absolute paths ("/biome", "/GradleDaemon"). Prefix matching meant they could never fire,
    /// so both daemon guards existed only on paper.
    @Test("No rule declares a process guard that can never fire")
    func noDeadProcessGuards() throws {
        let (catalog, _) = try loadCatalog()
        for rule in catalog.rules {
            for matcher in rule.requiresQuit {
                #expect(!matcher.value.isEmpty, "rule '\(rule.id)' has an empty matcher")
                if matcher.kind == .executablePath {
                    let message =
                        "rule '\(rule.id)': executablePath '\(matcher.value)' is not an "
                        + "absolute path, so the prefix match can never succeed"
                    #expect(matcher.value.hasPrefix("/"), Comment(rawValue: message))
                }
            }
        }
    }

    @Test("A dead process guard is reported as a catalog defect")
    func deadGuardIsADefect() {
        let rule = Rule(
            id: "dead", app: "X", title: "Cache", tier: .safe, detect: "/tmp",
            action: .init(kind: .removeContents, path: "/tmp/x"),
            requiresQuit: [.init(kind: .executablePath, value: "/daemon", displayName: "D")],
            reclaims: "n/a", source: "https://example.com")

        // "/daemon" is absolute, so it is accepted; "daemon" is not.
        let bad = Rule(
            id: "dead2", app: "X", title: "Cache", tier: .safe, detect: "/tmp",
            action: .init(kind: .removeContents, path: "/tmp/x"),
            requiresQuit: [.init(kind: .executablePath, value: "daemon", displayName: "D")],
            reclaims: "n/a", source: "https://example.com")

        let denylist = Denylist(entries: [])
        #expect(RuleCatalog(version: 1, rules: [rule]).defects(against: denylist).isEmpty)
        #expect(!RuleCatalog(version: 1, rules: [bad]).defects(against: denylist).isEmpty)
    }

    @Test("Protected rules are never deletable")
    func protectedRulesAreReportOnly() throws {
        let (catalog, _) = try loadCatalog()
        for rule in catalog.rules(in: .protected) {
            #expect(rule.action.kind == .reportOnly, "rule '\(rule.id)' is protected but deletable")
            #expect(rule.isReportOnly)
        }
    }

    /// Rules whose paths live where a GUI application keeps its running state must name that
    /// application, so the app can grey the row out instead of corrupting a live LevelDB or
    /// SQLite WAL.
    ///
    /// The exemptions are directories that merely *sit* under Application Support without
    /// belonging to a running app — command-line tools that happen to use the standard
    /// location for their own cache.
    @Test(
        "Rules that delete inside an application's data name a process to quit",
        arguments: [
            "~/Library/Application Support/", "~/Library/Caches/Google/Chrome",
            "~/Library/Caches/BraveSoftware", "~/Library/Caches/Firefox",
        ])
    func appDataRulesRequireQuit(prefix: String) throws {
        let exemptBecauseNotAGUIApp: Set<String> = ["virtualenv.app-data"]

        let (catalog, _) = try loadCatalog()
        let expected = FilePath.lexical(prefix)
        for rule in catalog.rules
        where rule.action.kind != .reportOnly
            && !exemptBecauseNotAGUIApp.contains(rule.id)
            && FilePath.lexical(rule.action.path ?? "").hasPrefix(expected)
        {
            #expect(
                !rule.requiresQuit.isEmpty,
                "rule '\(rule.id)' touches live app data but names no process to quit")
        }
    }

    @Test("A rule for a tool that is not installed is simply inactive")
    func uninstalledToolsAreInactive() {
        let rule = Rule(
            id: "ghost", app: "Ghost", title: "Cache", tier: .safe,
            detect: "~/.this-tool-was-never-installed-9f3a",
            action: .init(kind: .removeContents, path: "~/.this-tool-was-never-installed-9f3a"),
            reclaims: "n/a", source: "https://example.com")
        let catalog = RuleCatalog(version: 1, rules: [rule])

        #expect(catalog.activeRules().isEmpty)
        #expect(rule.targetPaths.isEmpty)
    }

    @Test("Detection and target globs expand against the real filesystem")
    func globExpansion() throws {
        let tree = try TempTree()
        defer { tree.cleanup() }
        try tree.directory("Chrome/Default/Cache")
        try tree.directory("Chrome/Profile 1/Cache")
        try tree.directory("Chrome/Profile 2/Other")

        let matches = FilePath.expandGlob("\(tree.root.path)/Chrome/*/Cache")
        #expect(matches.count == 2)
        #expect(matches.allSatisfy { $0.hasSuffix("/Cache") })
    }

    @Test("A glob that matches nothing yields nothing rather than the literal pattern")
    func emptyGlob() {
        #expect(FilePath.expandGlob("/nonexistent-9f3a/*/cache").isEmpty)
    }

    @Test(
        "The catalog covers this machine's biggest reclaimable areas",
        arguments: ["uv.cache", "chromium.chrome.http-cache", "pnpm.store", "vscode.cache"])
    func coversKnownBigItems(ruleID: String) throws {
        let (catalog, _) = try loadCatalog()
        #expect(catalog.rules.contains { $0.id == ruleID })
    }
}
