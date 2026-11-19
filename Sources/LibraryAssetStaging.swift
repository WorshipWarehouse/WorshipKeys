import Foundation
import AVFoundation
import Darwin

/// Control-side transaction for original self-contained sound bytes. Never use
/// from a render callback. Preparation can run on a worker; publication and the
/// catalog commit have one owner. Existing committed files are never removed.
final class LibraryAssetStaging {
    final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        func cancel() { lock.lock(); stopped = true; lock.unlock() }
        var requested: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    }
    enum Boundary { case verified, beforePublication, afterPublication, beforeCatalogCommit }
    enum Failure: LocalizedError {
        case invalid(String), storage(Error), busy
        var errorDescription: String? {
            switch self {
            case .invalid(let reason): return reason
            case .storage(let error): return "Asset storage failed. No prepared library changes were committed. " + error.localizedDescription
            case .busy: return "Another asset import is running. Retry when it finishes."
            }
        }
    }
    struct Prepared: Sendable {
        let file: URL
        let identity: AssetDigest.Identity
        let fileExtension: String
    }
    let root: URL
    let directory: URL
    let cancellation: Cancellation
    private let rootDescriptor: Int32
    private let lockDescriptor: Int32
    private var owned = Set<String>()
    private var admitted: [String: AssetDigest.Identity] = [:]
    private var finished = false
    #if DEBUG
    var debugFault: ((Boundary) throws -> Void)?
    #endif

    init(root: URL, cancellation: Cancellation = Cancellation()) throws {
        var info = stat()
        guard root.isFileURL, !root.path.utf8.contains(0), !root.absoluteString.contains("%00"), lstat(root.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw Failure.invalid("The managed asset folder must be an existing ordinary directory.")
        }
        let canonical = root.resolvingSymlinksInPath().standardizedFileURL
        let descriptor = open(canonical.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.storage(Self.posixError()) }
        let lockFD = openat(descriptor, ".asset-admission.lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard lockFD >= 0 else { let error=Self.posixError(); close(descriptor); throw Failure.storage(error) }
        guard fstat(lockFD, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            close(lockFD); close(descriptor); throw Failure.busy
        }
        let name = ".asset-stage-" + UUID().uuidString
        guard mkdirat(descriptor, name, S_IRWXU) == 0 else {
            let error = Self.posixError(); close(lockFD); close(descriptor); throw Failure.storage(error)
        }
        self.root = canonical; self.directory = canonical.appendingPathComponent(name, isDirectory: true)
        rootDescriptor = descriptor; lockDescriptor = lockFD; self.cancellation = cancellation
    }
    private static func posixError() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    #if DEBUG
    private func inject(_ boundary: Boundary) throws {
        do { try debugFault?(boundary) }
        catch is CancellationError { throw CancellationError() }
        catch { throw Failure.storage(error) }
    }
    #endif
    private func check() throws {
        guard !finished else { throw Failure.invalid("This asset transaction has already finished.") }
        if cancellation.requested { throw CancellationError() }
    }
    /// No mutable transaction state is touched by the worker. The caller keeps
    /// the transaction alive and awaits preparation before publishing or finishing.
    static func prepare(_ source: URL, in directory: URL, cancellation: Cancellation,
                        expected: AssetDigest.Identity? = nil,
                        copied: ((Int64) throws -> Void)? = nil) throws -> Prepared {
        let ext = source.pathExtension.lowercased()
        guard LibraryBulkImport.selfContainedExtensions.contains(ext) else {
            throw Failure.invalid("Choose a supported self-contained audio or sound-bank file.")
        }
        let candidate = directory.appendingPathComponent(UUID().uuidString + "." + ext)
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: candidate) } }
        let identity: AssetDigest.Identity
        do {
            identity = try AssetDigest.copyVerified(source, to: candidate, expected: expected,
                cancelled: { cancellation.requested }, copied: copied)
        } catch is CancellationError { throw CancellationError() }
        catch let error as AssetDigest.Failure { throw error }
        catch { throw Failure.storage(error) }
        if ["sf2", "dls"].contains(ext) {
            try validateBankContainer(candidate, fileExtension: ext, byteCount: identity.byteCount, cancelled: { cancellation.requested })
        } else { try validateAudio(candidate, cancelled: { cancellation.requested }) }
        if cancellation.requested { throw CancellationError() }
        completed = true
        return Prepared(file: candidate, identity: identity, fileExtension: ext)
    }
    /// Bounded RIFF container preflight, before entering Apple's bank loader.
    /// This checks container structure, not SoundFont/DLS synthesis semantics.
    private static func validateBankContainer(_ url: URL, fileExtension: String, byteCount: Int64, cancelled: () -> Bool) throws {
        let input=try FileHandle(forReadingFrom:url);defer{try? input.close()}
        func bytes(_ offset:Int64,_ count:Int)throws->Data {
            try input.seek(toOffset:UInt64(offset))
            guard let data=try input.read(upToCount:count),data.count==count else {
                throw Failure.invalid("The sound-bank container is truncated.")
            }
            return data
        }
        func word(_ data:Data,_ offset:Int)->UInt32 {
            (0..<4).reduce(UInt32(0)) {$0 | UInt32(data[offset+$1]) << (8*$1)}
        }
        guard byteCount>=12 else {throw Failure.invalid("The sound bank has no complete RIFF header.")}
        let header=try bytes(0,12)
        guard String(decoding:header.prefix(4),as:UTF8.self)=="RIFF",
              Int64(word(header,4))+8==byteCount,
              String(decoding:header.suffix(4),as:UTF8.self)==(fileExtension=="sf2" ? "sfbk":"DLS ") else {
            throw Failure.invalid("The sound bank has an invalid RIFF type or declared length.")
        }
        var count=0,topLists=Set<String>()
        func walk(_ start:Int64,_ end:Int64,_ depth:Int)throws {
            guard depth<=16 else {throw Failure.invalid("The sound-bank container is nested too deeply.")}
            var position=start
            while position<end {
                if cancelled(){throw CancellationError()}
                count += 1
                guard count<=100_000,end-position>=8 else {throw Failure.invalid("The sound-bank chunk table is invalid or too large.")}
                let chunk=try bytes(position,8),size=Int64(word(chunk,4)),body=position+8
                guard size<=end-body else {throw Failure.invalid("A sound-bank chunk extends past its container.")}
                let limit=body+size,padded=limit+(size%2)
                guard padded<=end else {throw Failure.invalid("The sound-bank chunk padding is missing.")}
                let identifier=String(decoding:chunk.prefix(4),as:UTF8.self)
                if identifier=="LIST" || identifier=="RIFF" {
                    guard size>=4 else {throw Failure.invalid("The sound-bank list has no type.")}
                    let type=String(decoding:try bytes(body,4),as:UTF8.self)
                    if depth==0 {topLists.insert(type)}
                    try walk(body+4,limit,depth+1)
                }
                position=padded
            }
        }
        try walk(12,byteCount,0)
        guard count>0 else {throw Failure.invalid("The sound bank contains no chunks.")}
        if fileExtension=="sf2",!Set(["INFO","sdta","pdta"]).isSubset(of:topLists) {
            throw Failure.invalid("The SoundFont container is missing required lists.")
        }
    }
    private static func validateAudio(_ url: URL, cancelled: () -> Bool) throws {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard file.length > 0, format.sampleRate.isFinite, format.sampleRate > 0,
              (1...64).contains(format.channelCount),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
            throw Failure.invalid("The selected audio has no readable sample frames or an unsupported channel count.")
        }
        let declaredFrames = file.length
        var frames: Int64 = 0
        while frames < declaredFrames {
            if cancelled() { throw CancellationError() }
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(4096, declaredFrames - frames)))
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else {
                throw Failure.invalid("The selected audio ended before its declared sample frames.")
            }
            for channel in 0..<Int(format.channelCount) {
                for frame in 0..<Int(buffer.frameLength) where !channels[channel][frame].isFinite {
                    throw Failure.invalid("The selected audio contains non-finite samples.")
                }
            }
            frames += Int64(buffer.frameLength)
        }
    }
    func checkpoint() -> Set<String> { owned }
    func discard(_ prepared: Prepared) {
        if prepared.file.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path {
            try? FileManager.default.removeItem(at: prepared.file)
        }
    }
    func rollback(to checkpoint: Set<String>) {
        for name in owned.subtracting(checkpoint) {
            unlinkat(rootDescriptor, name, 0); admitted.removeValue(forKey: name)
        }
        owned.formIntersection(checkpoint)
    }
    /// Verify a catalog's declaration against actual installed bytes, rather
    /// than treating metadata or the existence of a filename as dedup evidence.
    static func verify(_ file: URL, identity: AssetDigest.Identity, cancellation: Cancellation) throws {
        guard try AssetDigest.identity(file, cancelled: { cancellation.requested }) == identity else {
            throw Failure.invalid("The installed asset does not match its declared bytes. Repair it before importing a duplicate.")
        }
    }
    struct Publication: Sendable {
        let root: URL
        fileprivate let directory: URL
        let fileName: String
        let identity: AssetDigest.Identity
        let created: Bool
        fileprivate init(root: URL, directory: URL, fileName: String, identity: AssetDigest.Identity, created: Bool) {
            self.root=root; self.directory=directory; self.fileName=fileName; self.identity=identity; self.created=created
        }
    }
    func willPublish(_ prepared: Prepared) throws {
        try check()
        guard prepared.identity.valid, LibraryBulkImport.selfContainedExtensions.contains(prepared.fileExtension),
              prepared.file.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path else {
            throw Failure.invalid("The candidate is outside this private staging transaction.")
        }
        #if DEBUG
        try inject(.verified); try inject(.beforePublication)
        #endif
        try check()
    }
    /// Worker-side publication uses only values, not mutable coordinator state.
    /// If it cannot return a verified result, it unlinks only its own new object.
    static func install(_ prepared: Prepared, in root: URL, cancellation: Cancellation) throws -> Publication {
        if cancellation.requested { throw CancellationError() }
        let parent = prepared.file.deletingLastPathComponent()
        guard prepared.identity.valid, LibraryBulkImport.selfContainedExtensions.contains(prepared.fileExtension),
              parent.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
              parent.lastPathComponent.hasPrefix(".asset-stage-") else {
            throw Failure.invalid("The candidate is outside the managed staging folder.")
        }
        try verify(prepared.file, identity: prepared.identity, cancellation: cancellation)
        let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.storage(posixError()) }
        defer { close(descriptor) }
        let prefix = prepared.identity.sha256 + "."
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: root.path) }
        catch { throw Failure.storage(error) }
        let candidates = names.filter {
            $0.hasPrefix(prefix) && LibraryBulkImport.selfContainedExtensions.contains(String($0.dropFirst(prefix.count)))
        }.sorted()
        if let existing = candidates.first {
            try verify(root.appendingPathComponent(existing), identity: prepared.identity, cancellation: cancellation)
            return Publication(root: root, directory: parent, fileName: existing, identity: prepared.identity, created: false)
        }
        let name = prefix + prepared.fileExtension
        guard linkat(AT_FDCWD, prepared.file.path, descriptor, name, 0) == 0 else { throw Failure.storage(posixError()) }
        var completed = false
        defer { if !completed { unlinkat(descriptor, name, 0) } }
        try verify(root.appendingPathComponent(name), identity: prepared.identity, cancellation: cancellation)
        let fileDescriptor = openat(descriptor, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fileDescriptor >= 0 else { throw Failure.storage(posixError()) }
        defer { close(fileDescriptor) }
        guard fchmod(fileDescriptor, S_IRUSR) == 0,
              fsync(descriptor) == 0 else { throw Failure.storage(posixError()) }
        if cancellation.requested { throw CancellationError() }
        completed = true
        return Publication(root: root, directory: parent, fileName: name, identity: prepared.identity, created: true)
    }
    func adopt(_ publication: Publication) throws -> URL {
        guard publication.root == root,
              publication.directory.standardizedFileURL.path == directory.standardizedFileURL.path,
              publication.identity.valid,
              publication.fileName.hasPrefix(publication.identity.sha256 + "."),
              LibraryRepair.safeName(publication.fileName) else { throw Failure.invalid("Invalid asset publication receipt.") }
        let before = checkpoint()
        if publication.created { owned.insert(publication.fileName) }
        admitted[publication.fileName] = publication.identity
        do {
            #if DEBUG
            try inject(.afterPublication)
            #endif
            try check()
            return root.appendingPathComponent(publication.fileName)
        } catch { rollback(to: before); throw error }
    }
    func publish(_ prepared: Prepared, validate: (URL) throws -> Void) throws -> URL {
        defer { discard(prepared) }
        try willPublish(prepared)
        try validate(prepared.file)
        let publication = try Self.install(prepared, in: root, cancellation: cancellation)
        return try adopt(publication)
    }
    private func beforeCommit() throws -> [(URL, AssetDigest.Identity)] {
        try check()
        #if DEBUG
        try inject(.beforeCatalogCommit)
        #endif
        try check()
        return admitted.sorted { $0.key < $1.key }.map { (root.appendingPathComponent($0.key), $0.value) }
    }
    @MainActor func commitAfterVerifying(_ publishCatalog: () throws -> Void) async throws {
        do {
            let checks = try beforeCommit(), cancellation = self.cancellation
            try await Task.detached {
                for (file, identity) in checks { try Self.verify(file, identity: identity, cancellation: cancellation) }
            }.value
            try finishCommit(publishCatalog)
        } catch { rollback(to: []); finished = true; cleanup(); throw error }
    }
    /// The closure must perform only the existing atomic catalog write. Do not
    /// put a fallible refresh after its publication point inside this closure.
    func commit(_ publishCatalog: () throws -> Void = {}) throws {
        do {
            for (file, identity) in try beforeCommit() { try Self.verify(file, identity: identity, cancellation: cancellation) }
            try finishCommit(publishCatalog)
        } catch { rollback(to: []); finished = true; cleanup(); throw error }
    }
    private func finishCommit(_ publishCatalog: () throws -> Void) throws {
        try check(); try publishCatalog()
        finished = true; cleanup()
    }
    private func cleanup() {
        try? FileManager.default.removeItem(at: directory)
        flock(lockDescriptor, LOCK_UN)
    }
    deinit {
        if !finished { rollback(to: []); cleanup() }
        close(lockDescriptor); close(rootDescriptor)
    }
}
