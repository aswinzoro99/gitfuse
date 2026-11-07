import Foundation
import Synchronization

public enum OutputStreamKind: String, Codable, Sendable {
    case stdout, stderr
}

/// A piece of output as it arrives, for streaming display.
public struct OutputChunk: Sendable {
    public var stream: OutputStreamKind
    public var data: Data
}

/// What to run. Internal: everything outside the package goes through `GitRunner` (or a recorded tool helper).
struct ProcessSpec: Sendable {
    var executable: URL
    var arguments: [String]
    var directory: URL
    var environment: [String: String]
    var timeout: Duration?
    /// Time between SIGTERM and SIGKILL. git removes its lock files on SIGTERM; SIGKILL can leave `index.lock`.
    var terminationGrace: Duration = .seconds(3)
    /// After the process exits, how long to wait for its pipes to close. A grandchild that inherited stdout
    /// (e.g. an ssh ControlPersist master) can keep them open forever.
    var drainTimeout: Duration = .seconds(2)
}

struct ProcessOutcome: Sendable {
    enum Termination: Sendable, Equatable {
        case exited(Int32)
        case signaled(Int32)
        case timedOut
        case cancelled
        case failedToLaunch(String)
    }

    var termination: Termination
    var stdout: Data
    var stderr: Data
    var startedAt: Date
    var duration: TimeInterval
    var forceKilled: Bool
}

/// Runs one process with captured output, a timeout and cooperative cancellation.
enum ProcessExecutor {
    static func run(_ spec: ProcessSpec, onOutput: (@Sendable (OutputChunk) -> Void)? = nil) async -> ProcessOutcome {
        let startedAt = Date()
        if Task.isCancelled {
            return ProcessOutcome(termination: .cancelled, stdout: Data(), stderr: Data(), startedAt: startedAt,
                                  duration: 0, forceKilled: false)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: spec.directory.path, isDirectory: &isDirectory), isDirectory.boolValue
        else {
            return ProcessOutcome(termination: .failedToLaunch("Folder not found: \(spec.directory.path)"), stdout: Data(),
                                  stderr: Data(), startedAt: startedAt, duration: 0, forceKilled: false)
        }
        guard FileManager.default.isExecutableFile(atPath: spec.executable.path) else {
            return ProcessOutcome(termination: .failedToLaunch("Not an executable file: \(spec.executable.path)"),
                                  stdout: Data(), stderr: Data(), startedAt: startedAt, duration: 0, forceKilled: false)
        }
        let controller = ProcessController(spec: spec, onOutput: onOutput)
        return await withTaskCancellationHandler {
            await controller.run(startedAt: startedAt)
        } onCancel: {
            controller.stop(.cancelled)
        }
    }
}

/// Owns one `Process`. All mutable state lives in a mutex; `Process` itself is only touched before launch and
/// through its pid afterwards, so the class can be shared across the threads that deliver pipe data and
/// termination.
private final class ProcessController: @unchecked Sendable {
    enum StopReason { case timedOut, cancelled }

    private struct State {
        var stdout = Data()
        var stderr = Data()
        var stdoutClosed = false
        var stderrClosed = false
        var launched = false
        var pid: pid_t = 0
        var exitStatus: ProcessOutcome.Termination?
        var exitInstant: ContinuousClock.Instant?
        var stopReason: StopReason?
        var forceKilled = false
        var finished = false
        var continuation: CheckedContinuation<Void, Never>?
    }

    private let spec: ProcessSpec
    private let onOutput: (@Sendable (OutputChunk) -> Void)?
    private let process = Process()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let state = Mutex(State())
    private let clock = ContinuousClock()

    init(spec: ProcessSpec, onOutput: (@Sendable (OutputChunk) -> Void)?) {
        self.spec = spec
        self.onOutput = onOutput
    }

    func run(startedAt: Date) async -> ProcessOutcome {
        process.executableURL = spec.executable
        process.arguments = spec.arguments
        process.currentDirectoryURL = spec.directory
        process.environment = spec.environment
        process.standardInput = FileHandle.nullDevice  // git must never wait for input
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        // Weak: the handlers are stored on the process and the pipes, which this controller owns. A strong capture
        // is a retain cycle, so the pipes were never freed and every command leaked their file descriptors (with
        // ~80 repositories, thousands within minutes, until launching git failed with "Bad file descriptor").
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.received(handle.availableData, on: .stdout)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.received(handle.availableData, on: .stderr)
        }
        process.terminationHandler = { [weak self] process in
            self?.exited(status: process.terminationStatus, reason: process.terminationReason)
        }

