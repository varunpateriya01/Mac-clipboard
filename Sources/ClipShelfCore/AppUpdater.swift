import AppKit
import Foundation

@MainActor
public final class AppUpdater: ObservableObject {
    public struct BuildInfo: Codable, Sendable {
        public let repoPath: String
        public let branch: String
        public let commit: String

        public init(repoPath: String, branch: String, commit: String) {
            self.repoPath = repoPath
            self.branch = branch
            self.commit = commit
        }
    }

    @Published public private(set) var updateAvailable = false
    @Published public private(set) var isChecking = false
    @Published public private(set) var isUpdating = false
    @Published public private(set) var statusMessage = ""
    @Published public private(set) var errorMessage = ""
    @Published public private(set) var installedCommit = ""
    @Published public private(set) var remoteCommit = ""

    public nonisolated static let defaultCheckInterval: TimeInterval = 24 * 60 * 60

    private let queue = DispatchQueue(label: "ClipShelf.updater", qos: .utility)
    private let overrideBuildInfo: BuildInfo?
    private var lastCheck: Date = .distantPast
    private var checkMinInterval: TimeInterval = defaultCheckInterval * 0.9
    private var autoCheckTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?

    public init(buildInfo: BuildInfo? = nil) {
        self.overrideBuildInfo = buildInfo
        if let info = Self.loadBuildInfo(override: buildInfo) {
            self.installedCommit = info.commit
        }
    }

    public func startAutoChecking(
        interval: TimeInterval = AppUpdater.defaultCheckInterval,
        initialDelay: TimeInterval = 2.0
    ) {
        stopAutoChecking()
        guard isConfigured else { return }

        let baseInterval = max(0.1, interval)
        let startupDelay = max(0, initialDelay)
        checkMinInterval = baseInterval >= 60 ? baseInterval * 0.9 : baseInterval * 0.5

        autoCheckTask = Task { @MainActor [weak self] in
            if startupDelay > 0 {
                try? await Task.sleep(for: .seconds(startupDelay))
            }
            while !Task.isCancelled {
                guard let self, !self.updateAvailable else { break }
                self.checkForUpdates()
                let tol = min(baseInterval * 0.1, 600)
                try? await Task.sleep(for: .seconds(baseInterval), tolerance: .seconds(tol))
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.updateAvailable else { return }
                self.checkForUpdates()
            }
        }
    }

