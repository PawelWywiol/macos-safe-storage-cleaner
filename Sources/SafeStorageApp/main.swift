import AppKit
import Foundation
import SafeStorageCore

// Two entry points from one binary. `--scan` is how the catalog gets verified against a real
// machine without launching a UI, and it is what CI runs.
if CommandLine.arguments.contains("--scan") {
    try await CommandLineReport.run(dryRun: CommandLine.arguments.contains("--dry-run"))
    exit(0)
}

// `--clean <id>` acts for real, on exactly one named safe-tier rule. Everything goes to the
// Trash, but Finder's "Put Back" does not work on items trashed programmatically — the only
// route back is `--undo`, which exercises the same undo map the panel's button uses.
if let index = CommandLine.arguments.firstIndex(of: "--clean"),
    index + 1 < CommandLine.arguments.count
{
    try await CommandLineReport.clean(
        ruleID: CommandLine.arguments[index + 1],
        thenUndo: CommandLine.arguments.contains("--undo"))
    exit(0)
}

// `--projects <folder>` reports what a project sweep would find. Read-only unless
// `--sweep <id>` is added, which then acts on the single smallest candidate of that kind.
if let index = CommandLine.arguments.firstIndex(of: "--projects"),
    index + 1 < CommandLine.arguments.count
{
    let sweep = CommandLine.arguments.firstIndex(of: "--sweep")
        .flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
    try CommandLineReport.projects(
        root: CommandLine.arguments[index + 1],
        sweepID: sweep,
        thenUndo: CommandLine.arguments.contains("--undo"))
    exit(0)
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
