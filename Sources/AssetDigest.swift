import Foundation
import CryptoKit
import Darwin

/// Streaming content identity for original instruments, samples and library packs.
enum AssetDigest {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func sha256(_ url:URL)throws->String {
        let handle=try FileHandle(forReadingFrom:url);defer{try? handle.close()}
        var hash=SHA256()
        while let bytes=try handle.read(upToCount:1024*1024),!bytes.isEmpty{hash.update(data:bytes)}
        return hash.finalize().map{String(format:"%02x",$0)}.joined()
    }
    struct Identity: Equatable, Sendable {
        let sha256: String
        let byteCount: Int64
        var valid: Bool {
            byteCount >= 0 && sha256.utf8.count == 64 && sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }
    enum Failure: LocalizedError {
        case invalidFile, changed, mismatch
        var errorDescription: String? {
            switch self {
            case .invalidFile: return "Choose an ordinary readable file, not a link, directory or unsafe path."
            case .changed: return "The source changed while being read. Select the original file and retry."
            case .mismatch: return "Asset SHA-256 or actual byte length does not match its declaration."
            }
        }
    }
    private static func regular(_ url: URL) throws -> (FileHandle, stat) {
        guard url.isFileURL, url.query == nil, url.fragment == nil, !url.path.utf8.contains(0), !url.absoluteString.contains("%00"),
              !url.pathComponents.contains(".."), !url.pathComponents.contains(".") else { throw Failure.invalidFile }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.invalidFile }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else {
            close(descriptor); throw Failure.invalidFile
        }
        return (FileHandle(fileDescriptor: descriptor, closeOnDealloc: true), info)
    }
    private static func stream(_ url: URL, cancelled: () -> Bool,
                               consume: (Data, Int64) throws -> Void) throws -> Identity {
        if cancelled() { throw CancellationError() }
        let (handle, before) = try regular(url)
        defer { try? handle.close() }
        var hash = SHA256(), count: Int64 = 0
        while let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            if cancelled() { throw CancellationError() }
            let (next, overflow) = count.addingReportingOverflow(Int64(bytes.count))
            guard !overflow else { throw Failure.invalidFile }
            count = next; hash.update(data: bytes)
            try consume(bytes, count)
        }
        if cancelled() { throw CancellationError() }
        var after = stat()
        guard fstat(handle.fileDescriptor, &after) == 0,
              before.st_size == count, after.st_size == count,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw Failure.changed }
        return Identity(sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(), byteCount: count)
    }
    static func identity(_ url: URL, cancelled: () -> Bool = { false }) throws -> Identity {
        try stream(url, cancelled: cancelled) { _, _ in }
    }
    /// Copy the original bytes with bounded buffers, count actual reads, and
    /// verify the written file independently. An existing destination is refused.
    static func copyVerified(_ source: URL, to destination: URL, expected: Identity? = nil,
                             cancelled: () -> Bool = { false },
                             copied: ((Int64) throws -> Void)? = nil) throws -> Identity {
        if let expected, !expected.valid { throw Failure.mismatch }
        guard destination.isFileURL, destination.query == nil, destination.fragment == nil,
              !destination.path.utf8.contains(0), !destination.absoluteString.contains("%00"), !destination.pathComponents.contains(".."),
              !destination.pathComponents.contains(".") else { throw Failure.invalidFile }
        let descriptor = open(destination.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var completed = false
        defer {
            try? output.close()
            if !completed { try? FileManager.default.removeItem(at: destination) }
        }
        let value = try stream(source, cancelled: cancelled) { bytes, count in
            try output.write(contentsOf: bytes)
            try copied?(count)
        }
        try output.synchronize(); try output.close()
        if let expected, value != expected { throw Failure.mismatch }
        guard try identity(destination, cancelled: cancelled) == value else { throw Failure.mismatch }
        completed = true
        return value
    }

}