    public func stopAutoChecking() {
        autoCheckTask?.cancel()
        autoCheckTask = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    public var isConfigured: Bool {
        Self.loadBuildInfo(override: overrideBuildInfo) != nil
    }

    public static func loadBuildInfo(override: BuildInfo? = nil) -> BuildInfo? {
        if let override { return override }
        guard let url = Bundle.main.url(forResource: "build-info", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let info = try? JSONDecoder().decode(BuildInfo.self, from: data),
              !info.repoPath.isEmpty,
              !info.commit.isEmpty else {
            return nil
        }
        return info
    }

    public func checkForUpdates(force: Bool = false) {
        guard !isChecking, !isUpdating else { return }
        guard let info = Self.loadBuildInfo(override: overrideBuildInfo) else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastCheck) < checkMinInterval {
            return
        }
        lastCheck = now
        isChecking = true
        if force {
            errorMessage = ""
            statusMessage = ""
        }

        queue.async { [weak self] in
            let result = Self.fetchRemoteHead(repoPath: info.repoPath, branch: info.branch)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isChecking = false
                switch result {
                case .success(let sha):
                    self.remoteCommit = sha
                    self.updateAvailable = (sha != info.commit)
                    if force && !self.updateAvailable {
                        self.statusMessage = "You're up to date."
                    } else if self.updateAvailable {
                        self.statusMessage = "New update ready (\(String(sha.prefix(7))))."
                    }
                    self.errorMessage = ""
                case .failure(let error):
                    if force {
                        self.errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    public func installUpdate() {
        guard !isUpdating, let info = Self.loadBuildInfo(override: overrideBuildInfo) else { return }
        isUpdating = true
        errorMessage = ""
        statusMessage = "Pulling latest code..."

        queue.async { [weak self] in
            if case .failure(let error) = Self.pullRepository(info: info) {
                DispatchQueue.main.async { [weak self] in
                    self?.isUpdating = false
                    self?.statusMessage = ""
                    self?.errorMessage = error.localizedDescription
                }
                return
            }

            DispatchQueue.main.async { [weak self] in
                self?.statusMessage = "Building update..."
            }

            if case .failure(let error) = Self.buildRelease(repoPath: info.repoPath) {
                DispatchQueue.main.async { [weak self] in
                    self?.isUpdating = false
                    self?.statusMessage = ""
                    self?.errorMessage = error.localizedDescription
                }
                return
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.statusMessage = "Restarting ClipShelf..."
                do {
                    try Self.launchDetachedSwapper(repoPath: info.repoPath)
                    NSApp.terminate(nil)
                    // Safety reset if termination is deferred.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak self] in
                        self?.isUpdating = false
                        self?.errorMessage = "Restart timed out. Reopen ClipShelf from Applications."
                    }
                } catch {
                    self.isUpdating = false
                    self.statusMessage = ""
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private enum UpdaterError: LocalizedError {
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .failed(let message): return message
            }
        }
    }

    private nonisolated static func runCommand(
        executable: String,
        arguments: [String],
        cwd: String
    ) -> (status: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
        proc.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(basePath)"
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return (1, "", error.localizedDescription)
        }

        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (
            proc.terminationStatus,
            out.trimmingCharacters(in: .whitespacesAndNewlines),
            err.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private nonisolated static func fetchRemoteHead(repoPath: String, branch: String) -> Result<String, UpdaterError> {
        let res = runCommand(
            executable: "/usr/bin/git",
            arguments: ["ls-remote", "origin", "refs/heads/\(branch)"],
            cwd: repoPath
        )
        guard res.status == 0 else {
            return .failure(.failed(res.stderr.isEmpty ? "Could not reach GitHub." : res.stderr))
        }
        guard let sha = res.stdout.split(whereSeparator: \.isWhitespace).first, sha.count >= 7 else {
            return .failure(.failed("No remote commit found for branch \(branch)."))
        }
        return .success(String(sha))
    }

    private nonisolated static func pullRepository(info: AppUpdater.BuildInfo) -> Result<Void, UpdaterError> {
        let status = runCommand(executable: "/usr/bin/git", arguments: ["status", "--porcelain"], cwd: info.repoPath)
        if status.status != 0 {
            return .failure(.failed(status.stderr.isEmpty ? "Git repository not accessible." : status.stderr))
        }
        if !status.stdout.isEmpty {
            return .failure(.failed("Local edits found in repo. Commit or stash them before updating."))
        }
        let pull = runCommand(
            executable: "/usr/bin/git",
            arguments: ["pull", "--ff-only", "origin", info.branch],
            cwd: info.repoPath
        )
        guard pull.status == 0 else {
            return .failure(.failed(pull.stderr.isEmpty ? "git pull failed." : pull.stderr))
        }
        return .success(())
    }

    private nonisolated static func buildRelease(repoPath: String) -> Result<Void, UpdaterError> {
        let build = runCommand(executable: "/bin/sh", arguments: ["build.sh"], cwd: repoPath)
        if build.status != 0 {
            let tail = build.stderr.split(separator: "\n").last.map(String.init)
                ?? build.stdout.split(separator: "\n").last.map(String.init)
                ?? "Build failed."
            return .failure(.failed(tail))
        }
        return .success(())
    }

    private nonisolated static func launchDetachedSwapper(repoPath: String) throws {
        let supportDir = URL.applicationSupportDirectory.appendingPathComponent("ClipShelf")
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let logURL = supportDir.appendingPathComponent("update.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)

        let builtApp = URL(fileURLWithPath: repoPath).appendingPathComponent("ClipShelf.app").path
        let targetApp = Bundle.main.bundleURL.pathExtension == "app"
            ? Bundle.main.bundleURL.path
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/ClipShelf.app").path
        let pid = String(ProcessInfo.processInfo.processIdentifier)

        let script = """
        pid="$1"; src="$2"; dst="$3"
        attempts=0
        while kill -0 "$pid" 2>/dev/null; do
            attempts=$((attempts + 1))
            if [ "$attempts" -gt 40 ]; then
                kill -KILL "$pid" 2>/dev/null || true
                break
            fi
            sleep 0.1
        done
        /bin/mkdir -p "$(/usr/bin/dirname "$dst")"
        /usr/bin/ditto "$src" "$dst"
        /usr/bin/codesign --verify --strict "$dst"
        /usr/bin/open "$dst"
        """

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        proc.currentDirectoryURL = URL(fileURLWithPath: repoPath)
        proc.arguments = ["/bin/sh", "-c", script, "clipshelf-swap", pid, builtApp, targetApp]
        var env = ProcessInfo.processInfo.environment
        let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(basePath)"
        proc.environment = env
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = logHandle
        proc.standardError = logHandle
        try proc.run()
    }
}
