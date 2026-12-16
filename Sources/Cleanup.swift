import Foundation
import Darwin

/// One folder Smolder knows about, and what has to be true before it may be emptied.
struct CleanupTarget: Equatable {
    /// Short name used in lists, such as "npm" or "Notion".
    var label: String
    var path: String
    /// Leave the folder alone while this app is open.
    var ownerID: String?
    var ownerPath: String?
    /// Leave the folder alone while a command line matches this pattern.
    var busyPattern: String?
    /// The tool's own way to clear this folder. Used when the tool is installed.
    var tool: (name: String, arguments: [String])?
    var bytes: UInt64 = 0

    static func == (a: Self, b: Self) -> Bool { a.path == b.path && a.bytes == b.bytes }
}

/// A row on the Clean up page.
struct CleanupItem: Identifiable, Equatable {
    enum Kind { case updaters, xcode, packages, testBrowsers, browserCopies, messages, recordings, docker, podman, simulators, huggingFace }
    var kind: Kind
    var title: String
    var detail: String
    var isSafe: Bool
    var targets: [CleanupTarget]
    var id: Kind { kind }
    var bytes: UInt64 { targets.reduce(0) { $0 + $1.bytes } }
}

/// What is running right now, checked again just before anything is removed.
struct RunningState {
    let appIDs: Set<String>
    /// Every command line, one per line. Searching one text is far quicker than searching thousands.
    private let commands: NSString

    init(appIDs: Set<String> = [], commands: [String] = []) {
        self.appIDs = appIDs
        self.commands = commands.joined(separator: "\n") as NSString
    }

    /// True if the folder must be left alone for now.
    func isUsing(_ target: CleanupTarget) -> Bool {
        if let owner = target.ownerID {
            // Helpers have longer IDs than their app: com.microsoft.teams2.helper belongs to com.microsoft.teams2.
            if appIDs.contains(where: { $0 == owner || owner.hasPrefix($0 + ".") || $0.hasPrefix(owner + ".") }) { return true }
        }
        if let app = target.ownerPath, mentions(app + "/") { return true }
        if mentions(target.path + "/") { return true }
        guard let pattern = target.busyPattern else { return false }
        // A rule that can't be read must never let a folder be emptied.
        guard let rule = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines) else { return true }
        return rule.firstMatch(in: commands as String, range: NSRange(location: 0, length: commands.length)) != nil
    }

    private func mentions(_ text: String) -> Bool {
        commands.range(of: text, options: .literal).location != NSNotFound
    }

    static func currentCommands() -> [String]? {
        guard let result = Shell.run("/bin/ps", ["-axww", "-o", "command="], timeout: 10), result.status == 0 else { return nil }
        return result.output.split(separator: "\n").map(String.init)
    }
}

/// The fixed list of things Smolder can suggest. A scan only sizes them: it never adds to the list.
struct CleanupCatalog {
    var home: String
    /// The per-user folder where browsers put copies of themselves (…/X/<app>.code_sign_clone).
    var cloneFolder: String?
    var appFolders: [String]

    static var standard: CleanupCatalog {
        let home = NSHomeDirectory()
        var buffer = [CChar](repeating: 0, count: 1024)
        var clones: String?
        if confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 {
            let temp = URL(fileURLWithPath: String(cString: buffer)).deletingLastPathComponent().path
            clones = (temp.hasPrefix("/var/") ? "/private" + temp : temp) + "/X"
        }
        return CleanupCatalog(home: home, cloneFolder: clones, appFolders: ["/Applications", home + "/Applications"])
    }

    private struct InstalledApp { var id: String; var name: String; var path: String; var updaterFolder: String? }

