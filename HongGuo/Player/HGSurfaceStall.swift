import Foundation

// 2.0 修：iOS 17 上「音频在走、画面一直是黑帧」
//
// 事件流：
//   HGPlayerLayerView 每 0.5s 看视频层拿到的那一帧有没有换（见 HGPlayerScreen.swift staleTick）
//   → 音频跑在前面 2 秒以上仍拿不到新帧，连续 3 秒 → 先 seek 回去逼重解一帧（rearmNow）
//   → 连做 2 次还卡 → 发 .hgSurfaceStalled，由 HGEpisodePlayer 客户端整条 item 重装
//   → item.status == .failed 也发同一个通知，带 reason
extension Notification.Name {
    static let hgSurfaceStalled = Notification.Name("hg.surface.stalled")
}

/// HGTrace：只在 DEBUG 或用户开了诊断开关时打日志
enum HGTrace {
    static func log(_ s: String) {
        #if DEBUG
        print("[hg] \(s)")
        #else
        _ = s
        #endif
    }
}
