import Foundation
import AVFoundation

// 采样 AVPlayerItemVideoOutput 的当前帧，用来判断画面层是不是真的还在出新帧
// （isReadyForDisplay 在 iOS 17 上有声无画时仍是 true，只有 output.hasNewPixelBuffer 能分出来）
final class HGVideoOutputTap: NSObject {
    static let shared = HGVideoOutputTap()

    /// 画面层真正解出画面时回调（参数 = 该层挂的集 vid）。
    /// 遮罩判断用的「显示就绪」以它为准：画面已经能看见了，就不该再被模糊封面盖住。
    nonisolated(unsafe) static var onFrameShown: ((String) -> Void)?

    func frameShown(_ vid: String) { Self.onFrameShown?(vid) }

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

    /// 这一帧的显示时间；没新帧返回 nil
    func sampleTime(of item: AVPlayerItem) -> Double? {
        guard let output = existing(item), output.hasNewPixelBuffer(forItemTime: item.currentTime()) else { return nil }
        let t = item.currentTime().seconds
        let key = ObjectIdentifier(item)
        lock.lock()
        let prev = lastSeen[key]
        lastSeen[key] = t
        lock.unlock()
        if let prev, abs(prev - t) < 0.0001 { return nil }
        return t
    }
}

extension AVPlayerItem {
    var videoOutputSample: CMTime? {
        guard let t = HGVideoOutputTap.shared.sampleTime(of: self), t.isFinite else { return nil }
        return CMTime(seconds: t, preferredTimescale: 600)
    }
}
