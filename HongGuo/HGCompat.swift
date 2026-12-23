import SwiftUI
import UIKit

// iOS 17 回退：iOS 18 的 onGeometryChange / onScrollGeometryChange / onScrollPhaseChange
// 用 GeometryReader + UIScrollView KVO 实现等价能力。

struct HGHeightReader: ViewModifier {
    let onChange: (CGFloat) -> Void

    func body(content: Content) -> some View {
        content.background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        let h = geo.size.height
                        DispatchQueue.main.async { onChange(h) }
                    }
                    .onChange(of: geo.size.height) { _, h in
                        DispatchQueue.main.async { onChange(h) }
                    }
            }
        )
    }
}

extension View {
    func hgOnHeightChange(_ handler: @escaping (CGFloat) -> Void) -> some View {
        modifier(HGHeightReader(onChange: handler))
    }
}

final class HGScrollProbeView: UIView {
    weak var coordinator: HGScrollObserverView.Coordinator?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.coordinator?.attach(from: self)
        }
    }

    func attachIfNeeded() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.coordinator?.attach(from: self)
        }
    }
}

struct HGScrollObserverView: UIViewRepresentable {
    var onOffset: ((CGFloat) -> Void)?
    var onMoving: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> HGScrollProbeView {
        let v = HGScrollProbeView()
        v.coordinator = context.coordinator
        context.coordinator.probe = v
        return v
    }

    func updateUIView(_ uiView: HGScrollProbeView, context: Context) {
        context.coordinator.onOffset = onOffset
        context.coordinator.onMoving = onMoving
        context.coordinator.attach(from: uiView)
    }

    final class Coordinator {
        var onOffset: ((CGFloat) -> Void)?
        var onMoving: ((Bool) -> Void)?
        weak var probe: HGScrollProbeView?
        weak var scrollView: UIScrollView?
        private var observations: [NSKeyValueObservation] = []
        private var idleWork: DispatchWorkItem?

        func attach(from view: UIView) {
            var ancestor = view.superview
            while let cur = ancestor {
                if let sv = cur as? UIScrollView {
                    bind(sv)
                    return
                }
                ancestor = cur.superview
            }
        }

        private func bind(_ sv: UIScrollView) {
            guard scrollView !== sv else { return }
            observations.forEach { $0.invalidate() }
            observations.removeAll()
            scrollView = sv
            observations.append(sv.observe(\.contentOffset, options: [.initial, .new]) { [weak self] sv, _ in
                guard let self else { return }
                let y = sv.contentOffset.y + sv.adjustedContentInset.top
                DispatchQueue.main.async {
                    self.onOffset?(y)
                }
                self.markMoving()
            })
        }

        private func markMoving() {
            idleWork?.cancel()
            DispatchQueue.main.async { self.onMoving?(true) }
            scheduleIdleCheck()
        }

        private func scheduleIdleCheck() {
            let work = DispatchWorkItem { [weak self] in
                guard let self, let sv = self.scrollView else { return }
                if sv.isDragging || sv.isDecelerating || sv.isTracking {
                    self.scheduleIdleCheck()
                    return
                }
                self.onMoving?(false)
            }
            idleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        }
    }
}

extension View {
    func hgObserveScroll(onOffset: ((CGFloat) -> Void)? = nil, onMoving: ((Bool) -> Void)? = nil) -> some View {
        background(HGScrollObserverView(onOffset: onOffset, onMoving: onMoving).frame(width: 0, height: 0))
    }
}

/// 分页 ScrollView 的「当前第几页」观察器。
/// iOS 17 的 .scrollPosition(id:) 在向下滑一段再滑回旧页时不会更新绑定，
/// 推荐页就会停在新的那一页：旧页只剩封面、没有 chrome，声音却还在放。
/// 这里直接盯 UIScrollView 的 contentOffset，停稳后按页高算索引，连读两次一致才上报。
struct HGPageIndexObserver: UIViewRepresentable {
    var pageHeight: CGFloat
    var pageCount: Int
    var onPage: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> HGPageIndexProbeView {
        let v = HGPageIndexProbeView()
        v.coordinator = context.coordinator
        context.coordinator.probe = v
        return v
    }

    func updateUIView(_ uiView: HGPageIndexProbeView, context: Context) {
        context.coordinator.pageHeight = pageHeight
        context.coordinator.pageCount = pageCount
        context.coordinator.onPage = onPage
        context.coordinator.attach(from: uiView)
    }

    final class Coordinator {
        var pageHeight: CGFloat = 1
        var pageCount = 0
        var onPage: ((Int) -> Void)?
        weak var probe: HGPageIndexProbeView?
        weak var scrollView: UIScrollView?
        private var observations: [NSKeyValueObservation] = []
        private var checkWork: DispatchWorkItem?
        private var candidate = -1
        private var committed = -1

        func attach(from view: UIView) {
            var ancestor = view.superview
            while let cur = ancestor {
                if let sv = cur as? UIScrollView {
                    if sv !== scrollView { bind(sv) } else { scheduleCheck() }
                    return
                }
                ancestor = cur.superview
            }
        }

