import Foundation
import UIKit
import Metal
import MetalFX
import QuartzCore
import CoreVideo

/// Real on-device frame enhancement (was placeholder settings):
///
/// Upscale modes (rendered in Metal from the decoded frame):
///  - "Sharp":     AMD-CAS-style adaptive sharpening fragment pass.
///  - "MetalFX":   Apple MetalFX Spatial Scaler + RCAS sharpen.
///  - "FSR-style": same MetalFX spatial path (FSR-class) with a
///                 stronger sharpen; directional edge-adaptive
///                 shader fallback when MetalFX is unavailable.
///  - "Bilinear":  plain linear filtering (baseline).
/// Frame Gen modes (interpolation between decoded frames):
///  - "Blend · 60":  crossfade interpolation toward the target rate.
///  - "Motion · 120": same; with Motion Vectors on, GPU block
///                 matching warps both frames before blending.
///  - "Optical Flow · 120": always motion-vector warp (block-
///                 matching optical flow), ignoring the MV toggle.
/// Honest limits: interpolation needs the next frame, so it adds
/// ~half a source-frame of latency; it only helps when the source
/// fps is below the panel rate (iPhone 14 panel is 60 Hz, so a
/// 120 target caps at 60 there; 30 fps streams become 60).
/// Auto-Disable If Slow watches GPU frame time + achieved rate and
/// falls back to the plain display-layer path if we can't keep up.
struct EnhanceConfig: Equatable {
    var upscale = "MetalFX"
    var frameGen = "Optical Flow · 120"
    var target = 120
    var motionVectors = false
    var autoDisableSlow = true
    var enabled: Bool { upscale != "Off" || frameGen != "Off" }
    /// Read the persisted settings (host + guest decoders both use
    /// this; no plumbing through every view). Defaults are the
    /// defaults: MetalFX / framegen Optical Flow · 120 /
    /// target 120 / motion vectors Off / auto-disable On.
    static func current() -> EnhanceConfig {
        var c = EnhanceConfig()
        guard let d = UserDefaults.standard.data(forKey: "squirtleRemotePlay.settings.v1"),
              let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        else { return c }
        if let v = obj["upscale"] as? String { c.upscale = v }
        // Pre-MetalFX-default saves carry the old Sharp default;
        // SettingsStore migrates + marks them, mirror it here for
        // reads that happen before that save lands.
        if obj["upscaleMetalFXDefault"] == nil && c.upscale == "Sharp" {
            c.upscale = "MetalFX"
        }
        if let v = obj["frameGen"] as? String { c.frameGen = v }
        if let v = obj["frameGenTarget"] as? NSNumber { c.target = v.intValue }
        // Pre-Optical-Flow-default saves carry frameGen="Off" (or
        // the old placeholder, target still missing); mirror the
        // SettingsStore migration for early reads.
        if obj["frameGenOpticalDefault"] == nil &&
            (c.frameGen == "Off" || obj["frameGenTarget"] == nil) {
            c.frameGen = "Optical Flow · 120"
        }
        if let v = obj["motionVectors"] as? NSNumber { c.motionVectors = v.boolValue }
        if let v = obj["autoDisableSlow"] as? NSNumber { c.autoDisableSlow = v.boolValue }
        return c
    }
}

final class FrameEnhancer: NSObject {
    let metalLayer = CAMetalLayer()
    var onLog: ((String) -> Void)?
    /// Fired when auto-disable trips; decoder falls back + IDR.
    var onAutoDisable: (() -> Void)?
    private(set) var config = EnhanceConfig()
    private(set) var autoDisabled = false
    var active: Bool { config.enabled && !autoDisabled && device != nil }

    private let device = MTLCreateSystemDefaultDevice()
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var motionPipeline: MTLComputePipelineState?
    private var textureCache: CVMetalTextureCache?
    private var displayLink: CADisplayLink?
    private let lock = NSLock()
    private var frames: [(buffer: CVPixelBuffer, time: Double)] = []
    private var sourceInterval = 1.0 / 60.0
    private var lastArrival = 0.0
    private var motionTexture: MTLTexture?
    private var motionForTime = -1.0
    private var inputTexture: MTLTexture?
    private var scaledTexture: MTLTexture?
    private var scaler: MTLFXSpatialScaler?
    private var scalerKey = ""
    private var gpuEMA = 0.0
    private var slowStreak = 0
    private var renderedCount = 0
    private var rateWindowStart = 0.0
    private var loggedNoBenefit = false
    private(set) var submittedCount = 0
    private var renderedFrames = 0
    private var firstSubmitAt = 0.0
    var aspect = "16:9"

