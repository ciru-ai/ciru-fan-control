import Darwin
import Foundation
import FanCore

final class Watchdog {
    private let control: Int32
    private let child: Process

    init(lock: WriterLock) throws {
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
            throw ServiceError("Cannot create the recovery channel.")
        }
        let socket = pair[0]
        guard fcntl(socket, F_SETFD, FD_CLOEXEC) == 0 else {
            close(socket)
            close(pair[1])
            throw ServiceError("Cannot isolate the recovery channel.")
        }
        let inherited = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        let child = Process()
        do {
            let executable = try WatchdogExecutable()
            child.executableURL = executable.url
            child.arguments = ["--watchdog"]
            child.standardInput = inherited
            // fd 1 is intentionally an inherited descriptor for the *same*
            // locked open file description. All watchdog diagnostics go to fd 2.
            child.standardOutput = FileHandle(fileDescriptor: lock.fd, closeOnDealloc: false)
            try withExtendedLifetime(executable) { try child.run() }
            try inherited.close()
            var event = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
            var ready: UInt8 = 0
            guard poll(&event, 1, 5_000) > 0, read(socket, &ready, 1) == 1, ready == 1 else {
                throw ServiceError("The recovery process did not become ready.")
            }
        } catch {
            // A partially started watchdog shares our open file description.
            // Retire it before any future attempt can arm another one.
            if child.isRunning {
                var cancel: UInt8 = 2
                _ = send(socket, &cancel, 1, MSG_NOSIGNAL)
                _ = shutdown(socket, SHUT_WR)
                child.waitUntilExit()
            }
            close(socket)
            throw error
        }
        self.child = child
        control = socket
    }

    deinit { close(control) }

    func check() throws {
        var event = pollfd(fd: control, events: Int16(POLLIN), revents: 0)
        var result: Int32
        repeat { result = poll(&event, 1, 0) } while result < 0 && errno == EINTR
        guard result == 0, child.isRunning else {
            throw ServiceError("Recovery monitoring was lost. Restart the helper to resume manual control.")
        }
    }
}

/// Private executable entry point. The parent passes a socket and its original
/// locked descriptor through spawn. An ordinary invocation has neither.
public func runFanWatchdog() -> Never {
    var original = stat()
    var inherited = stat()
    var channel = stat()
    guard geteuid() == 0,
          lstat(WriterLock.path, &original) == 0, fstat(STDOUT_FILENO, &inherited) == 0,
          inherited.st_dev == original.st_dev, inherited.st_ino == original.st_ino,
          inherited.st_uid == 0, inherited.st_mode & S_IFMT == S_IFREG,
          fstat(STDIN_FILENO, &channel) == 0, channel.st_mode & S_IFMT == S_IFSOCK,
          flock(STDOUT_FILENO, LOCK_EX | LOCK_NB) == 0 else { exit(EX_USAGE) }
    do {
        let controller = FanController()
        try recoverAfterControllerExit(channel: STDIN_FILENO, lockFD: STDOUT_FILENO,
                                      checkOwnership: LegacyController.check, restore: controller.restore)
        exit(EXIT_SUCCESS)
    } catch {
        fputs("Fan recovery deferred: \(error.localizedDescription)\n", stderr)
        exit(EXIT_FAILURE)
    }
}

func recoverAfterControllerExit(channel: Int32, lockFD: Int32, checkOwnership: () throws -> Void,
                                restore: () throws -> Void) throws {
    var ready: UInt8 = 1
    // If the parent died before receiving READY, its previous run may still
    // have a dirty marker. Proceed to the same EOF recovery path.
    if send(channel, &ready, 1, MSG_NOSIGNAL) == 1 {
        while true {
            let count = read(channel, &ready, 1)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            if ready == 2 { return } // parent cancelled startup before arming manual control
        }
    }
    guard try WriterLock.needsRecovery(fd: lockFD) else { return }
    var lastError: String?
    while true {
        do {
            try checkOwnership()
            try restore()
            try WriterLock.markClean(fd: lockFD)
            return
        } catch {
            if lastError != error.localizedDescription {
                lastError = error.localizedDescription
                fputs("Fan recovery pending: \(error.localizedDescription)\n", stderr)
            }
            sleep(2)
        }
    }
}