        var launchInstant = clock.now
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            state.withLock { $0.continuation = continuation }
            do {
                launchInstant = clock.now
                try process.run()
            } catch {
                state.withLock { $0.exitStatus = .failedToLaunch(error.localizedDescription) }
                closePipes()
                finishIfDone()
                return
            }
            let stopPending = state.withLock { state in
                state.launched = true
                state.pid = process.processIdentifier
                return state.stopReason != nil
            }
            if stopPending { sendTerminate() }
            if let timeout = spec.timeout {
                // Weak: a finished command mustn't stay in memory (with its pipes) until its timeout passes.
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout.timeInterval) { [weak self] in
                    self?.stop(.timedOut)
                }
            }
        }

        return state.withLock { state in
            let termination: ProcessOutcome.Termination =
                switch (state.stopReason, state.exitStatus) {
                case (_, .failedToLaunch(let message)?): .failedToLaunch(message)
                case (.timedOut?, _): .timedOut
                case (.cancelled?, _): .cancelled
                case (nil, let status?): status
                case (nil, nil): .failedToLaunch("Process ended without a status")
                }
            let duration = state.exitInstant.map { (launchInstant.duration(to: $0)).timeInterval } ?? 0
            return ProcessOutcome(termination: termination, stdout: state.stdout, stderr: state.stderr,
                                  startedAt: startedAt, duration: duration, forceKilled: state.forceKilled)
        }
    }

    /// Asks the process to stop (SIGTERM), then kills it (SIGKILL) if it is still running after the grace period.
    func stop(_ reason: StopReason) {
        let signalNow = state.withLock { state -> Bool in
            guard state.stopReason == nil, state.exitStatus == nil, !state.finished else { return false }
            state.stopReason = reason
            return state.launched
        }
        // Not launched yet: `run` sees the pending stop right after launch.
        if signalNow { sendTerminate() }
    }

    private func sendTerminate() {
        let pid = state.withLock { $0.exitStatus == nil ? $0.pid : 0 }
        guard pid > 0 else { return }
        kill(pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + spec.terminationGrace.timeInterval) { [weak self] in
            guard let self else { return }
            let pid = state.withLock { state -> pid_t in
                guard state.exitStatus == nil else { return 0 }
                state.forceKilled = true
                return state.pid
            }
            if pid > 0 { kill(pid, SIGKILL) }
        }
    }

    private func received(_ data: Data, on stream: OutputStreamKind) {
        if data.isEmpty {
            closePipe(stream)
            finishIfDone()
            return
        }
        let accepted = state.withLock { state -> Bool in
            switch stream {
            case .stdout:
                guard !state.stdoutClosed else { return false }
                state.stdout.append(data)
            case .stderr:
                guard !state.stderrClosed else { return false }
                state.stderr.append(data)
            }
            return true
        }
        if accepted { onOutput?(OutputChunk(stream: stream, data: data)) }
    }

    private func exited(status: Int32, reason: Process.TerminationReason) {
        state.withLock { state in
            state.exitInstant = clock.now
            state.exitStatus = reason == .exit ? .exited(status) : .signaled(status)
        }
        process.terminationHandler = nil
        finishIfDone()
        // Weak: only needed while `run` still waits (it keeps the controller alive); a finished command is freed now.
        DispatchQueue.global().asyncAfter(deadline: .now() + spec.drainTimeout.timeInterval) { [weak self] in
            self?.closePipes()
            self?.finishIfDone()
        }
    }

    private func closePipe(_ stream: OutputStreamKind) {
        let pipe = stream == .stdout ? stdoutPipe : stderrPipe
        pipe.fileHandleForReading.readabilityHandler = nil
        state.withLock { state in
            if stream == .stdout { state.stdoutClosed = true } else { state.stderrClosed = true }
        }
    }

    private func closePipes() {
        closePipe(.stdout)
        closePipe(.stderr)
    }

    private func finishIfDone() {
        let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard !state.finished, state.exitStatus != nil, state.stdoutClosed, state.stderrClosed else { return nil }
            state.finished = true
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume()
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
