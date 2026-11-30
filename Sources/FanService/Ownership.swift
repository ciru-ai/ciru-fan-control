import Darwin
import Foundation

struct ServiceError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct PassiveOwner: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct ControlLease {
    private var owner: UUID?

    mutating func select(client: UUID?) { owner = client }

    mutating func release(client: UUID) -> Bool {
        guard owner == client else { return false }
        owner = nil
        return true
    }
}

final class WriterLock {
    static let path = "/var/run/ai.ciru.fancontrol.lock"
    let fd: Int32

    init(path: String = WriterLock.path, owner: uid_t = 0) throws {
        let descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw ServiceError("Cannot open the controller ownership file.") }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == owner,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0, info.st_nlink == 1 else {
            close(descriptor)
            throw ServiceError("The controller ownership file is unsafe.")
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            if code == EWOULDBLOCK {
                throw PassiveOwner("Another fan controller or recovery process holds the writer lock.")
            }
            throw ServiceError("Cannot establish exclusive ownership of the fans.")
        }
        fd = descriptor
    }

    // Never unlink or explicitly unlock. The watchdog inherits the same open file
    // description, keeping ownership across a controller crash.
    deinit { close(fd) }

    func markDirty() throws {
        var one: UInt8 = 1
        guard pwrite(fd, &one, 1, 0) == 1, fsync(fd) == 0 else {
            throw ServiceError("Cannot arm crash recovery.")
        }
    }

    static func needsRecovery(fd: Int32) throws -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw ServiceError("Cannot inspect the recovery marker.") }
        return info.st_size > 0
    }

    static func markClean(fd: Int32) throws {
        guard ftruncate(fd, 0) == 0, fsync(fd) == 0 else {
            throw ServiceError("Cannot clear the recovery marker.")
        }
    }
}
