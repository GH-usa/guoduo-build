import Foundation
import AVFoundation
import QuartzCore

// 采样 AVPlayerItemVideoOutput 的当前帧，用来判断画面层是不是真的还在出新帧
// （isReadyForDisplay 在 iOS 17 上有声无画时仍是 true，只有 output.hasNewPixelBuffer 能分出来）
final class HGVideoOutputTap: NSObject {
    static let shared = HGVideoOutputTap()

    /// 画面层真正解出画面时回调（参数 = 该层挂的集 vid）。
    /// 遮罩判断用的「显示就绪」以它为准：画面已经能看见了，就不该再被模糊封面盖住。
    nonisolated(unsafe) static var onFrameShown: ((String) -> Void)?

    func frameShown(_ vid: String) { Self.onFrameShown?(vid) }

    /// 记一次「这个 vid 真采到帧」
    func markTapped(_ vid: String) {
        guard !vid.isEmpty else { return }
        lock.lock(); tappedVids.insert(vid); lock.unlock()
    }

    /// 该 vid 是否采到过帧（给 reportReady 的兜底依据）
    func everTapped(_ vid: String) -> Bool {
        guard !vid.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        return tappedVids.contains(vid)
    }

    private final class Box {
        let output: AVPlayerItemVideoOutput
        weak var item: AVPlayerItem?
        init(output: AVPlayerItemVideoOutput, item: AVPlayerItem) {
            self.output = output
            self.item = item
        }
    }

    private var boxes: [ObjectIdentifier: Box] = [:]
    private let lock = NSLock()
    private var lastSeen: [ObjectIdentifier: Double] = [:]
    /// 某个 vid 有没有真采到过帧 —— 不依赖 AVPlayerLayer.isReadyForDisplay
    private var tappedVids: Set<String> = []

    private var srcCache: [ObjectIdentifier: String] = [:]

    /// 诊断：片源色度格式 / 帧率 / 视频轨道信息（只读缓存，不额外起请求）
    func sourceInfo(_ item: AVPlayerItem) -> String {
        let key = ObjectIdentifier(item)
        lock.lock(); let cached = srcCache[key]; lock.unlock()
        if let cached { return cached }
        let v = Self.probe(item)
        lock.lock(); srcCache[key] = v; lock.unlock()
        return v
    }

    private static func probe(_ item: AVPlayerItem) -> String {
        guard let track = item.tracks.first(where: { $0.assetTrack?.mediaType == .video })?.assetTrack else {
            let n = item.tracks.count
            return n > 0 ? "轨道无video" : "无轨道"
        }
        var p: [String] = []
        let fr = track.nominalFrameRate
        if fr > 0 { p.append(String(format: "%.0ffps", fr)) }
        p.append("4:\(track.naturalTimeScale)")
        let fd = track.formatDescriptions as? [CMFormatDescription] ?? []
        if let f = fd.first, let sub = CMFormatDescriptionGetMediaSubType(f) as? FourCharCode {
            let b = [24, 16, 8, 0].map { UInt8((sub >> UInt32($0)) & 0xff) }
            p.append(String(bytes: b.filter { $0 != 0 }, encoding: .ascii) ?? "?")
            if let ext = CMFormatDescriptionGetExtensions(f) as? [String: Any] {
                for k in ["ColorPrimaries", "TransferFunction", "YCbCrMatrix"] {
                    if let v = ext[k] as? String { p.append(Self.shortCodec(v)) }
                }
            }
        }
        return p.joined(separator: " ")
    }

    static func shortCodec(_ v: String) -> String {
        if v.contains("709") { return "709" }
        if v.contains("2020") { return "2020" }
        if v.contains("601") { return "601" }
        if v.contains("SMPTE_240") { return "240M" }
        if v.contains("sRGB") { return "sRGB" }
        return v.count > 6 ? String(v.prefix(6)) : v
    }

    private override init() { super.init() }

    @discardableResult
    func attach(_ item: AVPlayerItem) -> AVPlayerItemVideoOutput {
        lock.lock()
        let cached = boxes[ObjectIdentifier(item)]?.output
        lock.unlock()
        if let cached { return cached }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ])
        item.add(output)
        lock.lock()
        boxes[ObjectIdentifier(item)] = Box(output: output, item: item)
        lock.unlock()
        return output
    }

    func existing(_ item: AVPlayerItem) -> AVPlayerItemVideoOutput? {
        lock.lock(); defer { lock.unlock() }
        return boxes[ObjectIdentifier(item)]?.output
    }

    /// 这个 item 身上到底挂没挂 output（区分「没挂上」和「挂了但没帧」）
    func isAttached(_ item: AVPlayerItem) -> Bool { existing(item) != nil }

    /// 最近一次采样到的帧时间（诊断用：区分「一次没采到」和「采到了但停住」）
    func lastSample(of item: AVPlayerItem) -> Double? {
        lock.lock(); defer { lock.unlock() }
        return lastSeen[ObjectIdentifier(item)]
    }

    /// 这一帧的显示时间；没新帧返回 nil
    ///
    /// 之前用 item.currentTime() 问 hasNewPixelBuffer —— 那个时间是播放进度，
    /// 一路往前走，几乎永远问不到「此刻有帧」，于是 tapSamples 恒为 0，
    /// 诊断里打出「层无新帧 / 无output」其实是我们自己问错了地方。
    /// 正确做法：用 hostTime 让 output 自己算「按当前时钟该显示哪一帧的时间戳」。
    func sampleTime(of item: AVPlayerItem) -> Double? {
        guard let output = existing(item) else { return nil }
        lock.lock(); defer { lock.unlock() }
        var ts = CMTime.invalid
        let st = output.itemTime(forHostTime: CACurrentMediaTime())
        if st.isValid, st.isNumeric {
            // 用 output 自己算出的时间戳去探测有没有新帧
            if output.hasNewPixelBuffer(forItemTime: st) { ts = st }
        }
        if !ts.isValid {
            // 兜底：退回播放进度探测，但只认「这次确认真拿到了」
            let cur = item.currentTime()
            if output.hasNewPixelBuffer(forItemTime: cur) { ts = cur }
        }
        guard ts.isValid, ts.isNumeric else { return nil }
        let t = ts.seconds
        let key = ObjectIdentifier(item)
        let prev = lastSeen[key]
        lastSeen[key] = t
        if let prev, abs(prev - t) < 0.0001 { return nil }
        return t
    }
}

extension AVPlayerItem {
    /// 这个 item 有没有被采到过帧（纯查询，不消费帧）
    var hasEverOutputFrame: Bool { HGVideoOutputTap.shared.lastSample(of: self) != nil }

    var videoOutputSample: CMTime? {
        guard let t = HGVideoOutputTap.shared.sampleTime(of: self), t.isFinite else { return nil }
        return CMTime(seconds: t, preferredTimescale: 600)
    }
}
