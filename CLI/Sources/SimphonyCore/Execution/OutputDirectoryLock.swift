import Darwin
import Foundation

public enum OutputDirectoryLockError: Error, Sendable, Equatable, CustomStringConvertible {
    case alreadyLocked(directory: String)
    case lockFailed(directory: String, reason: String)

    public var description: String {
        switch self {
        case let .alreadyLocked(directory):
            "Output directory '\(directory)' is currently locked by another running Simphony process. Use a distinct '--output' path for concurrent runs."
        case let .lockFailed(directory, reason):
            "Failed to acquire lock for output directory '\(directory)': \(reason)"
        }
    }
}

/// Exclusive non-blocking advisory lock (`flock`) on `<outputDirectory>/.simphony.lock`.
/// Automatically released on `deinit` or process termination.
public final class OutputDirectoryLock: @unchecked Sendable {
    private let lockPath: String
    private var fileDescriptor: Int32

    private init(lockPath: String, fileDescriptor: Int32) {
        self.lockPath = lockPath
        self.fileDescriptor = fileDescriptor
    }

    public static func acquire(in directory: URL) throws -> OutputDirectoryLock {
        let lockURL = directory.appendingPathComponent(".simphony.lock")
        let fd = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            let reason = String(cString: strerror(errno))
            throw OutputDirectoryLockError.lockFailed(directory: directory.path, reason: reason)
        }

        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            close(fd)
            if code == EWOULDBLOCK || code == EAGAIN {
                throw OutputDirectoryLockError.alreadyLocked(directory: directory.path)
            }
            let reason = String(cString: strerror(code))
            throw OutputDirectoryLockError.lockFailed(directory: directory.path, reason: reason)
        }

        // Record PID for diagnostic visibility (best-effort).
        let pidText = "\(ProcessInfo.processInfo.processIdentifier)\n"
        _ = ftruncate(fd, 0)
        _ = pidText.withCString { ptr in
            write(fd, ptr, strlen(ptr))
        }

        return OutputDirectoryLock(lockPath: lockURL.path, fileDescriptor: fd)
    }

    public func release() {
        guard fileDescriptor >= 0 else { return }
        _ = flock(fileDescriptor, LOCK_UN)
        close(fileDescriptor)
        fileDescriptor = -1
    }

    deinit {
        release()
    }
}
