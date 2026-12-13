#if os(macOS)
import Darwin
import Foundation
import LunaVaultBEP
import LunaVaultCommandProcess

final class CompanionCommandProcess: @unchecked Sendable {
    struct Exit: Sendable {
        let code: Int32?
        let signal: Int32?
    }

    private let lock = NSLock()
    private let pid: pid_t
    private let master: Int32
    private let descriptors: [Int32]
    private var stopped = false
    private var reaped = false
    private var lastActivity = ContinuousClock.now

    /// macOS doesn't tell us when a child is waiting on a privacy dialog.
    /// A quiet foreground command is a reason to offer help, never to kill it.
    var waitingHint: String? {
        lock.withLock {
            guard !stopped, !reaped, lastActivity.duration(to: .now) >= .seconds(8) else { return nil }
            if master >= 0 {
                let foreground = tcgetpgrp(master)
                guard foreground > 0, foreground != pid else { return nil } // Idle shell prompt.
            }
            return "Still waiting for output. Check your Mac for a permission prompt."
        }
    }

    static func command(script: URL, arguments: [String], cwd: URL,
                        bindings: [String: String]) throws -> CompanionCommandProcess {
        var environment = self.environment()
        environment.removeValue(forKey: "BASH_ENV")
        environment.removeValue(forKey: "ENV")
        environment.merge(bindings) { _, new in new }
        return try CompanionCommandProcess(path: "/bin/bash",
            arguments: ["bash", "--noprofile", "--norc", script.path] + arguments,
            cwd: cwd, environment: environment, size: nil)
    }

    static func shell(cols: Int, rows: Int) throws -> CompanionCommandProcess {
        var environment = self.environment()
        let configured = getpwuid(getuid())?.pointee.pw_shell.mapString ?? "/bin/zsh"
        let shell = configured.hasPrefix("/") && access(configured, X_OK) == 0 ? configured : "/bin/zsh"
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["SHELL"] = shell
        return try CompanionCommandProcess(path: shell,
            arguments: [URL(fileURLWithPath: shell).lastPathComponent, "-l", "-i"],
            cwd: FileManager.default.homeDirectoryForCurrentUser, environment: environment, size: (cols, rows))
    }

    private static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["HOME"] = home
        let defaults = "/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:\(home)/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = env["LUNA_COMMAND_PATH"] ?? UserDefaults.standard.string(forKey: "LunaVaultCommandPath") ?? defaults
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        return env
    }

    private init(path: String, arguments: [String], cwd: URL, environment: [String: String],
                 size: (columns: Int, rows: Int)?) throws {
        var child: pid_t = 0
        var output = [Int32](repeating: -1, count: 2)
        var pty: Int32 = -1
        let result = Self.withCStrings(arguments) { argv in
            Self.withCStrings(environment.map { "\($0.key)=\($0.value)" }) { env in
                if let size {
                    return luna_terminal_spawn(path, argv, env, cwd.path, UInt16(clamping: size.columns),
                        UInt16(clamping: size.rows), &child, &pty)
                }
                return luna_command_spawn(path, argv, env, cwd.path, &child, &output)
            }
        }
        guard result == 0 else { throw VaultMacCommand.Failure("Luna Mac couldn’t start the shell: \(String(cString: strerror(result))).") }
        pid = child; master = pty; descriptors = size == nil ? output : [pty]
    }

    private static func withCStrings<T>(_ strings: [String],
                                         _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> T) -> T {
        let values = strings.map { strdup($0) }
        defer { values.forEach { free($0) } }
        return (values + [nil]).withUnsafeBufferPointer { body($0.baseAddress!) }
    }

    func send(_ data: Data) throws {
        try lock.withLock {
            guard master >= 0, !reaped, !stopped else { throw VaultMacCommand.Failure("The terminal has ended.") }
            lastActivity = .now
            let count = data.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) }
            guard count == data.count else { throw VaultMacCommand.Failure("The Mac could only accept \(max(0, count)) bytes of terminal input.") }
        }
    }

    func resize(cols: Int, rows: Int) throws {
        try lock.withLock {
            guard master >= 0, !reaped, !stopped,
                  luna_terminal_resize(master, UInt16(clamping: cols), UInt16(clamping: rows)) == 0
            else { throw VaultMacCommand.Failure("The terminal could not be resized.") }
        }
    }

    func stop(immediately: Bool = false) {
        lock.withLock {
            guard !reaped else { return }
            stopped = true
            luna_command_signal(pid, master, immediately ? SIGKILL : SIGTERM)
        }
    }

    /// A dedicated worker drains both streams, observes the child and reliably
    /// stops its process group even when a descendant keeps a pipe open.
    func drain(onChunk: @escaping @Sendable (Int, Data) -> Bool) async -> Exit {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: self.drainBlocking(onChunk: onChunk))
            }
        }
    }

    private func drainBlocking(onChunk: (Int, Data) -> Bool) -> Exit {
        var fds = descriptors.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        var status: Int32 = 0
        var exitedAt: ContinuousClock.Instant?
        var stoppedAt: ContinuousClock.Instant?
        var capture = true
        while true {
            let ready = poll(&fds, nfds_t(fds.count), 60)
            if ready > 0 {
                for index in fds.indices where fds[index].revents != 0 && fds[index].fd >= 0 {
                    let count = read(fds[index].fd, &buffer, buffer.count)
                    if count > 0 {
                        lock.withLock { lastActivity = .now }
                        if capture && !onChunk(index, Data(buffer.prefix(count))) {
                            capture = false
                            stop()
                        }
                    } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                        fds[index].fd = -1
                    }
                }
            }
            lock.withLock {
                if stopped, stoppedAt == nil { stoppedAt = .now }
                if let stoppedAt, !reaped, stoppedAt.duration(to: .now) >= .seconds(1) {
                    luna_command_signal(pid, master, SIGKILL)
                }
                if exitedAt == nil {
                    // Use WNOWAIT to reserve the pid until the group has been
                    // signalled. A reaped pid must never be signalled again.
                    var info = siginfo_t()
                    if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid {
                        luna_command_signal(pid, master, SIGKILL)
                        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                        reaped = true
                        exitedAt = .now
                    }
                }
            }
            if let exitedAt, fds.allSatisfy({ $0.fd < 0 }) || exitedAt.duration(to: .now) >= .seconds(1) { break }
        }
        for fd in descriptors { close(fd) }
        var code: Int32 = 0
        var signal: Int32 = 0
        luna_command_exit(status, &code, &signal)
        return Exit(code: code < 0 ? nil : code, signal: signal == 0 ? nil : signal)
    }
}

private extension UnsafeMutablePointer where Pointee == CChar {
    var mapString: String { String(cString: self) }
}
#endif
