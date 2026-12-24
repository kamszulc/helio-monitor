// Talks to a real strap from a Mac. Start it with scripts/probe.sh: macOS asks for Bluetooth permission only
// for an app that says why it needs it.
import Foundation

// An app starts in `/`; the script says where it was called, for relative paths.
if let folder = ProcessInfo.processInfo.environment["HELIO_PROBE_DIRECTORY"] {
    guard FileManager.default.changeCurrentDirectoryPath(folder) else { fatalError("no working folder") }
}

let code = await Probe.run(Array(CommandLine.arguments.dropFirst()))
// The script reads it from here, because `open` does not pass exit codes on.
Probe.log("exit code \(code)")
exit(code)
