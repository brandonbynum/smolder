import Foundation
import Darwin

// Runs the scanner and cleaner on a throwaway home folder. Nothing outside it is touched, and the
// package tools are stand-ins, because the real ones would clear the real caches.

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "  ok    \(what)" : "  FAIL  \(what)")
    if !ok { failures += 1 }
}

let fm = FileManager.default
let base = fm.temporaryDirectory.resolvingSymlinksInPath().path.replacingOccurrences(of: #"^/var/"#, with: "/private/var/", options: .regularExpression)
    + "/smolder-test-\(getpid())"
let home = base + "/home", clones = base + "/X", apps = base + "/Applications"
defer { try? fm.removeItem(atPath: base) }

func folder(_ path: String) { try! fm.createDirectory(atPath: path, withIntermediateDirectories: true) }
func file(_ path: String, mb: Int = 1) {
    folder((path as NSString).deletingLastPathComponent)
    var data = Data(count: mb << 20)
    data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
    try! data.write(to: URL(fileURLWithPath: path))
}
func exists(_ path: String) -> Bool { fm.fileExists(atPath: path) }
func mb(_ bytes: UInt64) -> Double { Double(bytes) / 1_048_576 }
func near(_ bytes: UInt64, _ expected: Double) -> Bool { abs(mb(bytes) - expected) < 0.2 }
func fakeTool(_ name: String, _ script: String) {
    folder(home + "/.local/bin")
    try! "#!/bin/sh\n\(script)\n".write(toFile: home + "/.local/bin/" + name, atomically: true, encoding: .utf8)
    chmod(home + "/.local/bin/" + name, 0o755)
}
func app(_ name: String, id: String, updater: String? = nil) {
    let contents = "\(apps)/\(name).app/Contents"
    folder(contents + "/Resources")
    (["CFBundleIdentifier": id] as NSDictionary).write(toFile: contents + "/Info.plist", atomically: true)
    if let updater { try! "provider: x\nupdaterCacheDirName: \(updater)\n".write(toFile: contents + "/Resources/app-update.yml", atomically: true, encoding: .utf8) }
}

let caches = home + "/Library/Caches"
let catalog = CleanupCatalog(home: home, cloneFolder: clones, appFolders: [apps])
func target(_ path: String) -> CleanupTarget? { catalog.items().flatMap(\.targets).first { $0.path == path } }

print("Sizes")
file(home + "/sizes/a/one", mb: 4)
link(home + "/sizes/a/one", home + "/sizes/a/two")
file(home + "/sizes/b/original", mb: 3)
clonefile(home + "/sizes/b/original", home + "/sizes/c-clone", 0)
file(home + "/sizes/d/linked", mb: 2)
link(home + "/sizes/d/linked", home + "/sizes/d-other-name")
symlink(home + "/sizes/a", home + "/sizes/b/link-to-a")
check(near(DiskScanner.measure(home + "/sizes/a").allocated, 4), "two names for one file count once")
check(near(DiskScanner.measure(home + "/sizes/a").reclaimable, 4), "and deleting both gives it back")
check(near(DiskScanner.measure(home + "/sizes/b").allocated, 3), "links aren't followed")
check(near(DiskScanner.measure(home + "/sizes/b").reclaimable, 0), "a cloned file gives nothing back")
check(near(DiskScanner.measure(home + "/sizes/d").reclaimable, 0), "a file also linked from elsewhere gives nothing back")
var shared = Set<UInt64>()
_ = DiskScanner.measure(home + "/sizes/d", wantReclaimable: false, seen: &shared)
check(near(DiskScanner.measure(home + "/sizes/d-other-name", wantReclaimable: false, seen: &shared).allocated, 0), "linked files count once across folders")

print("Breakdown")
file(home + "/Code/client/secret-project/file")
file(home + "/Documents/doc")
file(home + "/Library/Messages/Attachments/photo", mb: 2)
symlink("/Applications", home + "/elsewhere")
let limited = DiskScanner.roots(home: home, fullAccess: false), full = DiskScanner.roots(home: home, fullAccess: true)
check(limited.skipped == ["Documents", "Messages"], "protected folders are left out without access: \(limited.skipped)")
check(full.skipped.isEmpty && full.roots.contains { $0.name == "Messages" }, "and included with it")
check(!full.roots.contains { $0.paths.contains(home + "/elsewhere") }, "links to other folders aren't counted")
check(full.roots.filter { $0.paths.contains { $0.contains("Code") } }.map(\.name) == ["Code"], "Code is one row with nothing from inside it")

print("History")
let day = 86_400.0, now = Date()
func totals(_ days: Double) -> DayTotals { DayTotals(date: now - days * day, bytes: ["x": UInt64(days)]) }
check(ScanStore.baseline(for: now, in: [totals(0)]) == nil, "nothing to compare on the first day")
check(ScanStore.baseline(for: now, in: [totals(0), totals(2), totals(4)])?.bytes["x"] == 4, "the oldest scan is used in the first week")
check(ScanStore.baseline(for: now, in: [totals(20), totals(8), totals(7), totals(2)])?.bytes["x"] == 7, "then the one from a week ago")
let store = ScanStore(folder: URL(fileURLWithPath: base + "/store"))
for i in stride(from: 50.0, through: 0, by: -1) { _ = store.save(ScanResult(date: now - i * day, folders: [FolderSize(name: "x", path: "x", bytes: 1)], skipped: [])) }
check((34...36).contains(store.loadHistory().count), "history stays at about 35 days: \(store.loadHistory().count)")
let count = store.loadHistory().count
check(store.save(ScanResult(date: now, folders: [], skipped: [])).count == count, "a second scan on the same day replaces the first")

print("What may be emptied")
app("Notion", id: "notion.id", updater: "notion-updater")
app("Teams", id: "com.microsoft.teams2")
file(caches + "/notion.id.ShipIt/update.x/file", mb: 2)
file(caches + "/notion-updater/update.zip", mb: 2)
file(caches + "/mystery-updater/update.zip")
file(caches + "/com.apple.Safari/cache")
file(caches + "/Homebrew/download", mb: 2)
file(caches + "/pip/http/x"); file(caches + "/pnpm/v12/x")
file(home + "/.npm/_cacache/x"); file(home + "/.npm/_npx/in-use")
file(clones + "/com.microsoft.teams2.helper.code_sign_clone/copy/x")
file(clones + "/something-else/x")
for path in [caches + "/notion.id.ShipIt", caches + "/notion-updater", caches + "/Homebrew", home + "/.npm/_cacache",
             clones + "/com.microsoft.teams2.helper.code_sign_clone"] {
    check(catalog.mayEmpty(path), "allowed: \(path.replacingOccurrences(of: base, with: ""))")
}
folder(home + "/Code/x.ShipIt"); folder(home + "/projects/a")
for path in [home, home + "/", "/", home + "/Code", home + "/Code/client", home + "/Code/client/secret-project", home + "/Code/x.ShipIt", home + "/projects/a",
             home + "/Documents", caches, caches + "/com.apple.Safari", home + "/.npm", home + "/Library/Messages/Attachments",
             caches + "/notion.id.ShipIt/../../../Code", caches + "/Homebrew/../com.apple.Safari", clones, clones + "/something-else",
             caches + "/missing.ShipIt", caches + "/notion.id.ShipIt/update.x"] {
    check(!catalog.mayEmpty(path), "refused: \(path.replacingOccurrences(of: base, with: ""))")
}
symlink(home + "/Code/client", caches + "/evil.ShipIt")
check(!catalog.mayEmpty(caches + "/evil.ShipIt"), "refused: a link to Code/client dressed up as an updater folder")
let safeTargets = catalog.items().filter(\.isSafe).flatMap(\.targets)
for target in safeTargets where !exists(target.path) { folder(target.path) }
check(safeTargets.allSatisfy { catalog.mayEmpty($0.path) }, "every safe item passes the path check: \(safeTargets.count) folders")
for target in safeTargets where !["notion-updater", "notion.id.ShipIt", "Homebrew", "pip", "pnpm", "_cacache", "com.microsoft.teams2.helper.code_sign_clone"].contains((target.path as NSString).lastPathComponent) {
    try? fm.removeItem(atPath: target.path)
}
for item in catalog.items() where !item.isSafe {
    check(item.targets.allSatisfy { !catalog.mayEmpty($0.path) }, "never emptied: \(item.title)")
}
check(target(caches + "/mystery-updater") == nil, "an updater folder with no known app isn't listed")
check(target(caches + "/notion-updater")?.ownerID == "notion.id", "an updater folder is matched to its app")

print("What counts as in use")
let notion = target(caches + "/notion-updater")!, teams = target(clones + "/com.microsoft.teams2.helper.code_sign_clone")!
check(RunningState(appIDs: ["notion.id"]).isUsing(notion), "its app is open")
check(RunningState(commands: ["\(apps)/Notion.app/Contents/Helper --x"]).isUsing(notion), "only a helper is running")
check(RunningState(appIDs: ["com.microsoft.teams2"]).isUsing(teams), "a helper's folder belongs to its app")
check(RunningState(commands: ["/tmp/copy/ShipIt notion.id.ShipIt /x/ShipItState.plist"]).isUsing(notion), "its update is waiting to install")
check(!RunningState(commands: ["/tmp/copy/ShipIt com.other.ShipIt /x/ShipItState.plist"]).isUsing(notion), "another app's waiting update doesn't count")
check(!RunningState(appIDs: ["notion.identity", "com.apple.finder"]).isUsing(notion), "a similar name doesn't count")
let npm = target(home + "/.npm/_cacache")!, uv = CleanupTarget(label: "uv", path: home + "/.cache/uv")
check(RunningState(commands: ["node /opt/homebrew/bin/npm install left-pad"]).isUsing(npm), "npm is installing")
check(RunningState(commands: ["a", "npm ci", "b"]).isUsing(npm), "a command in the middle of the list is found")
check(!RunningState(commands: ["npm exec vite dev --port 3100"]).isUsing(npm), "a dev server started by npm doesn't count")
check(RunningState(commands: ["python \(home)/.cache/uv/archive-v0/abc/bin/server"]).isUsing(uv), "a program runs from inside the folder")

let busy = RunningState(commands: (0..<1500).map { "node \($0) " + String(repeating: "some long command line npm ", count: 200) })
let started = Date()
for item in catalog.items() { for target in item.targets { _ = busy.isUsing(target) } }
check(Date().timeIntervalSince(started) < 5, String(format: "1500 long command lines are checked in %.2f s", Date().timeIntervalSince(started)))
for target in catalog.items().flatMap(\.targets) where target.busyPattern != nil {
    check((try? NSRegularExpression(pattern: target.busyPattern!)) != nil, "rule can be read: \(target.label)")
}

print("Low space notifications")
func notify(_ now: LowSpaceRule.Severity, after last: LowSpaceRule.Severity?, minutes: Double = 0) -> Bool {
    LowSpaceRule.shouldNotify(now, last: last.map { ($0, Date(timeIntervalSince1970: 0)) }, now: Date(timeIntervalSince1970: minutes * 60))
}
check(notify(.low, after: nil), "the first time space is low")
check(!notify(.low, after: .low, minutes: 60) && notify(.low, after: .low, minutes: 241), "then every four hours")
check(notify(.critical, after: .low, minutes: 1), "straight away if it gets worse")
check(!notify(.critical, after: .critical, minutes: 29) && notify(.critical, after: .critical, minutes: 31), "every half hour when critical")
check(!notify(.low, after: .critical, minutes: 31), "not when it has only got better")

print("Emptying")
let idle = RunningState()
fakeTool("npm", #"[ "$HOME" = "\#(home)" ] && [ "$*" = "cache clean --force" ] && rm -rf "$HOME/.npm/_cacache""#)
fakeTool("pip3", "exit 3")
check(catalog.empty(notion, running: RunningState(appIDs: ["notion.id"])) == .inUse && exists(caches + "/notion-updater/update.zip"), "an app in use keeps its files")
symlink(home + "/Code/client", caches + "/notion-updater/link")
check(catalog.empty(notion, running: idle) == .cleared && !exists(caches + "/notion-updater/update.zip"), "a closed app's leftovers go")
check(exists(caches + "/notion-updater") && exists(home + "/Code/client/secret-project/file"), "the folder stays, and so does what a link inside it pointed to")
check(catalog.empty(npm, running: idle) == .cleared && !exists(home + "/.npm/_cacache") && exists(home + "/.npm/_npx/in-use"), "npm's own command is used, in the right home")
check(catalog.empty(target(caches + "/pip")!, running: idle) == .failed, "a tool that fails is reported")
check(catalog.empty(target(caches + "/Homebrew")!, running: idle) == .cleared && !exists(caches + "/Homebrew/download"), "Homebrew downloads go")
check(catalog.empty(CleanupTarget(label: "client", path: home + "/Code/client"), running: idle) == .refused && exists(home + "/Code/client/secret-project/file"), "Code/client is refused even when asked for directly")
check(exists(caches + "/com.apple.Safari/cache") && exists(clones + "/something-else/x") && exists(caches + "/mystery-updater/update.zip"), "everything else is untouched")

print("Updates")
check(UpdateRule.isNewer("v0.2.0", than: "0.1.0") && UpdateRule.isNewer("0.10.0", than: "0.9.3") && UpdateRule.isNewer("1", than: "0.9"), "a higher version is newer")
check(!UpdateRule.isNewer("v0.2.0", than: "0.2.0") && !UpdateRule.isNewer("0.2", than: "0.2.0") && !UpdateRule.isNewer("0.1.9", than: "0.2.0"), "the same or an older version isn't")
check(!UpdateRule.isNewer("1.0-beta", than: "0.2.0") && !UpdateRule.isNewer("", than: "0.2.0") && !UpdateRule.isNewer("1..0", than: "0.2.0"), "a version that can't be read is ignored")
check(UpdateRule.version(fromRelease: Data(#"{"tag_name": "v1.2.0", "name": "x"}"#.utf8)) == "1.2.0" && UpdateRule.version(fromRelease: Data("<html>".utf8)) == nil, "the version comes from the release's tag")

print(failures == 0 ? "All passed" : "\(failures) failed")
try? fm.removeItem(atPath: base)
exit(failures == 0 ? 0 : 1)
