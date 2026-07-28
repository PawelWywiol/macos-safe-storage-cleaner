import AppKit
import Foundation
import SafeStorageCore

// Two entry points from one binary. `--scan` is how the catalog gets verified against a real
// machine without launching a UI, and it is what CI runs.
if CommandLine.arguments.contains("--scan") {
    try await CommandLineReport.run(dryRun: CommandLine.arguments.contains("--dry-run"))
    exit(0)
}

// `--clean <id>` acts for real, on exactly one named safe-tier rule. Everything still goes to
// the Trash, so the escape hatch is Finder's "Put Back"; `--undo` exercises the in-app path.
if let index = CommandLine.arguments.firstIndex(of: "--clean"),
    index + 1 < CommandLine.arguments.count
{
    try await CommandLineReport.clean(
        ruleID: CommandLine.arguments[index + 1],
        thenUndo: CommandLine.arguments.contains("--undo"))
    exit(0)
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