        private func bind(_ sv: UIScrollView) {
            observations.forEach { $0.invalidate() }
            observations.removeAll()
            scrollView = sv
            // 只 KVO contentOffset（明确支持）；isDragging/isDecelerating 不是 KVO 属性
            observations.append(sv.observe(\.contentOffset, options: [.initial, .new]) { [weak self] _, _ in
                self?.retries = 0
                self?.scheduleCheck()
            })
            retries = 0
            scheduleCheck()
        }

        private var retries = 0

        private func scheduleCheck(delay: Double = 0.16) {
            checkWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.check() }
            checkWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }

        private func check() {
            guard let sv = scrollView, pageHeight > 2, pageCount > 0 else { return }
            if sv.isDragging || sv.isDecelerating || sv.isTracking {
                // 还在滑：滑停之前重试，避免最后一帧刚好落在减速动画里
                if retries < 40 {
                    retries += 1
                    scheduleCheck(delay: 0.12)
                }
                return
            }
            retries = 0
            let y = sv.contentOffset.y + sv.adjustedContentInset.top
            let idx = min(max(Int((y / pageHeight).rounded()), 0), pageCount - 1)
            if idx == committed { candidate = idx; return }
            // 连读两次一致才提交：程序化滚动动画的中间帧不会把页面带偏
            if idx == candidate {
                committed = idx
                onPage?(idx)
            } else {
                candidate = idx
                scheduleCheck(delay: 0.12)
            }
        }
    }
}

final class HGPageIndexProbeView: UIView {
    weak var coordinator: HGPageIndexObserver.Coordinator?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.coordinator?.attach(from: self)
        }
    }
}

// Xcode 27 / 新 Swift 才支持把 async 闭包交给 Result(catching:)，
// 这里给出等价包装，保证 Xcode 26 能编。
func HGCatch<T>(_ body: @escaping @Sendable () async throws -> T) async -> Result<T, Error> {
    do {
        return .success(try await body())
    } catch {
        return .failure(error)
    }
}

/// 翻页认页：直接读宿主 UIScrollView 的 contentOffset 算页号。
/// 不依赖 scrollPosition 的回调，也不依赖 SwiftUI 的拖动手势（页里的手势视图会把它吞掉）。
struct HGPageOffsetProbe: UIViewRepresentable {
    var pageHeight: CGFloat
    var pageCount: Int
    var onPage: (Int) -> Void

    func makeUIView(context: Context) -> ProbeView { ProbeView() }

    func updateUIView(_ v: ProbeView, context: Context) {
        v.pageHeight = pageHeight
        v.pageCount = pageCount
        v.onPage = onPage
        v.bindSoon()
    }

    final class ProbeView: UIView {
        var pageHeight: CGFloat = 1
        var pageCount = 0
        var onPage: ((Int) -> Void)?
        private weak var scroll: UIScrollView?
        private var observation: NSKeyValueObservation?
        private var settleWork: DispatchWorkItem?
        private var last = -1
        /// 上一拍读到的位置：连续两拍不动才算停稳，程序动画/回弹途中不认页
        private var lastY: CGFloat = .nan

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                observation = nil
                settleWork?.cancel()
                settleWork = nil
                scroll = nil
                last = -1
                lastY = .nan
                return
            }
            DispatchQueue.main.async { [weak self] in self?.bindSoon() }
        }

        func bindSoon(retries: Int = 24) {
            guard window != nil, retries > 0 else { return }
            if let sv = enclosingScroll() {
                if scroll !== sv {
                    scroll = sv
                    last = -1
                    lastY = .nan
                    observation = sv.observe(\.contentOffset, options: [.initial, .new]) { [weak self] _, _ in
                        DispatchQueue.main.async { self?.evaluate() }
                    }
                }
                evaluate()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    self?.bindSoon(retries: retries - 1)
                }
            }
        }

        private func enclosingScroll() -> UIScrollView? {
            var v: UIView? = superview
            while let cur = v {
                if let sv = cur as? UIScrollView { return sv }
                v = cur.superview
            }
            return nil
        }

        private func scheduleSettle() {
            let w = DispatchWorkItem { [weak self] in self?.evaluate() }
            settleWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
        }

        private func evaluate() {
            guard let sv = scroll, pageHeight > 1, pageCount > 0 else { return }
            // 还在拖/还在惯性滑：等停稳再认，否则飞页途中会把经过的每一页都当成落页
            if sv.isDragging || sv.isDecelerating {
                settleWork?.cancel()
                scheduleSettle()
                return
            }
            let y = sv.contentOffset.y + sv.adjustedContentInset.top
            // 连续两拍位置不动才算停稳：程序化动画、回弹过程中不认页
            if lastY.isNaN || abs(y - lastY) > 0.5 {
                lastY = y
                settleWork?.cancel()
                scheduleSettle()
                return
            }
            lastY = y
            let frac = y / pageHeight
            let idx = Int(frac.rounded())
            // 页已经基本停稳（92% 以上）才认，避免过渡中来回跳
            guard abs(frac - CGFloat(idx)) <= 0.08 else { return }
            let clamped = min(max(idx, 0), pageCount - 1)
            guard clamped != last else { return }
            last = clamped
            let cb = onPage
            DispatchQueue.main.async { cb?(clamped) }
        }
    }
}
