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
}

/// Shared owned-file operations for importers; no render-thread work.
enum ManagedImportAssets {
    struct Failure:LocalizedError {let detail:String;var errorDescription:String?{"Imported asset: "+detail}}
    private static func readingHandle(_ url:URL)throws->FileHandle {
        let descriptor=open(url.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC)
        guard descriptor>=0 else{throw Failure(detail:"Could not open a regular source sample.")}
        var info=stat()
        guard fstat(descriptor,&info)==0,(info.st_mode & S_IFMT)==S_IFREG else{close(descriptor);throw Failure(detail:"Sample is not a regular file.")}
        return FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
    }
    @MainActor static func fingerprint(_ url:URL,maximum:Int64,cancelled:()->Bool)async throws->String {
        let handle=try readingHandle(url);defer{try? handle.close()}
        var digest=SHA256(),total:Int64=0
        while true {
            if cancelled(){throw CancellationError()}
            let data=try handle.read(upToCount:1<<20) ?? Data();if data.isEmpty{break}
            guard Int64(data.count)<=maximum-total else{throw Failure(detail:"Sample grew beyond its hash/copy limit.")};total+=Int64(data.count);digest.update(data:data)
            await Task.yield()
        }
        return digest.finalize().map{String(format:"%02x",$0)}.joined()
    }
    @MainActor static func copy(_ source:URL,to destination:URL,maximum:Int64,cancelled:()->Bool)async throws->Int64 {
        let descriptor=open(destination.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,S_IRUSR|S_IWUSR)
        guard descriptor>=0 else{throw Failure(detail:"Could not exclusively create sample copy.")}
        let output=FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
        var complete=false
        defer{try? output.close();if !complete{try? FileManager.default.removeItem(at:destination)}}
        let input=try readingHandle(source);defer{try? input.close()}
        var total:Int64=0
        while true {
            if cancelled(){throw CancellationError()}
            let bytes=try input.read(upToCount:1<<20) ?? Data();if bytes.isEmpty{break}
            guard Int64(bytes.count)<=maximum-total else{throw Failure(detail:"Sample grew beyond the copy limit.")}
            try output.write(contentsOf:bytes);total+=Int64(bytes.count);await Task.yield()
        }
        try output.synchronize();complete=true;return total
    }
}
