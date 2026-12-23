import Foundation
import AVFoundation
import CoreMedia
import VideoToolbox

/// Annex-B (H.264/H.265) -> AVSampleBufferDisplayLayer decode path.
///
/// Chiaki delivers one access unit per video callback. This class splits
/// NALs, builds/refreshes the CMVideoFormatDescription from parameter
/// sets (SPS/PPS, or VPS/SPS/PPS for HEVC), converts slices to AVCC
/// (4-byte length-prefixed), and enqueues sample buffers for immediate
/// display — the lowest-latency path, no decode queue of our own.
/// Returning false from enqueue() makes chiaki request a fresh IDR,
/// which is the correct recovery for any failure here.
///
/// NOT device-verified yet: first real check is the chiaki IPA on the
/// iPhone against the PS5 (see CHIAKI.md milestones). The Annex-B
/// splitting rules mirror srp_annexb_for_each, unit-tested on Linux.
final class VideoSampleDecoder {
    let displayLayer = AVSampleBufferDisplayLayer()

    private var formatDescription: CMVideoFormatDescription?
    private var parameterSets: [Int: Data] = [:]  // nalType -> bytes
    private var codec: Int = -1                   // 0 H.264, 1/2 H.265

    init() {
        displayLayer.videoGravity = .resizeAspect
        // Render as soon as possible; Remote Play has no B-frame reorder
        // to wait for and latency matters more than smoothness here.
        displayLayer.preventsDisplaySleepDuringVideoPlayback = true
    }

    func reset() {
        formatDescription = nil
        parameterSets = [:]
        codec = -1
        displayLayer.flush()
    }

    /// Queue one access unit. False = not queued (chiaki requests IDR).
    func enqueue(annexB: Data, codec: Int) -> Bool {
        if codec != self.codec { reset(); self.codec = codec }
        let isHEVC = codec != 0
        var slices: [Data] = []
        var sawParameterSet = false

        for nal in Self.splitNALs(annexB) {
            guard let first = nal.first else { continue }
            let type = isHEVC ? Int((first >> 1) & 0x3f) : Int(first & 0x1f)
            let isParam = isHEVC ? (32...34).contains(type) : (type == 7 || type == 8)
            if isParam {
                if parameterSets[type] != nal {
                    parameterSets[type] = nal
                    sawParameterSet = true
                }
            } else if type != 6 && type != 9 && type != 35 && type != 36 {
                // Skip SEI/AUD; keep slices (and anything else decodable).
                slices.append(nal)
            }
        }
        if sawParameterSet || formatDescription == nil {
            formatDescription = makeFormatDescription(isHEVC: isHEVC)
            if formatDescription != nil { displayLayer.flush() }
        }
        guard let format = formatDescription, !slices.isEmpty else {
            return false  // no parameter sets yet: ask for IDR
        }

        // AVCC payload: each slice prefixed with 4-byte big-endian length.
        var payload = Data()
        for slice in slices {
            var len = UInt32(slice.count).bigEndian
            withUnsafeBytes(of: &len) { payload.append(contentsOf: $0) }
            payload.append(slice)
        }

        var blockBuffer: CMBlockBuffer?
        let status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil,
            blockLength: payload.count, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: payload.count,
            flags: 0, blockBufferOut: &blockBuffer)
        guard status == kCMBlockBufferNoErr, let block = blockBuffer else { return false }
        let copyStatus = payload.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base, blockBuffer: block, offsetIntoDestination: 0,
                dataLength: payload.count)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return false }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block,
            formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer)
        guard sampleStatus == noErr, let sample = sampleBuffer else { return false }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0),
                                     to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }

        if displayLayer.status == .failed { displayLayer.flush() }
        displayLayer.enqueue(sample)
        return displayLayer.status != .failed
    }

    private func makeFormatDescription(isHEVC: Bool) -> CMVideoFormatDescription? {
        let types = isHEVC ? [32, 33, 34] : [7, 8]
        let sets = types.compactMap { parameterSets[$0] }
        guard sets.count == types.count else { return nil }
        var pointers: [UnsafePointer<UInt8>] = []
        var sizes: [Int] = []
        // Parameter set Data lives in self.parameterSets; pointers are
        // only needed for the duration of the create call, which copies.
        for set in sets {
            set.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    pointers.append(base.assumingMemoryBound(to: UInt8.self))
                    sizes.append(set.count)
                }
            }
        }
        guard pointers.count == sets.count else { return nil }
        var format: CMVideoFormatDescription?
        let status: OSStatus
        if isHEVC {
            status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                parameterSetPointers: pointers, parameterSetSizes: sizes,
                nalUnitHeaderLength: 4, extensions: nil,
                formatDescriptionOut: &format)
        } else {
            status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                parameterSetPointers: pointers, parameterSetSizes: sizes,
                nalUnitHeaderLength: 4, formatDescriptionOut: &format)
        }
        return status == noErr ? format : nil
    }

    /// Annex-B split: 3/4-byte start codes, trailing zeros trimmed.
    /// Mirrors srp_annexb_for_each in srp_pure.c.
    static func splitNALs(_ data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var starts: [(nalStart: Int, codeStart: Int)] = []
        var i = 0
        while i + 3 <= bytes.count {
            if bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 1 {
                starts.append((i + 3, i))
                i += 3
            } else {
                i += 1
            }
        }
        var out: [Data] = []
        for (index, start) in starts.enumerated() {
            var end = index + 1 < starts.count ? starts[index + 1].codeStart : bytes.count
            while end > start.nalStart && bytes[end - 1] == 0 { end -= 1 }
            if end > start.nalStart {
                out.append(Data(bytes[start.nalStart..<end]))
            }
        }
        return out
    }
}
