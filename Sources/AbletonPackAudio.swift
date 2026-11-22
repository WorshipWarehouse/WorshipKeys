import Foundation
import AVFoundation
import CryptoKit
import Darwin
import AudioToolbox

/// Derived audio for authorized pack references. Original FLAC bytes remain in
/// the retained pack; container conversion is distinct from source DSP playback.
enum AbletonPackAudio {
    struct Failure:LocalizedError {let detail:String;var errorDescription:String? {"Pack audio: "+detail}}
    struct StreamInfo:Equatable {
        let sampleRate:Int,channels:Int,bits:Int,frames:Int64
        let md5:Data
    }
    struct Artifact:Codable,Equatable {
        let sourceSHA256,derivedSHA256,pcmSHA256:String
        let frames:Int64,sampleRate:Double,channels:Int,sourceBits:Int
        let sourceMD5Verified:Bool
    }
    static func streamInfo(_ bytes:Data)throws->StreamInfo {
        guard bytes.startIndex==0,bytes.count>=42,bytes.prefix(4)==Data("fLaC".utf8),bytes[4]&0x7f==0,
              bytes[5]==0,bytes[6]==0,bytes[7]==34 else{throw Failure(detail:"Missing or invalid first FLAC STREAMINFO block.")}
        let minimum=Int(bytes[8])*256+Int(bytes[9]),maximum=Int(bytes[10])*256+Int(bytes[11])
        let packed=(18..<26).reduce(UInt64(0)){($0<<8)|UInt64(bytes[$1])}
        let rate=Int(packed>>44),channels=Int((packed>>41)&7)+1,bits=Int((packed>>36)&31)+1,frames=Int64(packed&0xfffffffff)
        guard (16...65535).contains(minimum),(minimum...65535).contains(maximum),
              (1...384000).contains(rate),(1...2).contains(channels),(4...24).contains(bits),frames>0 else{throw Failure(detail:"Unsupported FLAC precision, channels, rate or unknown frame count. Original bytes are unchanged.")}
        return StreamInfo(sampleRate:rate,channels:channels,bits:bits,frames:frames,md5:bytes.subdata(in:26..<42))
    }
    private static func header(_ source:URL)throws->Data {
        let fd=open(source.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else{throw Failure(detail:"Cannot open a regular FLAC source.")}
        var info=stat()
        guard fstat(fd,&info)==0,(info.st_mode&S_IFMT)==S_IFREG else{close(fd);throw Failure(detail:"FLAC source is not a regular file.")}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true);defer{try? file.close()}
        return try file.read(upToCount:42) ?? Data()
    }
    private struct PCMHash {
        var canonical=SHA256(),integer=Insecure.MD5()
        var words:[UInt32],bytes:[UInt8]
        let channels:Int,bits:Int
        init(channels:Int,bits:Int){self.channels=channels;self.bits=bits;words=[UInt32](repeating:0,count:4096*channels);bytes=[UInt8](repeating:0,count:4096*channels*((bits+7)/8))}
        mutating func add(_ buffer:AVAudioPCMBuffer)throws {
            let frames=Int(buffer.frameLength),width=(bits+7)/8
            guard frames<=4096,Int(buffer.format.channelCount)==channels,let data=buffer.floatChannelData else{throw Failure(detail:"Unexpected decoded PCM buffer shape.")}
            let scale=Double(1<<(bits-1)),minimum = -Int64(1<<(bits-1)),maximum=Int64((1<<(bits-1))-1)
            for frame in 0..<frames {for channel in 0..<channels {
                let sample=data[channel][frame],scaled=Double(sample)*scale
                guard sample.isFinite,scaled.rounded()==scaled,scaled>=Double(minimum),scaled<=Double(maximum) else{throw Failure(detail:"Decoded samples do not match the declared integer precision.")}
                let index=frame*channels+channel,integer=Int32(scaled)
                words[index]=sample.bitPattern.littleEndian
                for byte in 0..<width {bytes[index*width+byte]=UInt8(truncatingIfNeeded:integer >> (byte*8))}
            }}
            words.withUnsafeBytes{canonical.update(bufferPointer:UnsafeRawBufferPointer(rebasing:$0[..<(frames*channels*4)]))}
            bytes.withUnsafeBytes{integer.update(bufferPointer:UnsafeRawBufferPointer(rebasing:$0[..<(frames*channels*width)]))}
        }
    }
    /// Decode to actual float PCM AIFF/WAV/CAF, reread and compare every sample,
    /// then atomically link into a new destination without replacing any file.
    @MainActor static func decodeFLAC(_ source:URL,to destination:URL,expectedSHA256:String,maximumBytes:Int64=2_000_000_000,cancelled:()->Bool={false})async throws->Artifact {
        let ext=destination.pathExtension.lowercased(),fm=FileManager.default
        guard ["aif","aiff","wav","caf"].contains(ext),maximumBytes>=4096,maximumBytes<=2_000_000_000 else{throw Failure(detail:"Choose a supported PCM container and bounded output budget.")}
        let sourceHash=try await ManagedImportAssets.fingerprint(source,maximum:2_000_000_000,cancelled:cancelled)
        guard sourceHash==expectedSHA256 else{throw Failure(detail:"Extracted source hash changed before decoding.")}
        let info=try streamInfo(header(source)),frameBytes=Int64(info.channels*4)
        guard info.frames<=(maximumBytes-4096)/frameBytes else{throw Failure(detail:"Decoded audio exceeds its byte budget.")}
        let temporary=destination.deletingLastPathComponent().appendingPathComponent(".decode-"+UUID().uuidString,isDirectory:true)
        guard mkdir(temporary.path,S_IRWXU)==0 else{throw Failure(detail:"Cannot create an exclusive decoding directory.")}
        defer{try? fm.removeItem(at:temporary)}
        let outputURL=temporary.appendingPathComponent("PCM."+ext)
        let input=try AVAudioFile(forReading:source,commonFormat:.pcmFormatFloat32,interleaved:false)
        guard input.processingFormat.sampleRate==Double(info.sampleRate),Int(input.processingFormat.channelCount)==info.channels,input.length==info.frames,
              let buffer=AVAudioPCMBuffer(pcmFormat:input.processingFormat,frameCapacity:4096) else{throw Failure(detail:"Decoder format/frame count disagrees with STREAMINFO.")}
        let settings:[String:Any]=[AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:info.sampleRate,AVNumberOfChannelsKey:info.channels,AVLinearPCMBitDepthKey:32,AVLinearPCMIsFloatKey:true,AVLinearPCMIsBigEndianKey:["aif","aiff"].contains(ext),AVLinearPCMIsNonInterleaved:false]
        var writer:AVAudioFile?=try AVAudioFile(forWriting:outputURL,settings:settings,commonFormat:.pcmFormatFloat32,interleaved:false)
        var original=PCMHash(channels:info.channels,bits:info.bits),frames:Int64=0
        while frames < info.frames {
            if cancelled(){throw CancellationError()}
            try input.read(into:buffer,frameCount:AVAudioFrameCount(min(4096,info.frames-frames)))
            if buffer.frameLength==0 {break}
            guard Int64(buffer.frameLength)<=info.frames-frames else{throw Failure(detail:"Decoded frames exceed declared length.")}
            try original.add(buffer);try writer!.write(from:buffer);frames+=Int64(buffer.frameLength)
            await Task.yield()
        }
        writer=nil // Finalize container metadata before verification.
        guard frames==info.frames else{throw Failure(detail:"Truncated decoded audio.")}
        let md5=Data(original.integer.finalize()),hasMD5=info.md5.contains{$0 != 0}
        guard !hasMD5 || md5==info.md5 else{throw Failure(detail:"Decoded integer PCM does not match FLAC's source checksum.")}
        let originalPCM=original.canonical.finalize().map{String(format:"%02x",$0)}.joined()
        let decoded=try AVAudioFile(forReading:outputURL,commonFormat:.pcmFormatFloat32,interleaved:false)
        guard decoded.length==frames,decoded.processingFormat.sampleRate==Double(info.sampleRate),Int(decoded.processingFormat.channelCount)==info.channels else{throw Failure(detail:"Derived container changed format or frame count.")}
        var verified=PCMHash(channels:info.channels,bits:info.bits),readFrames:Int64=0
        while readFrames < frames {
            if cancelled(){throw CancellationError()}
            try decoded.read(into:buffer,frameCount:AVAudioFrameCount(min(4096,frames-readFrames)))
            if buffer.frameLength==0 {break}
            try verified.add(buffer);readFrames+=Int64(buffer.frameLength);await Task.yield()
        }
        let pcm=verified.canonical.finalize().map{String(format:"%02x",$0)}.joined()
        guard readFrames==frames,pcm==originalPCM else{throw Failure(detail:"Derived audio does not preserve decoded PCM samples.")}
        let size=Int64(try outputURL.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max)
        guard size<=maximumBytes else{throw Failure(detail:"Derived container exceeds the output budget.")}
        let derivedHash=try await ManagedImportAssets.fingerprint(outputURL,maximum:maximumBytes,cancelled:cancelled)
        guard try await ManagedImportAssets.fingerprint(source,maximum:2_000_000_000,cancelled:cancelled)==sourceHash else{throw Failure(detail:"Original compressed source changed during decoding.")}
        if cancelled(){throw CancellationError()}
        guard Darwin.link(outputURL.path,destination.path)==0 else{throw Failure(detail:"Output already exists or could not be atomically published. Existing data was retained.")}
        return Artifact(sourceSHA256:sourceHash,derivedSHA256:derivedHash,pcmSHA256:pcm,frames:frames,sampleRate:Double(info.sampleRate),channels:info.channels,sourceBits:info.bits,sourceMD5Verified:hasMD5)
    }
}
