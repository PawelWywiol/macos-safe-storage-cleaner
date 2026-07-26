import AppKit
import Foundation
import SafeStorageCore

// Two entry points from one binary. `--scan` is how the catalog gets verified against a real
// machine without launching a UI, and it is what CI runs.
if CommandLine.arguments.contains("--scan") {
    try await CommandLineReport.run(dryRun: CommandLine.arguments.contains("--dry-run"))
    exit(0)
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
