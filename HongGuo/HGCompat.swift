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

// Xcode 27 / 新 Swift 才支持把 async 闭包交给 Result(catching:)，
// 这里给出等价包装，保证 Xcode 26 能编。
func HGCatch<T>(_ body: @escaping @Sendable () async throws -> T) async -> Result<T, Error> {
    do {
        return .success(try await body())
    } catch {
        return .failure(error)
    }
}