    override init() {
        super.init()
        metalLayer.backgroundColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        metalLayer.isOpaque = true
        guard let device else { return }
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        queue = device.makeCommandQueue()
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
        buildPipelines(device)
    }

    func apply(_ new: EnhanceConfig) {
        guard new != config else { return }
        config = new
        autoDisabled = false
        gpuEMA = 0; slowStreak = 0; loggedNoBenefit = false
        onLog?("enhance: upscale \(new.upscale), framegen \(new.frameGen) target \(new.target), MV \(new.motionVectors ? "on" : "off"), auto-disable \(new.autoDisableSlow ? "on" : "off")")
        updateDisplayLink()
    }

    func reset() {
        lock.lock(); frames = []; lock.unlock()
        motionForTime = -1
        submittedCount = 0; renderedFrames = 0; firstSubmitAt = 0
    }
    func forceDisable(reason: String) {
        guard !autoDisabled else { return }
        autoDisabled = true
        onLog?("enhance disabled (\(reason)) — plain path")
        updateDisplayLink()
        onAutoDisable?()
    }

    /// A decoded frame arrived (VT callback thread).
    func submit(_ buffer: CVPixelBuffer) {
        let now = CACurrentMediaTime()
        lock.lock()
        if lastArrival > 0 {
            let dt = now - lastArrival
            if dt > 0.004 && dt < 0.25 { sourceInterval = sourceInterval * 0.85 + dt * 0.15 }
        }
        lastArrival = now
        submittedCount += 1
        if firstSubmitAt == 0 { firstSubmitAt = now }
        frames.append((buffer, now))
        if frames.count > 4 { frames.removeFirst(frames.count - 4) }
        lock.unlock()
        if displayLink == nil { DispatchQueue.main.async { [weak self] in self?.updateDisplayLink() } }
    }

