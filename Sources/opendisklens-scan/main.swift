import Foundation
import OpenDiskLensCore

// Headless verification harness. The point is that scan totals can be diffed
// against du(1) from a shell, with no UI in the way:
//
//   ./opendisklens-scan ~/Downloads
//   du -sk ~/Downloads

let rawArgs = Array(CommandLine.arguments.dropFirst())

// Exercises delete + undo on files it creates itself. Takes no path, so nothing
// the caller types can aim it at real data.
if rawArgs.contains("--selftest-trash") {
    exit(SelfTest.runTrashCycle())
}


// --apps is a dry-run inspection of the uninstaller. Read-only by construction:
// there is no flag that makes it delete.
if let appsIndex = rawArgs.firstIndex(of: "--apps") {
    let filter = rawArgs.indices.contains(appsIndex + 1)
        && !rawArgs[appsIndex + 1].hasPrefix("-")
        ? rawArgs[appsIndex + 1] : nil
    UninstallCLI.run(filter: filter)
    exit(0)
}

// Flags that consume the argument after them, so their value is never mistaken
// for the target path. Without this, `opendisklens-scan --top 5` scanned a folder
// literally named "5" and cheerfully reported it as empty.
let valueFlags: Set<String> = ["--top", "--workers", "--apps"]
var positional: [String] = []
var cursor = 0
while cursor < rawArgs.count {
    let argument = rawArgs[cursor]
    if valueFlags.contains(argument) {
        cursor += 2
        continue
    }
    if argument.hasPrefix("-") {
        cursor += 1
        continue
    }
    positional.append(argument)
    cursor += 1
}

guard let target = positional.first else {
    let usage = """
        usage: opendisklens-scan <path> [--top N] [--cross-mounts] [--workers N]
               opendisklens-scan --apps [name]      dry-run uninstall inspection

        """
    FileHandle.standardError.write(Data(usage.utf8))
    exit(2)
}

let path = (target as NSString).expandingTildeInPath
let crossMounts = rawArgs.contains("--cross-mounts")
var topN = 15
if let i = rawArgs.firstIndex(of: "--top"), i + 1 < rawArgs.count, let n = Int(rawArgs[i + 1]) {
    topN = n
}

var workers = 0   // 0 = auto
if let i = rawArgs.firstIndex(of: "--workers"), i + 1 < rawArgs.count,
   let n = Int(rawArgs[i + 1]) { workers = n }

let engine = ScanEngine(options: ScanOptions(crossMounts: crossMounts, workers: workers))

// Only animate progress when stderr is a terminal. Redirected into a file or a
// pipe, carriage returns produce one enormous unreadable line.
let interactive = isatty(STDERR_FILENO) == 1
var lastLine = 0
let result = engine.scan(rootPath: path, onProgress: interactive ? { p in
    let line = "  \(p.filesSeen) files, \(ByteFormat.string(p.bytesSeen))"
    FileHandle.standardError.write(Data(("\r" + line.padding(
        toLength: max(lastLine, line.count), withPad: " ", startingAt: 0)).utf8))
    lastLine = line.count
} : nil)
if interactive { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) }

// Say plainly what happened to the target before printing numbers about it.
// A missing folder reported as "unreadable — Full Disk Access?" would send the
// user to grant sweeping permissions for a path that never existed.
if let message = result.rootStatus.message {
    let stream = result.rootStatus.isFailure ? FileHandle.standardError : FileHandle.standardOutput
    stream.write(Data("\(result.rootPath): \(message)\n".utf8))
    if result.rootStatus.isFailure { exit(1) }
}

let a = result.arena
print("path            \(result.rootPath)")
print("on disk         \(ByteFormat.string(result.totalOnDisk))  (\(result.totalOnDisk) bytes)")
print("logical         \(ByteFormat.string(result.totalLogical))")
print("files           \(result.totalFiles)")
print("nodes           \(a.count)  (~\(a.bytesPerNode) bytes/node, \(ByteFormat.string(Int64(a.count * a.bytesPerNode))) resident)")
print("elapsed         \(String(format: "%.2fs", result.elapsed))  (\(Int(Double(result.totalFiles) / max(result.elapsed, 0.001))) files/s, \(result.workersUsed) workers)")
print("hard links      \(result.hardLinksDeduped) deduped")

if !result.boundariesSkipped.isEmpty {
    print("boundaries      \(result.boundariesSkipped.count) not descended")
    for p in result.boundariesSkipped.prefix(8) { print("                \(p)") }
}
if !result.deniedPaths.isEmpty {
    print("denied          \(result.deniedPaths.count) directories unreadable (Full Disk Access?)")
    for p in result.deniedPaths.prefix(8) { print("                \(p)") }
}

if rawArgs.contains("--volumes") { Report.volumes(result) }
if rawArgs.contains("--categories") { Report.categories(result) }
if rawArgs.contains("--lists") { Report.smartLists(result, limit: topN) }
if rawArgs.contains("--duplicates") { Report.duplicates(result, limit: topN) }
if rawArgs.contains("--dev") { Report.devArtifacts(result, limit: topN) }
if rawArgs.contains("--all") {
    Report.volumes(result)
    Report.categories(result)
    Report.devArtifacts(result, limit: topN)
    Report.smartLists(result, limit: topN)
    Report.duplicates(result, limit: topN)
}

// Biggest immediate children, which is the answer to "where did it go".
print("")
print("largest under root:")
let kids = a.children(0)
    .map { (idx: $0, size: a.onDisk($0)) }
    .sorted { $0.size > $1.size }
    .prefix(topN)
let width = kids.map { a.name($0.idx).count }.max() ?? 0
for k in kids where k.size > 0 {
    let name = a.name(k.idx).padding(toLength: width, withPad: " ", startingAt: 0)
    let share = result.totalOnDisk > 0 ? Double(k.size) / Double(result.totalOnDisk) * 100 : 0
    print(String(format: "  %@  %10@  %5.1f%%", name, ByteFormat.string(k.size) as NSString, share))
}