    private func installedApps() -> [InstalledApp] {
        appFolders.flatMap { folder in
            DiskScanner.children(of: folder).filter { $0.hasSuffix(".app") }.compactMap { name in
                let path = folder + "/" + name
                guard let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"),
                      let id = info["CFBundleIdentifier"] as? String else { return nil }
                let config = (try? String(contentsOfFile: path + "/Contents/Resources/app-update.yml", encoding: .utf8)) ?? ""
                let updater = config.split(separator: "\n").first { $0.hasPrefix("updaterCacheDirName:") }
                    .map { $0.dropFirst("updaterCacheDirName:".count).trimmingCharacters(in: CharacterSet(charactersIn: " '\"\r")) }
                return InstalledApp(id: id, name: String(name.dropLast(4)), path: path, updaterFolder: updater)
            }
        }
    }

    /// The list without sizes.
    func items() -> [CleanupItem] {
        let apps = installedApps()
        let byID = Dictionary(apps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let caches = home + "/Library/Caches"

        let updaters = DiskScanner.children(of: caches).compactMap { name -> CleanupTarget? in
            let app: InstalledApp?
            let id: String
            if name.hasSuffix(".ShipIt") {
                id = String(name.dropLast(".ShipIt".count))
                app = byID[id]
            } else if let owner = apps.first(where: { $0.updaterFolder == name }) {
                id = owner.id
                app = owner
            } else {
                return nil
            }
            return CleanupTarget(label: app?.name ?? id, path: caches + "/" + name, ownerID: id, ownerPath: app?.path,
                                 // A downloaded update waits in the background as "ShipIt <app>.ShipIt" until its app quits.
                                 busyPattern: "ShipIt " + NSRegularExpression.escapedPattern(for: id) + #"\.ShipIt( |$)"#)
        }
        let copies: [CleanupTarget] = cloneFolder.map { folder in
            DiskScanner.children(of: folder).filter { $0.hasSuffix(".code_sign_clone") }.map { name in
                let id = String(name.dropLast(".code_sign_clone".count))
                let app = byID[id] ?? apps.first { id.hasPrefix($0.id + ".") }
                return CleanupTarget(label: app?.name ?? id, path: folder + "/" + name, ownerID: id, ownerPath: app?.path)
            }
        } ?? []

        let installs = #"(install|i|ci|add|update|upgrade|up)"#
        let packages = [
            // `brew cleanup` would also remove old installed versions, so only clear the downloads.
            CleanupTarget(label: "Homebrew", path: caches + "/Homebrew", busyPattern: #"(^|/)(brew|brew\.rb) "#),
            CleanupTarget(label: "npm", path: home + "/.npm/_cacache", busyPattern: #"(^|/| )(npm|npm-cli\.js) (install|i|ci|add|update)( |$)"#,
                          tool: ("npm", ["cache", "clean", "--force"])),
            // Only pnpm's download cache. Projects link into its store, so that stays.
            CleanupTarget(label: "pnpm", path: caches + "/pnpm", busyPattern: #"(^|/| )(pnpm|pnpm\.c?js) "# + installs + "( |$)"),
            CleanupTarget(label: "pip", path: caches + "/pip", busyPattern: #"(^|/| )pip[0-9.]* (install|download|wheel)"#,
                          tool: ("pip3", ["cache", "purge"])),
            CleanupTarget(label: "uv", path: home + "/.cache/uv", busyPattern: #"(^|/)uvx? "#, tool: ("uv", ["cache", "clean"])),
            CleanupTarget(label: "Yarn", path: caches + "/Yarn", busyPattern: #"(^|/| )yarn(\.js)?( |$)"#),
            CleanupTarget(label: "Yarn", path: home + "/.yarn/berry/cache", busyPattern: #"(^|/| )yarn(\.js)?( |$)"#),
            CleanupTarget(label: "Bun", path: home + "/.bun/install/cache", busyPattern: #"(^|/)bunx? "# + installs + "( |$)"),
            CleanupTarget(label: "CocoaPods", path: caches + "/CocoaPods", busyPattern: #"(^|/| )pod (install|update|repo)"#),
            CleanupTarget(label: "Swift packages", path: caches + "/org.swift.swiftpm", ownerID: "com.apple.dt.Xcode",
                          busyPattern: #"(^|/)(xcodebuild|swift-build|swift-package|swift-test)( |$)"#),
            CleanupTarget(label: "Cargo", path: home + "/.cargo/registry", busyPattern: #"(^|/)(cargo|rustc|rust-analyzer)( |$)"#),
            CleanupTarget(label: "Go", path: caches + "/go-build", busyPattern: #"(^|/)(go (build|test|run|install|get|mod|vet)|gopls)( |$)"#),
            CleanupTarget(label: "Gradle", path: home + "/.gradle/caches", busyPattern: #"GradleDaemon|GradleWrapperMain|(^|/)gradle( |$)"#),
        ]

        func item(_ kind: CleanupItem.Kind, _ title: String, _ detail: String, safe: Bool, _ targets: [CleanupTarget]) -> CleanupItem {
            CleanupItem(kind: kind, title: title, detail: detail, isSafe: safe, targets: targets)
        }
        func place(_ label: String, _ path: String) -> [CleanupTarget] { [CleanupTarget(label: label, path: home + "/" + path)] }

        return [
            item(.updaters, "Updater leftovers", "Old app update downloads", safe: true, updaters),
            item(.xcode, "Xcode build files", "Xcode rebuilds these", safe: true,
                 [CleanupTarget(label: "Xcode", path: home + "/Library/Developer/Xcode/DerivedData", ownerID: "com.apple.dt.Xcode",
                                busyPattern: #"(^|/)(xcodebuild|swift-build)( |$)"#)]),
            item(.packages, "Package caches", "Downloaded again when needed", safe: true, packages),
            item(.testBrowsers, "Test browsers", "Puppeteer and Playwright install these again", safe: true,
                 place("Puppeteer", ".cache/puppeteer") + place("Playwright", "Library/Caches/ms-playwright")),
            item(.browserCopies, "Browser leftovers", "Copies browsers made of themselves", safe: true, copies),
            item(.messages, "Messages attachments", "Photos and videos from your chats", safe: false, place("Messages", "Library/Messages/Attachments")),
            item(.recordings, "Screen recordings", "On your Desktop and in Movies", safe: false, recordings()),
            item(.docker, "Docker", "Images, containers and their data", safe: false, place("Docker", "Library/Containers/com.docker.docker")),
            item(.podman, "Podman", "Images, containers and their data", safe: false, place("Podman", ".local/share/containers")),
            item(.simulators, "iOS simulators", "Includes their apps and data", safe: false, place("Simulators", "Library/Developer/CoreSimulator/Devices")),
            item(.huggingFace, "Hugging Face models", "Downloaded again when needed", safe: false, place("Hugging Face", ".cache/huggingface")),
        ]
    }

    private func recordings() -> [CleanupTarget] {
        guard DiskScanner.hasFullDiskAccess(home: home) else { return [] }
        return ["Desktop", "Movies"].flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: home + "/" + folder)) ?? [])
                .filter { $0.hasPrefix("Screen Recording") }
                .map { CleanupTarget(label: $0, path: home + "/" + folder + "/" + $0) }
        }
    }

    /// The list with sizes. Slow enough to need a background thread.
    func measuredItems() -> [CleanupItem] {
        let fullAccess = DiskScanner.hasFullDiskAccess(home: home)
        return items().map { item in
            var item = item
            for i in item.targets.indices {
                let path = item.targets[i].path
                // Looking inside another app's container would make macOS ask for permission.
                let needsAccess = path.contains("/Library/Messages") || path.contains("/Library/Containers")
                if fullAccess || !needsAccess { item.targets[i].bytes = DiskScanner.measure(path).reclaimable }
            }
            // A few kilobytes of log files aren't worth a line in the confirmation.
            item.targets.removeAll { $0.bytes < 1_048_576 }
            return item
        }.filter { !$0.targets.isEmpty }
    }

    // MARK: Path guard

    /// True only for the real location of a folder Smolder is allowed to empty.
    /// This repeats the rules above on purpose, so a mistake in the list can't delete something else.
    func mayEmpty(_ path: String) -> Bool {
        // A link anywhere in the path means the contents live somewhere else.
        guard let resolved = realpath(path, nil) else { return false }
        defer { free(resolved) }
        guard let realHome = realpath(home, nil) else { return false }
        defer { free(realHome) }
        let homeReal = String(cString: realHome)
        let expected = path.hasPrefix(home + "/") ? homeReal + path.dropFirst(home.count) : path
        guard String(cString: resolved) == expected, !path.contains("/../"), !path.hasSuffix("/..") else { return false }

        // Where people keep their own work. The list below wouldn't match these anyway: this is a second lock.
        let never = ["Code", "Projects", "Developer", "Development", "Dev", "Source", "Src", "Work", "Workspace", "Repos", "GitHub",
                     "Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music"].map { (home + "/" + $0).lowercased() }
        let lowered = path.lowercased()
        if never.contains(where: { lowered == $0 || lowered.hasPrefix($0 + "/") }) { return false }

        let exact = ["Library/Caches/Homebrew", "Library/Caches/pnpm", "Library/Caches/pip", ".npm/_cacache", ".cache/uv",
                     ".cache/puppeteer", "Library/Caches/ms-playwright", "Library/Developer/Xcode/DerivedData",
                     "Library/Caches/Yarn", ".yarn/berry/cache", ".bun/install/cache", "Library/Caches/CocoaPods",
                     "Library/Caches/org.swift.swiftpm", ".cargo/registry", "Library/Caches/go-build", ".gradle/caches"].map { home + "/" + $0 }
        if exact.contains(path) { return true }

        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent().path, name = url.lastPathComponent
        if parent == home + "/Library/Caches" { return name.hasSuffix(".ShipIt") || name.hasSuffix("-updater") }
        if let cloneFolder, path.hasPrefix(cloneFolder + "/"), !path.dropFirst(cloneFolder.count + 1).contains("/") {
            return name.hasSuffix(".code_sign_clone")
        }
        return false
    }

    // MARK: Emptying

    enum Outcome: Equatable { case cleared, inUse, refused, failed }

    /// Empties one folder, or explains why it was left alone. Pass a fresh `running`.
    func empty(_ target: CleanupTarget, running: RunningState) -> Outcome {
        guard mayEmpty(target.path) else { return .refused }
        guard !running.isUsing(target) else { return .inUse }

        if let tool = target.tool, let executable = Shell.find(tool.name, home: home) {
            let result = Shell.run(executable, tool.arguments, home: home, timeout: 180)
            return result?.status == 0 ? .cleared : .failed
        }
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: target.path) else { return .failed }
        var failed = false
        for name in names {
            do { try manager.removeItem(atPath: target.path + "/" + name) } catch { failed = true }
        }
        return failed ? .failed : .cleared
    }
}

enum Shell {
    /// Apps don't get the Terminal's PATH, so look in the usual places.
    static func folders(home: String) -> [String] {
        let pythons = "/Library/Frameworks/Python.framework/Versions"
        return [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            + DiskScanner.children(of: pythons).reversed().map { pythons + "/" + $0 + "/bin" }
    }

    static func find(_ name: String, home: String) -> String? {
        folders(home: home).map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs a command and waits. Returns nil if it couldn't start or took too long.
    static func run(_ path: String, _ arguments: [String], home: String = NSHomeDirectory(), timeout: TimeInterval) -> (status: Int32, output: String)? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.environment = ["HOME": home, "LANG": "en_US.UTF-8",
                               "PATH": (folders(home: home) + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let timer = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        guard process.terminationReason == .exit else { return nil }
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