    private func updateDisplayLink() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.updateDisplayLink() }; return
        }
        if active {
            if displayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(tick))
                let target = Float(max(30, min(120, config.target)))
                link.preferredFrameRateRange = CAFrameRateRange(
                    minimum: 30, maximum: target, preferred: target)
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
        } else {
            displayLink?.invalidate(); displayLink = nil
        }
    }

    @objc private func tick() {
        // Watchdog: decoded frames arriving but nothing ever
        // rendered (layer/drawables broken) must not stay black.
        if submittedCount > 0, renderedFrames == 0, firstSubmitAt > 0,
           CACurrentMediaTime() - firstSubmitAt > 2.5 {
            forceDisable(reason: "nothing rendered")
            return
        }
        render()
    }

    // MARK: - Render

    private func render() {
        guard active, let device, let queue, let pipeline,
              metalLayer.superlayer != nil,
              metalLayer.drawableSize.width > 0 else { return }
        lock.lock()
        let snapshot = frames
        let interval = sourceInterval
        lock.unlock()
        guard let latest = snapshot.last else { return }
        let now = CACurrentMediaTime()
        let frameGenOn = config.frameGen != "Off"
        let panelMax = Double(UIScreen.main.maximumFramesPerSecond)
        let sourceFps = 1.0 / max(interval, 0.001)
        var prev = latest, cur = latest, alpha: Float = 1
        if frameGenOn && snapshot.count >= 2 {
            if sourceFps >= panelMax - 3 {
                if !loggedNoBenefit {
                    loggedNoBenefit = true
                    onLog?("framegen: source \(Int(sourceFps))fps already at panel \(Int(panelMax))Hz — no frames to add, showing latest")
                }
            } else {
                // Present half a source-frame behind so the next
                // frame exists to interpolate toward.
                let rt = now - interval * 0.5
                if rt >= latest.time {
                    prev = snapshot[snapshot.count - 2]; cur = latest; alpha = 1
                } else if let i = snapshot.lastIndex(where: { $0.time <= rt }),
                          i + 1 < snapshot.count {
                    prev = snapshot[i]; cur = snapshot[i + 1]
                    let span = max(cur.time - prev.time, 0.001)
                    alpha = Float(min(max((rt - prev.time) / span, 0), 1))
                } else {
                    prev = snapshot[0]; cur = snapshot[0]; alpha = 1
                }
            }
        }
        guard let prevY = planeTexture(prev.buffer, 0), let prevUV = planeTexture(prev.buffer, 1),
              let curY = planeTexture(cur.buffer, 0), let curUV = planeTexture(cur.buffer, 1),
              let drawable = metalLayer.nextDrawable(),
              let cb = queue.makeCommandBuffer() else { return }
        let videoW = CVPixelBufferGetWidth(cur.buffer)
        let videoH = CVPixelBufferGetHeight(cur.buffer)
        let drawW = Int(metalLayer.drawableSize.width)
        let drawH = Int(metalLayer.drawableSize.height)
        let mvOn = frameGenOn && (config.motionVectors || config.frameGen.hasPrefix("Optical Flow")) && alpha > 0.01 && alpha < 0.99
            && prev.time != cur.time
        if mvOn { encodeMotion(cb, prevY: prevY, curY: curY, videoW: videoW, videoH: videoH,
                                pairTime: cur.time, device: device) }

        // FSR-style: MetalFX spatial scale, then sharpen quad.
        var scaled: MTLTexture?
        if config.upscale == "FSR-style" || config.upscale == "MetalFX",
           let fx = spatialScaler(device, videoW: videoW, videoH: videoH,
                                  drawW: drawW, drawH: drawH),
           let input = rgbTexture(device, w: videoW, h: videoH, cache: &inputTexture),
           let output = rgbTexture(device, w: drawW, h: drawH, cache: &scaledTexture) {
            encodeQuad(cb, pipeline: pipeline, target: input,
                       prevY: prevY, prevUV: prevUV, curY: curY, curUV: curUV,
                       alpha: alpha, mode: 0, mvOn: mvOn,
                       videoW: videoW, videoH: videoH, drawW: videoW, drawH: videoH,
                       aspectMode: 2 /* stretch into input */)
            fx.colorTexture = input
            fx.outputTexture = output
            fx.inputContentWidth = videoW
            fx.inputContentHeight = videoH
            fx.encode(commandBuffer: cb)
            scaled = output
        }
        let mode: Float = scaled != nil ? 3
            : config.upscale == "Sharp" ? 1
            : (config.upscale == "FSR-style" || config.upscale == "MetalFX") ? 2 : 0
        encodeQuad(cb, pipeline: pipeline, target: drawable.texture,
                   prevY: prevY, prevUV: prevUV, curY: curY, curUV: curUV,
                   alpha: alpha, mode: mode, mvOn: mvOn,
                   videoW: videoW, videoH: videoH, drawW: drawW, drawH: drawH,
                   aspectMode: aspect == "Fill" ? 1 : aspect == "Stretch" ? 2 : 0,
                   scaled: scaled)
        cb.present(drawable)
        cb.addCompletedHandler { [weak self] done in
            guard let self else { return }
            let ms = (done.gpuEndTime - done.gpuStartTime) * 1000
            if ms > 0 { self.gpuEMA = self.gpuEMA == 0 ? ms : self.gpuEMA * 0.9 + ms * 0.1 }
        }
        cb.commit()
        renderedFrames += 1
        trackPerf(now: now, panelMax: panelMax)
    }

    private func trackPerf(now: Double, panelMax: Double) {
        renderedCount += 1
        if rateWindowStart == 0 { rateWindowStart = now }
        guard now - rateWindowStart >= 2 else { return }
        let fps = Double(renderedCount) / (now - rateWindowStart)
        renderedCount = 0; rateWindowStart = now
        guard config.autoDisableSlow, !autoDisabled else { return }
        let want = min(Double(config.target), panelMax)
        let slow = gpuEMA > 12 || (config.frameGen != "Off" && fps < want * 0.65)
        slowStreak = slow ? slowStreak + 1 : 0
        if slowStreak >= 2 {
            autoDisabled = true
            onLog?("enhance auto-disabled (slow: gpu \(String(format: "%.1f", gpuEMA))ms, \(Int(fps))fps) — plain path; change a Video setting to retry")
            updateDisplayLink()
            onAutoDisable?()
        }
    }

    private func planeTexture(_ buffer: CVPixelBuffer, _ plane: Int) -> MTLTexture? {
        guard let cache = textureCache else { return nil }
        let w = CVPixelBufferGetWidthOfPlane(buffer, plane)
        let h = CVPixelBufferGetHeightOfPlane(buffer, plane)
        var cvTex: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, buffer, nil,
            plane == 0 ? .r8Unorm : .rg8Unorm, w, h, plane, &cvTex)
        guard status == kCVReturnSuccess, let cvTex else { return nil }
        return CVMetalTextureGetTexture(cvTex)
    }

    private func rgbTexture(_ device: MTLDevice, w: Int, h: Int,
                            cache: inout MTLTexture?) -> MTLTexture? {
        if let t = cache, t.width == w, t.height == h { return t }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead, .shaderWrite]
        desc.storageMode = .private
        cache = device.makeTexture(descriptor: desc)
        return cache
    }

    private func spatialScaler(_ device: MTLDevice, videoW: Int, videoH: Int,
                               drawW: Int, drawH: Int) -> MTLFXSpatialScaler? {
        let key = "\(videoW)x\(videoH)->\(drawW)x\(drawH)"
        if key == scalerKey { return scaler }
        scalerKey = key; scaler = nil
        guard MTLFXSpatialScalerDescriptor.supportsDevice(device) else {
            onLog?("MetalFX spatial not supported on this GPU — FSR-style shader fallback")
            return nil
        }
        let desc = MTLFXSpatialScalerDescriptor()
        desc.colorTextureFormat = .bgra8Unorm
        desc.outputTextureFormat = .bgra8Unorm
        desc.inputWidth = videoW; desc.inputHeight = videoH
        desc.outputWidth = drawW; desc.outputHeight = drawH
        scaler = desc.makeSpatialScaler(device: device)
        if scaler != nil { onLog?("MetalFX spatial scaler \(key)") }
        return scaler
    }

    private func encodeMotion(_ cb: MTLCommandBuffer, prevY: MTLTexture, curY: MTLTexture,
                              videoW: Int, videoH: Int, pairTime: Double, device: MTLDevice) {
        guard let motionPipeline, motionForTime != pairTime else { return }
        motionForTime = pairTime
        let bw = max(1, videoW / 16), bh = max(1, videoH / 16)
        if motionTexture == nil || motionTexture!.width != bw || motionTexture!.height != bh {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rg16Float, width: bw, height: bh, mipmapped: false)
            desc.usage = [.shaderWrite, .shaderRead]
            desc.storageMode = .private
            motionTexture = device.makeTexture(descriptor: desc)
        }
        guard let motionTexture,
              let enc = cb.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(motionPipeline)
        enc.setTexture(prevY, index: 0)
        enc.setTexture(curY, index: 1)
        enc.setTexture(motionTexture, index: 2)
        var size = SIMD2<Float>(Float(videoW), Float(videoH))
        enc.setBytes(&size, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
        let tg = MTLSize(width: 8, height: 8, depth: 1)
        enc.dispatchThreadgroups(
            MTLSize(width: (bw + 7) / 8, height: (bh + 7) / 8, depth: 1),
            threadsPerThreadgroup: tg)
        enc.endEncoding()
    }

    private func encodeQuad(_ cb: MTLCommandBuffer, pipeline: MTLRenderPipelineState,
                            target: MTLTexture,
                            prevY: MTLTexture, prevUV: MTLTexture,
                            curY: MTLTexture, curUV: MTLTexture,
                            alpha: Float, mode: Float, mvOn: Bool,
                            videoW: Int, videoH: Int, drawW: Int, drawH: Int,
                            aspectMode: Float, scaled: MTLTexture? = nil) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(prevY, index: 0)
        enc.setFragmentTexture(prevUV, index: 1)
        enc.setFragmentTexture(curY, index: 2)
        enc.setFragmentTexture(curUV, index: 3)
        enc.setFragmentTexture(motionTexture, index: 4)
        enc.setFragmentTexture(scaled, index: 5)
        var params = SIMD4<Float>(alpha, mode, mvOn ? 1 : 0, aspectMode)
        var sizes = SIMD4<Float>(Float(videoW), Float(videoH), Float(drawW), Float(drawH))
        enc.setFragmentBytes(&params, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
        enc.setFragmentBytes(&sizes, length: MemoryLayout<SIMD4<Float>>.size, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    private func buildPipelines(_ device: MTLDevice) {
        do {
            let lib = try device.makeLibrary(source: Self.shaderSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: "enh_vertex")
            desc.fragmentFunction = lib.makeFunction(name: "enh_fragment")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
            if let fn = lib.makeFunction(name: "enh_motion") {
                motionPipeline = try device.makeComputePipelineState(function: fn)
            }
        } catch {
            onLog?("enhance shader build failed: \(error)")
        }
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct VOut { float4 pos [[position]]; float2 uv; };
    vertex VOut enh_vertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        VOut o; o.pos = float4(p * 2.0 - 1.0, 0, 1);
        o.uv = float2(p.x, 1.0 - p.y); return o;
    }
    static float3 yuv2rgb(float y, float2 uv) {
        float yy = (y - 16.0/255.0) * 1.164;
        float u = uv.x - 0.5, v = uv.y - 0.5;
        return float3(yy + 1.793 * v,
                      yy - 0.213 * u - 0.533 * v,
                      yy + 2.115 * u);
    }
    // Interpolated color at uv: blend, or MV-warped blend.
    static float3 frameColor(float2 uv, float alpha, bool mvOn,
        texture2d<float> pY, texture2d<float> pUV,
        texture2d<float> cY, texture2d<float> cUV,
        texture2d<float> motion, sampler s) {
        float2 mv = mvOn ? motion.sample(s, uv).rg : float2(0);
        float2 puv = clamp(uv - mv * alpha, 0.001, 0.999);
        float2 cuv = clamp(uv + mv * (1.0 - alpha), 0.001, 0.999);
        float3 pc = yuv2rgb(pY.sample(s, puv).r, pUV.sample(s, puv).rg);
        if (alpha >= 0.999) return yuv2rgb(cY.sample(s, uv).r, cUV.sample(s, uv).rg);
        float3 cc = yuv2rgb(cY.sample(s, cuv).r, cUV.sample(s, cuv).rg);
        return mix(pc, cc, alpha);
    }
    fragment float4 enh_fragment(VOut in [[stage_in]],
        texture2d<float> pY [[texture(0)]], texture2d<float> pUV [[texture(1)]],
        texture2d<float> cY [[texture(2)]], texture2d<float> cUV [[texture(3)]],
        texture2d<float> motion [[texture(4)]], texture2d<float> scaled [[texture(5)]],
        constant float4 &params [[buffer(0)]],
        constant float4 &sizes [[buffer(1)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float alpha = params.x, mode = params.y;
        bool mvOn = params.z > 0.5;
        float aspectMode = params.w;
        float va = sizes.x / sizes.y, da = sizes.z / sizes.w;
        float2 uv = in.uv;
        if (aspectMode < 0.5) {           // fit (black bars)
            if (da > va) uv.x = (uv.x - 0.5) / (va / da) + 0.5;
            else uv.y = (uv.y - 0.5) / (da / va) + 0.5;
            if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0)
                return float4(0, 0, 0, 1);
        } else if (aspectMode < 1.5) {    // fill (crop)
            if (da > va) uv.y = (uv.y - 0.5) * (va / da) + 0.5;
            else uv.x = (uv.x - 0.5) * (da / va) + 0.5;
        }
        float2 texel = 1.0 / sizes.xy;
        float3 c;
        if (mode > 2.5) {
            // MetalFX-scaled image + RCAS-style sharpen
            float2 st = 1.0 / sizes.zw;
            c = scaled.sample(s, uv).rgb;
            float3 n = scaled.sample(s, uv + float2(0, -st.y)).rgb;
            float3 so = scaled.sample(s, uv + float2(0, st.y)).rgb;
            float3 w = scaled.sample(s, uv + float2(-st.x, 0)).rgb;
            float3 e = scaled.sample(s, uv + float2(st.x, 0)).rgb;
            c = clamp(c + (c * 4.0 - n - so - w - e) * 0.22, 0.0, 1.0);
        } else if (mode > 0.5) {
            // CAS-style adaptive sharpen (mode 1 Sharp, 2 FSR-style fallback)
            float3 c0 = frameColor(uv, alpha, mvOn, pY, pUV, cY, cUV, motion, s);
            float3 a = frameColor(uv + float2(-texel.x, -texel.y), alpha, mvOn, pY, pUV, cY, cUV, motion, s);
            float3 b = frameColor(uv + float2(0, -texel.y), alpha, mvOn, pY, pUV, cY, cUV, motion, s);
            float3 d = frameColor(uv + float2(texel.x, -texel.y), alpha, mvOn, pY, pUV, cY, cUV, motion, s);
            float3 e = frameColor(uv + float2(-texel.x, 0), alpha, mvOn, pY, pUV, cY, cUV, motion, s);
            float3 f = frameColor(uv + float2(texel.x, 0), alpha, mvOn, pY, pUV, cY, cUV, motion, s);
            float3 g = frameColor(uv + float2(-texel.x, texel.y), alpha, mvOn, pY, pUV, cY, cUV, motion, s);
            float3 h = frameColor(uv + float2(0, texel.y), alpha, mvOn, pY, pUV, cY, cUV, motion, s);
            float3 i = frameColor(uv + float2(texel.x, texel.y), alpha, mvOn, pY, pUV, cY, cUV, motion, s);
            float3 mn = min(min(min(a,b),min(d,e)),min(min(f,g),min(h,i)));
            float3 mx = max(max(max(a,b),max(d,e)),max(max(f,g),max(h,i)));
            mn = min(mn, c0); mx = max(mx, c0);
            float3 amp = sqrt(clamp(min(mn, 1.0 - mx) / max(mx, 0.0001), 0.0, 1.0));
            float strength = mode > 1.5 ? 0.55 : 0.75;   // Sharp hits harder
            float3 wgt = -amp * (strength / 8.0) * 4.0;
            float3 sum = (a+b+d+e+f+g+h+i) * wgt + c0;
            c = clamp(sum / (1.0 + 8.0 * wgt), 0.0, 1.0);
        } else {
            c = frameColor(uv, alpha, mvOn, pY, pUV, cY, cUV, motion, s);
        }
        return float4(clamp(c, 0.0, 1.0), 1.0);
    }
    // Block matching: one thread per 16x16 block, search +-16px.
    kernel void enh_motion(texture2d<float, access::sample> prevY [[texture(0)]],
                           texture2d<float, access::sample> curY [[texture(1)]],
                           texture2d<float, access::write> motion [[texture(2)]],
                           constant float2 &size [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= motion.get_width() || gid.y >= motion.get_height()) return;
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 center = (float2(gid) * 16.0 + 8.0) / size;
        float2 texel = 1.0 / size;
        float best = 1e9; float2 bestD = float2(0);
        for (int dy = -16; dy <= 16; dy += 2) {
            for (int dx = -16; dx <= 16; dx += 2) {
                float sad = 0;
                for (int sy = -6; sy <= 6; sy += 4) {
                    for (int sx = -6; sx <= 6; sx += 4) {
                        float2 off = float2(sx, sy) * texel;
                        float c = curY.sample(s, center + off).r;
                        float p = prevY.sample(s, center + off + float2(dx, dy) * texel).r;
                        sad += abs(c - p);
                    }
                }
                sad += float(abs(dx) + abs(dy)) * 0.0004;  // prefer small motion
                if (sad < best) { best = sad; bestD = float2(dx, dy); }
            }
        }
        // mv = prev->cur displacement in UV units
        motion.write(float4(-bestD / size, 0, 0), gid);
    }
    """
}
