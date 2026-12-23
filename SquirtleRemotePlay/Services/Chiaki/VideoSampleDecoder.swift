import Foundation
import AVFoundation
import CoreMedia
import VideoToolbox
import UIKit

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
    /// Real upscale/framegen renderer. When active, frames decode
    /// via VTDecompressionSession to pixel buffers and render in
    /// Metal; when off/auto-disabled the proven display-layer path
    /// below is untouched.
    let enhancer = FrameEnhancer()
    private var vtSession: VTDecompressionSession?
    private var vtFormat: CMVideoFormatDescription?
    private var enqueueCount = 0
    private var vtFailed = false
    private var enhancedSinceOutput = 0
    /// True once a frame actually reached the display/Metal layer.
    private(set) var hasFirstFrame = false
    var onFirstFrame: (() -> Void)?
    /// Cached SPS/PPS (or VPS/SPS/PPS) as Annex-B, for forwarding
    /// to a guest who joined after the stream started — PS5 IDR
    /// frames do not always repeat parameter sets, and without
    /// them the guest decoder can never build a format (black).
    func parameterSetData(codec: Int) -> Data? {
        guard codec == self.codec else { return nil }
        let types = codec == 0 ? [7, 8] : [32, 33, 34]
        let sets = types.compactMap { parameterSets[$0] }
        guard sets.count == types.count else { return nil }
        var out = Data()
        for set in sets { out.append(contentsOf: [0, 0, 0, 1]); out.append(set) }
        return out
    }
    static func hasParameterSets(annexB: Data, codec: Int) -> Bool {
        var found = Set<Int>()
        for nal in splitNALs(annexB) {
            guard let first = nal.first else { continue }
            let type = codec == 0 ? Int(first & 0x1f) : Int((first >> 1) & 0x3f)
            found.insert(type)
        }
        return codec == 0 ? found.isSuperset(of: [7, 8])
                          : found.isSuperset(of: [32, 33, 34])
    }

    private var formatDescription: CMVideoFormatDescription?
    private var parameterSets: [Int: Data] = [:]  // nalType -> bytes
    private var codec: Int = -1                   // 0 H.264, 1/2 H.265
    private var loggedFirstFrame = false
    private var droppedBacklog = 0
    /// Input Delay Compensation: on = display-immediately +
    /// backlog flush (lowest latency); off = queued by PTS,
    /// smoother on jittery WiFi. Read from settings at attach
    /// and refreshed periodically in enqueue.
    var inputDelayCompensation = true
    // Stats overlay counters (1 s windows).
    private let statsLock = NSLock()
    private var statFrames = 0, statBytes = 0
    private var statWindowStart = Date()
    private(set) var statsFPS = 0.0
    private(set) var statsMbps = 0.0
    var statsText: String {
        statsLock.lock(); defer { statsLock.unlock() }
        return String(format: "%.0f fps · %.1f Mbps · drops %d",
                      statsFPS, statsMbps, droppedBacklog)
    }
    private func noteStats(bytes: Int) {
        statsLock.lock()
        statFrames += 1; statBytes += bytes
        let dt = Date().timeIntervalSince(statWindowStart)
        if dt >= 1 {
            statsFPS = Double(statFrames) / dt
            statsMbps = Double(statBytes) * 8 / dt / 1_000_000
            statFrames = 0; statBytes = 0; statWindowStart = Date()
        }
        statsLock.unlock()
    }
    private var lastBacklogIDR = Date.distantPast
    /// Diagnostics -> stream log (first frame / format / layer errors).
    var onLog: ((String) -> Void)?

    init() {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        // Render as soon as possible; Remote Play has no B-frame reorder
        // to wait for and latency matters more than smoothness here.
        displayLayer.preventsDisplaySleepDuringVideoPlayback = true
        // CRITICAL: sample PTS below is host-clock time. Without a
        // controlTimebase on that same clock the layer schedules every
        // frame far in its future and the screen stays black forever
        // (audio/control unaffected) — the device bug this fixes.
        var timebase: CMTimebase?
        if CMTimebaseCreateWithMasterClock(
            allocator: kCFAllocatorDefault,
            masterClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase) == noErr, let timebase {
            CMTimebaseSetRate(timebase, rate: 1.0)
            displayLayer.controlTimebase = timebase
        }
    }

    /// Attach display + Metal layers to a host view, aspect honored.
    func attach(to view: UIView, aspect: String) {
        enhancer.apply(EnhanceConfig.current())
        inputDelayCompensation = EnhanceConfig.inputDelayCompensation()
        enhancer.aspect = aspect
        enhancer.onLog = onLog
        enhancer.onAutoDisable = { [weak self] in self?.vtFailed = true }
        for layer in [displayLayer, enhancer.metalLayer] as [CALayer] {
            if layer.superlayer !== view.layer { view.layer.addSublayer(layer) }
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        displayLayer.frame = view.bounds
        enhancer.metalLayer.frame = view.bounds
        displayLayer.videoGravity = aspect == "Fill" ? .resizeAspectFill
            : aspect == "Stretch" ? .resize : .resizeAspect
        let scale = view.window?.screen.scale ?? UIScreen.main.scale
        displayLayer.contentsScale = scale
        var dw = view.bounds.width * scale, dh = view.bounds.height * scale
        if dw > 1920 { dh *= 1920 / dw; dw = 1920 }
        enhancer.metalLayer.drawableSize = CGSize(width: max(dw,1), height: max(dh,1))
        enhancer.metalLayer.contentsScale = scale
        displayLayer.isHidden = enhancer.active
        enhancer.metalLayer.isHidden = !enhancer.active
        CATransaction.commit()
    }

    func reset() {
        enhancer.reset()
        if let vtSession { VTDecompressionSessionInvalidate(vtSession) }
        vtSession = nil; vtFormat = nil; vtFailed = false
        hasFirstFrame = false; enhancedSinceOutput = 0
        formatDescription = nil
        parameterSets = [:]
        codec = -1
        loggedFirstFrame = false
        droppedBacklog = 0
        displayLayer.flushAndRemoveImage()
    }

    /// Queue one access unit. False = not queued (chiaki requests IDR).
    func enqueue(annexB: Data, codec: Int) -> Bool {
        if codec != self.codec { reset(); self.codec = codec }
        let isHEVC = codec != 0
        var slices: [Data] = []
        var sawParameterSet = false
        var isKeyframe = false

        for nal in Self.splitNALs(annexB) {
            guard let first = nal.first else { continue }
            let type = isHEVC ? Int((first >> 1) & 0x3f) : Int(first & 0x1f)
            let isParam = isHEVC ? (32...34).contains(type) : (type == 7 || type == 8)
            if isParam {
                if parameterSets[type] != nal {
                    parameterSets[type] = nal
                    sawParameterSet = true
                }
            } else if isHEVC ? (0...21).contains(type) : (1...5).contains(type) {
                if isHEVC ? (19...21).contains(type) : type == 5 { isKeyframe = true }
                // Slices only. SEI/AUD/end/filler NALs in the AVCC
                // payload corrupt the sample for VideoToolbox.
                slices.append(nal)
            }
        }
        if sawParameterSet || formatDescription == nil {
            let newFormat = makeFormatDescription(isHEVC: isHEVC)
            if let newFormat {
                if formatDescription == nil ||
                    !CMFormatDescriptionEqual(formatDescription!, otherFormatDescription: newFormat) {
                    formatDescription = newFormat
                    displayLayer.flushAndRemoveImage()
                    let dims = CMVideoFormatDescriptionGetDimensions(newFormat)
                    onLog?("video format \(dims.width)x\(dims.height) \(isHEVC ? "H.265" : "H.264")")
                }
            }
        }
        guard let format = formatDescription, !slices.isEmpty else {
            return false  // no parameter sets yet: ask for IDR
        }
        var requestIDR = false
        if inputDelayCompensation, !displayLayer.isReadyForMoreMediaData {
            // Backlogged: flush stale queued frames and show the
            // latest instead of spiraling latency. The current
            // frame still enqueues (dropping P-frames breaks the
            // reference chain and smears); a throttled IDR request
            // cleans up any reference the flush removed.
            displayLayer.flush()
            droppedBacklog += 1
            if !isKeyframe,
               Date().timeIntervalSince(lastBacklogIDR) > 2 {
                lastBacklogIDR = Date()
                requestIDR = true
            }
        }

        // AVCC payload: each slice prefixed with 4-byte big-endian length.
        var payload = Data()
        payload.reserveCapacity(annexB.count + slices.count * 4)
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
            duration: CMTime(value: 1, timescale: 60),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        var sampleSize = payload.count
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block,
            formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer)
        guard sampleStatus == noErr, let sample = sampleBuffer else { return false }

        if inputDelayCompensation,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0),
                                     to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }

        enqueueCount += 1
        noteStats(bytes: payload.count)
        if enqueueCount % 30 == 0 {
            enhancer.apply(EnhanceConfig.current())
            inputDelayCompensation = EnhanceConfig.inputDelayCompensation()
        }
        if enhancer.active {
            if vtFailed { vtFailed = false; return false }  // IDR after fallback
            return decodeEnhanced(sample, format: format)
        }
        if displayLayer.status == .failed {
            onLog?("video layer failed: \(String(describing: displayLayer.error)) — flushing, IDR")
            displayLayer.flushAndRemoveImage()
            return false
        }
        displayLayer.enqueue(sample)
        if !hasFirstFrame { hasFirstFrame = true; onFirstFrame?() }
        if !loggedFirstFrame {
            loggedFirstFrame = true
            onLog?("first video frame queued (\(payload.count) bytes)")
        }
        return !requestIDR
    }

    private func decodeEnhanced(_ sample: CMSampleBuffer,
                                format: CMVideoFormatDescription) -> Bool {
        if vtSession == nil || vtFormat == nil ||
            !CMFormatDescriptionEqual(vtFormat!, otherFormatDescription: format) {
            if let vtSession { VTDecompressionSessionInvalidate(vtSession) }
            vtSession = nil; vtFormat = format
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String:
                    kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
            var session: VTDecompressionSession?
            let status = VTDecompressionSessionCreate(
                allocator: kCFAllocatorDefault, formatDescription: format,
                decoderSpecification: nil,
                imageBufferAttributes: attrs as CFDictionary,
                outputCallback: nil, decompressionSessionOut: &session)
            guard status == noErr, let session else {
                onLog?("enhance VT session failed (\(status)) — plain path")
                vtFailed = true
                return false
            }
            vtSession = session
            onLog?("enhance decode session up")
        }
        guard let vtSession else { return false }
        enhancedSinceOutput += 1
        if enhancer.submittedCount > 0 {
            enhancedSinceOutput = 0
            if !hasFirstFrame { hasFirstFrame = true; onFirstFrame?() }
        } else if enhancedSinceOutput > 90 {
            // VT accepted 90 frames, produced nothing: fall back
            // to the plain display-layer path instead of black.
            onLog?("enhance decode produced no frames — plain path")
            enhancer.forceDisable(reason: "no decoded output")
            vtFailed = true
            return false
        }
        let enhancer = self.enhancer
        var infoFlags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(
            vtSession, sampleBuffer: sample,
            flags: [._EnableAsynchronousDecompression],
            infoFlagsOut: &infoFlags) { status, _, imageBuffer, _, _ in
                if status == noErr, let imageBuffer {
                    enhancer.submit(imageBuffer)
                }
            }
        if status != noErr {
            onLog?("enhance decode failed (\(status)) — IDR")
            return false
        }
        if !loggedFirstFrame {
            loggedFirstFrame = true
            onLog?("first enhanced frame decoding")
        }
        return true
    }

    private func makeFormatDescription(isHEVC: Bool) -> CMVideoFormatDescription? {
        let types = isHEVC ? [32, 33, 34] : [7, 8]
        let sets = types.compactMap { parameterSets[$0] }
        guard sets.count == types.count else { return nil }
        // Pointers must stay valid for the whole create call: nest the
        // withUnsafeBytes scopes instead of collecting pointers out of
        // them (the old code passed dangling pointers — UB that can
        // yield a garbage format description and a black screen).
        func withPointers(_ index: Int, _ pointers: [UnsafePointer<UInt8>],
                          _ sizes: [Int]) -> CMVideoFormatDescription? {
            if index == sets.count {
                var format: CMVideoFormatDescription?
                let status: OSStatus
                if isHEVC {
                    // Tag color explicitly: untagged HEVC gets
                    // guessed (601/P3) downstream = green tint.
                    // Codec 2 is the PS5 HDR stream: BT.2020+PQ.
                    let hdr = self.codec == 2
                    let ext: [String: Any] = [
                        kCMFormatDescriptionExtension_ColorPrimaries as String:
                            hdr ? kCMFormatDescriptionColorPrimaries_ITU_R_2020
                                : kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
                        kCMFormatDescriptionExtension_TransferFunction as String:
                            hdr ? kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
                                : kCMFormatDescriptionTransferFunction_ITU_R_709_2,
                        kCMFormatDescriptionExtension_YCbCrMatrix as String:
                            hdr ? kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
                                : kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
                    ]
                    status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                        parameterSetPointers: pointers, parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4, extensions: ext as CFDictionary,
                        formatDescriptionOut: &format)
                } else {
                    status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                        parameterSetPointers: pointers, parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4, formatDescriptionOut: &format)
                }
                if status != noErr { onLog?("format description failed (\(status))") }
                return status == noErr ? format : nil
            }
            return sets[index].withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return nil }
                return withPointers(index + 1,
                                    pointers + [base.assumingMemoryBound(to: UInt8.self)],
                                    sizes + [sets[index].count])
            }
        }
        return withPointers(0, [], [])
    }

    /// Annex-B split: 3/4-byte start codes, trailing zeros trimmed.
    /// Mirrors srp_annexb_for_each in srp_pure.c.
    static func splitNALs(_ data: Data) -> [Data] {
        // Scan in place (no [UInt8] copy of the whole AU per frame)
        // and return slices that share the AU's storage.
        var ranges: [Range<Int>] = []
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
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
            for (index, start) in starts.enumerated() {
                var end = index + 1 < starts.count ? starts[index + 1].codeStart : bytes.count
                while end > start.nalStart && bytes[end - 1] == 0 { end -= 1 }
                if end > start.nalStart { ranges.append(start.nalStart..<end) }
            }
        }
        let base = data.startIndex
        return ranges.map { data[(base + $0.lowerBound)..<(base + $0.upperBound)] }
    }
}
