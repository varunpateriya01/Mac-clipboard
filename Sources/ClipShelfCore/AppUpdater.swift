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

    private let queue = DispatchQueue(label: "ClipShelf.updater", qos: .utility)
    private let overrideBuildInfo: BuildInfo?
    private var lastCheck: Date = .distantPast
    private let minInterval: TimeInterval = 15 * 60

    public init(buildInfo: BuildInfo? = nil) {
        self.overrideBuildInfo = buildInfo
        if let info = Self.loadBuildInfo(override: buildInfo) {
            self.installedCommit = info.commit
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
        if !force && now.timeIntervalSince(lastCheck) < minInterval {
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
            let pullResult = Self.pullRepository(info: info)
            switch pullResult {
            case .failure(let error):
                DispatchQueue.main.async { [weak self] in
                    self?.isUpdating = false
                    self?.statusMessage = ""
                    self?.errorMessage = error.localizedDescription
                }
            case .success:
                DispatchQueue.main.async { [weak self] in
                    self?.statusMessage = "Rebuilding & restarting ClipShelf..."
                }
                do {
                    try Self.launchDetachedInstaller(repoPath: info.repoPath)
                } catch {
                    DispatchQueue.main.async { [weak self] in
                        self?.isUpdating = false
                        self?.statusMessage = ""
                        self?.errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    private enum UpdaterError: LocalizedError {
        case gitFailed(String)

        var errorDescription: String? {
            switch self {
            case .gitFailed(let message): return message
            }
        }
    }

    private nonisolated static func runGit(_ args: [String], cwd: String) -> (status: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["-C", cwd] + args
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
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
        return (proc.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines), err.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private nonisolated static func fetchRemoteHead(repoPath: String, branch: String) -> Result<String, UpdaterError> {
        let res = runGit(["ls-remote", "origin", "refs/heads/\(branch)"], cwd: repoPath)
        guard res.status == 0 else {
            return .failure(.gitFailed(res.stderr.isEmpty ? "Could not reach GitHub." : res.stderr))
        }
        guard let sha = res.stdout.split(whereSeparator: \.isWhitespace).first, sha.count >= 7 else {
            return .failure(.gitFailed("No remote commit found for branch \(branch)."))
        }
        return .success(String(sha))
    }

    private nonisolated static func pullRepository(info: AppUpdater.BuildInfo) -> Result<Void, UpdaterError> {
        let status = runGit(["status", "--porcelain"], cwd: info.repoPath)
        if status.status != 0 {
            return .failure(.gitFailed(status.stderr.isEmpty ? "Git repository not accessible." : status.stderr))
        }
        if !status.stdout.isEmpty {
            return .failure(.gitFailed("Local edits found in repo. Commit or stash them before updating."))
        }
        let pull = runGit(["pull", "--ff-only", "origin", info.branch], cwd: info.repoPath)
        guard pull.status == 0 else {
            return .failure(.gitFailed(pull.stderr.isEmpty ? "git pull failed." : pull.stderr))
        }
        return .success(())
    }

    private nonisolated static func launchDetachedInstaller(repoPath: String) throws {
        let supportDir = URL.applicationSupportDirectory.appendingPathComponent("ClipShelf")
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let logURL = supportDir.appendingPathComponent("update.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        proc.currentDirectoryURL = URL(fileURLWithPath: repoPath)
        proc.arguments = ["/bin/sh", "install.sh"]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        proc.environment = env
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = logHandle
        proc.standardError = logHandle
        try proc.run()
    }
}
