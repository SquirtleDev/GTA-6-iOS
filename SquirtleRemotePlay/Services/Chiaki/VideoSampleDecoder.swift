import Foundation
import AVFoundation
import CoreMedia
import VideoToolbox
import UIKit
import QuartzCore
import CoreImage
import Photos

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
    /// Decode-health tracking. The old code reset the failure
    /// counter whenever submittedCount > 0 — i.e. forever, once
    /// any frame had ever decoded — so a VT session that broke
    /// mid-stream (guest freeze, "enhance decode failed
    /// (-12900)") failed every frame and the plain-path
    /// fallback NEVER tripped. Track output *changes* instead.
    private var lastSeenSubmitted = 0
    private var lastOutputAt = 0.0
    private var appliedConfig: EnhanceConfig?
    /// PiP renders the plain display layer only (Metal layer
    /// cannot go PiP): while PiP is up, enhancement is bypassed
    /// and frames enqueue to displayLayer; restored after.
    private(set) var pipActive = false
    func setPiPActive(_ active: Bool) {
        guard pipActive != active else { return }
        pipActive = active
        appliedConfig = nil
        refreshEnhanceConfig()
        syncLayerVisibility()
        onLog?(active ? "PiP on — plain path for PiP window"
                      : "PiP off — enhancement restored")
    }
    /// Screenshot: enhancer's latest decoded buffer when
    /// available; on the plain path, queue capture of the next
    /// keyframe (caller requests IDR so it lands immediately)
    /// and decode that one frame with VT.
    private var screenshotWaiters: [(UIImage?) -> Void] = []
    func captureScreenshot(requestIDR: @escaping () -> Void,
                           completion: @escaping (UIImage?) -> Void) {
        if let buffer = enhancer.latestBuffer, enhancer.active,
           let image = Self.image(from: buffer) {
            completion(image); return
        }
        screenshotWaiters.append(completion)
        requestIDR()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, !self.screenshotWaiters.isEmpty else { return }
            let waiters = self.screenshotWaiters
            self.screenshotWaiters = []
            waiters.forEach { $0(nil) }
        }
    }
    private func fulfillScreenshot(sample: CMSampleBuffer,
                                   format: CMVideoFormatDescription) {
        guard !screenshotWaiters.isEmpty else { return }
        let waiters = screenshotWaiters
        screenshotWaiters = []
        let image = Self.decodeOneFrame(sample: sample, format: format)
            .flatMap { Self.image(from: $0) }
        DispatchQueue.main.async { waiters.forEach { $0(image) } }
    }
    private static func decodeOneFrame(sample: CMSampleBuffer,
                                       format: CMVideoFormatDescription) -> CVPixelBuffer? {
        var session: VTDecompressionSession?
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String:
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ]
        guard VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: format,
            decoderSpecification: nil,
            imageBufferAttributes: attrs as CFDictionary,
            outputCallback: nil, decompressionSessionOut: &session) == noErr,
            let session else { return nil }
        defer { VTDecompressionSessionInvalidate(session) }
        var out: CVPixelBuffer?
        var flags = VTDecodeInfoFlags()
        // Synchronous decode (no async flag): callback fires
        // before return for a keyframe.
        let status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sample, flags: [],
            infoFlagsOut: &flags) { status, _, imageBuffer, _, _ in
                if status == noErr { out = imageBuffer }
            }
        return status == noErr ? out : nil
    }
    private static let ciContext = CIContext()
    static func image(from buffer: CVPixelBuffer) -> UIImage? {
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let cg = ciContext.createCGImage(ci, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
    /// Save to Photos (add-only permission). Completion on main
    /// with success + human-readable result for the UI pill/log.
    static func saveToPhotos(_ image: UIImage,
                             completion: @escaping (Bool, String) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    completion(false, "Photos permission denied — enable in iPhone Settings")
                }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { ok, error in
                DispatchQueue.main.async {
                    completion(ok, ok ? "Screenshot saved to Photos"
                                      : "Save failed: \(error?.localizedDescription ?? "unknown")")
                }
            }
        }
    }
    /// Set from the VT callback thread on async decode error;
    /// consumed on the enqueue thread (never invalidate a VT
    /// session from inside its own callback).
    private let vtLock = NSLock()
    private var vtSessionBroken = false
    private var vtAsyncFailures = 0
    /// True once a frame actually reached the display/Metal layer.
    private(set) var hasFirstFrame = false
    var onFirstFrame: (() -> Void)?
    /// v1.45 guest fallback: force plain display-layer path
    /// (enhancer/Metal bypassed) until reset() / new session.
    private(set) var forcePlainPath = false
    private(set) var decodedFrames = 0
    private(set) var lastEnqueueRejected = false
    private(set) var lastDecoderError = 0
    var diagnosticParamsMask: Int {
        var mask = 0
        for (i, t) in [32, 33, 34, 7, 8].enumerated()
        where parameterSets[t] != nil { mask |= 1 << i }
        return mask
    }
    var diagnosticCodec: Int { codec }
    /// Host asked (or local watchdog decided): reset the
    /// decoder, go plain path, keep parameter sets so the
    /// next keyframe can build a format immediately.
    /// Cache parameter sets from any complete AU (even a
    /// non-keyframe dropped while awaiting IDR).
    func cacheParameterSets(annexB data: Data, codec: Int) {
        for nal in Self.splitNALs(data) {
            guard let first = nal.first else { continue }
            let type = codec == 0 ? Int(first & 0x1F)
                : Int((first >> 1) & 0x3F)
            if [7, 8, 32, 33, 34].contains(type) {
                parameterSets[type] = Data(nal)
            }
        }
    }
    func resetForGuestFallback() {
        forcePlainPath = true
        enhancer.forceDisable(reason: "guest first-frame fallback")
        if let vtSession { VTDecompressionSessionInvalidate(vtSession) }
        vtSession = nil; vtFormat = nil; vtFailed = false
        formatDescription = nil
        hasFirstFrame = false
        loggedFirstFrame = false
        displayLayer.flushAndRemoveImage()
        syncLayerVisibility()
        onLog?("decoder reset — plain path, waiting keyframe")
    }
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
    /// Apply settings; a config change re-arms enhancement, so
    /// drop any broken VT session/failure state with it —
    /// otherwise re-enabling after auto-disable reuses the
    /// dead session and freezes again.
    private func refreshEnhanceConfig() {
        var config = EnhanceConfig.current()
        if pipActive || forcePlainPath || !hasFirstFrame {
            // Plain path until the first frame actually
            // displays; enhancer can only black-screen it.
            config.upscale = "Off"; config.frameGen = "Off"
        }
        if config != appliedConfig {
            appliedConfig = config
            if let vtSession { VTDecompressionSessionInvalidate(vtSession) }
            vtSession = nil; vtFormat = nil; vtFailed = false
            vtConsecutiveFailures = 0; enhancedSinceOutput = 0
            lastSeenSubmitted = enhancer.submittedCount
            lastOutputAt = 0
            vtLock.lock(); vtSessionBroken = false; vtAsyncFailures = 0; vtLock.unlock()
        }
        enhancer.apply(config)
    }

    func attach(to view: UIView, aspect: String) {
        refreshEnhanceConfig()
        inputDelayCompensation = EnhanceConfig.inputDelayCompensation()
        enhancer.aspect = aspect
        enhancer.onLog = onLog
        enhancer.onAutoDisable = { [weak self] in
            guard let self else { return }
            self.vtFailed = true
            // CRITICAL: attach() hid the plain layer while the
            // enhancer was active. Falling back without un-hiding
            // it left the black Metal layer on top forever —
            // the HDR black screen (VT produced nothing for the
            // 10-bit stream, watchdog disabled the enhancer, and
            // the working plain path stayed hidden underneath).
            self.syncLayerVisibility()
        }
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
        CATransaction.commit()
        syncLayerVisibility()
    }

    /// Plain layer visible iff enhancer is not rendering.
    /// Called on attach, on every enqueue (config can flip via
    /// the periodic settings refresh), and on auto-disable.
    private func syncLayerVisibility() {
        let enhanced = enhancer.active
        if displayLayer.isHidden != enhanced
            || enhancer.metalLayer.isHidden == enhanced {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.displayLayer.isHidden = self.enhancer.active
                self.enhancer.metalLayer.isHidden = !self.enhancer.active
            }
        }
    }

    func reset() {
        forcePlainPath = false
        decodedFrames = 0
        lastEnqueueRejected = false
        lastDecoderError = 0
        enhancer.reset()
        if let vtSession { VTDecompressionSessionInvalidate(vtSession) }
        vtSession = nil; vtFormat = nil; vtFailed = false
        hasFirstFrame = false; enhancedSinceOutput = 0; vtConsecutiveFailures = 0
        lastSeenSubmitted = 0; lastOutputAt = 0
        vtLock.lock(); vtSessionBroken = false; vtAsyncFailures = 0; vtLock.unlock()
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
            lastEnqueueRejected = true
            lastDecoderError = 1 // no parameter sets/format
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
            refreshEnhanceConfig()
            inputDelayCompensation = EnhanceConfig.inputDelayCompensation()
        }
        syncLayerVisibility()
        if isKeyframe { fulfillScreenshot(sample: sample, format: format) }
        if vtFailed {
            // Fell back to the plain layer mid-stream: it has no
            // reference frames, so only a keyframe can start it.
            // Drop P-frames + ask IDR (guest reassembler does
            // the same on false) instead of feeding the plain
            // layer reference-less frames that freeze/smear.
            if enhancer.active || !isKeyframe {
                if enhancer.active { vtFailed = false }
                return false
            }
            vtFailed = false  // keyframe: plain path starts clean
        }
        if enhancer.active {
            return decodeEnhanced(sample, format: format, isKeyframe: isKeyframe)
        }
        if displayLayer.status == .failed {
            onLog?("video layer failed: \(String(describing: displayLayer.error)) — flushing, IDR")
            displayLayer.flushAndRemoveImage()
            return false
        }
        displayLayer.enqueue(sample)
        decodedFrames += 1
        lastEnqueueRejected = false
        if !hasFirstFrame { hasFirstFrame = true; onFirstFrame?() }
        if !loggedFirstFrame {
            loggedFirstFrame = true
            onLog?("first video frame queued (\(payload.count) bytes)")
        }
        return !requestIDR
    }

    private var vtConsecutiveFailures = 0
    private func decodeEnhanced(_ sample: CMSampleBuffer,
                                format: CMVideoFormatDescription,
                                isKeyframe: Bool) -> Bool {
        if vtSession == nil || vtFormat == nil ||
            !CMFormatDescriptionEqual(vtFormat!, otherFormatDescription: format) {
            if let vtSession { VTDecompressionSessionInvalidate(vtSession) }
            vtSession = nil; vtFormat = format
            // HDR (codec 2) is HEVC Main10. Asking VT for 8-bit
            // output from a 10-bit stream can yield a session
            // that accepts frames and produces NOTHING (black).
            // Request native 10-bit biplanar for HDR (the Metal
            // shader reads r16/rg16 planes), 8-bit otherwise;
            // if session creation rejects it, retry the other.
            let primary: OSType = codec == 2
                ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            let fallback: OSType = codec == 2
                ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            var session: VTDecompressionSession?
            var status: OSStatus = noErr
            for pixelFormat in [primary, fallback] {
                let attrs: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                ]
                status = VTDecompressionSessionCreate(
                    allocator: kCFAllocatorDefault, formatDescription: format,
                    decoderSpecification: nil,
                    imageBufferAttributes: attrs as CFDictionary,
                    outputCallback: nil, decompressionSessionOut: &session)
                if status == noErr, session != nil { break }
                session = nil
            }
            guard status == noErr, let session else {
                // No VT session at all: disable the enhancer for
                // real (plain display-layer path, layer un-hidden
                // via onAutoDisable) instead of retrying forever
                // behind a black Metal layer.
                onLog?("enhance VT session failed (\(status)) — plain path")
                enhancer.forceDisable(reason: "VT session failed")
                vtFailed = true
                return false
            }
            vtSession = session
            // NOTE: do not reset vtConsecutiveFailures here — a
            // recreated session that keeps failing must still
            // reach the plain-path fallback. Only real decoded
            // output (below) clears the counter.
            lastSeenSubmitted = enhancer.submittedCount
            lastOutputAt = CACurrentMediaTime()
            enhancedSinceOutput = 0
            onLog?("enhance decode session up\(codec == 2 ? " (HDR 10-bit)" : "")")
        }
        guard let vtSession else { return false }
        // Async callback reported a decode error since the last
        // frame: the session is poisoned, recreate it on the
        // next (key)frame instead of feeding it forever.
        vtLock.lock()
        let broken = vtSessionBroken
        let asyncFailures = vtAsyncFailures
        vtSessionBroken = false; vtAsyncFailures = 0
        vtLock.unlock()
        if broken {
            VTDecompressionSessionInvalidate(vtSession)
            self.vtSession = nil; vtFormat = nil
            vtConsecutiveFailures += max(asyncFailures, 1)
            if vtConsecutiveFailures >= 3 {
                enhancer.forceDisable(reason: "decode failing")
                vtFailed = true
            }
            return false  // IDR; fresh session on the keyframe
        }
        enhancedSinceOutput += 1
        let now = CACurrentMediaTime()
        if enhancer.submittedCount != lastSeenSubmitted {
            // Real output since last frame: healthy.
            lastSeenSubmitted = enhancer.submittedCount
            lastOutputAt = enhancer.lastSubmitAt > 0 ? enhancer.lastSubmitAt : now
            enhancedSinceOutput = 0
            vtConsecutiveFailures = 0
            decodedFrames += 1
            lastEnqueueRejected = false
            if !hasFirstFrame { hasFirstFrame = true; onFirstFrame?() }
        } else if enhancedSinceOutput > 90 ||
                    (lastOutputAt > 0 && now - lastOutputAt > 2 && enhancedSinceOutput > 30) {
            // Frames flowing in, nothing coming out (never
            // started, or froze mid-stream): plain path + IDR
            // instead of a frozen last frame forever.
            onLog?("enhance decode stalled — plain path")
            VTDecompressionSessionInvalidate(vtSession)
            self.vtSession = nil; vtFormat = nil
            enhancer.forceDisable(reason: "decode stalled")
            vtFailed = true
            return false
        }
        let enhancer = self.enhancer
        var infoFlags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(
            vtSession, sampleBuffer: sample,
            flags: [._EnableAsynchronousDecompression],
            infoFlagsOut: &infoFlags) { [weak self] status, _, imageBuffer, _, _ in
                if status == noErr, let imageBuffer {
                    enhancer.submit(imageBuffer)
                } else if status != noErr, let self {
                    // Async errors were silently dropped before:
                    // sync returned noErr, no frame ever arrived,
                    // picture froze with no fallback. Flag the
                    // session broken; enqueue thread recreates.
                    self.vtLock.lock()
                    self.vtSessionBroken = true
                    self.vtAsyncFailures += 1
                    self.vtLock.unlock()
                }
            }
        if status != noErr {
            vtConsecutiveFailures += 1
            // Throttle: this log lands in the guest pill; one
            // line per failure spams it at frame rate.
            if vtConsecutiveFailures == 1 || vtConsecutiveFailures % 30 == 0 {
                onLog?("enhance decode failed (\(status)) — IDR")
            }
            // A failed session rarely recovers in place (lost
            // reference = -12900 on every following frame).
            // Invalidate now; the IDR keyframe gets a fresh
            // session. Keyframes failing twice, or any three
            // failures running, means enhancement itself is
            // broken on this stream: plain path shows it.
            VTDecompressionSessionInvalidate(vtSession)
            self.vtSession = nil; vtFormat = nil
            if vtConsecutiveFailures >= 3 || (isKeyframe && vtConsecutiveFailures >= 2) {
                enhancer.forceDisable(reason: "decode failing")
                vtFailed = true
            }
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
                var status: OSStatus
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
                    if status != noErr {
                        // Color-extension tagging must never be the
                        // reason there is no format at all (no format
                        // = every frame dropped = black, audio fine).
                        // The SPS VUI already carries BT.2020/PQ for
                        // HDR; untagged beats black.
                        onLog?("HEVC format with color tags failed (\(status)) — retrying untagged")
                        format = nil
                        status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                            allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                            parameterSetPointers: pointers, parameterSetSizes: sizes,
                            nalUnitHeaderLength: 4, extensions: nil,
                            formatDescriptionOut: &format)
                    }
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
