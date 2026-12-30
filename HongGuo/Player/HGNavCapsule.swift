import SwiftUI
import UIKit

// 播放页菜单：照 DouDuo 概念模式的「下胶囊」搬过来——
// 右下（或左下）一根竖玻璃胶囊，按住滑动有放大镜，「更多」就地弹出漫画对话框面板；
// 胶囊颜色、靠左 / 靠右在设置里改。点赞 / 评论 / 收藏放到底部一排（TikTok 摆法）。

/// 胶囊两套设置：推荐/真人剧/漫剧那套用 hg.nav.*，整剧播放页那颗单独用 hg.navp.*
final class HGNavStyleBox: @unchecked Sendable {
    static let shared = HGNavStyleBox()
    var player = false
}

enum HGNavMetrics {
    static var prefix: String { HGNavStyleBox.shared.player ? "hg.navp." : "hg.nav." }
    /// 整剧播放页那颗的前缀（设置页写死用）
    static let playerPrefix = "hg.navp."
    /// 设置：显示 / 隐藏右下角胶囊
    static var enabledKey: String { prefix + "enabled.v1" }
    /// 设置：胶囊大小（0.7 ~ 1.5，1 = 默认）
    static var scaleKey: String { prefix + "scale.v1" }
    /// 设置：胶囊厚度（高度）系数 0.7 ~ 1.5
    static var heightKey: String { prefix + "height.v1" }
    /// 设置：胶囊每格宽度系数 0.7 ~ 1.8
    static var widthKey: String { prefix + "width.v1" }
    /// 设置：背景不透明度（0 = 全透明，1 = 原样）
    static var bgOpacityKey: String { prefix + "bgOpacity.v1" }
    /// 拖动后的位置（相对屏幕宽高的比例，没拖动过 = -1）
    static var posXKey: String { prefix + "posX.v1" }
    static var posYKey: String { prefix + "posY.v1" }
    /// 设置：固定胶囊位置（打开后长按不再拖动）
    static var pinnedKey: String { prefix + "pinned.v1" }
    /// 正在「点一下放置胶囊」模式
    static var pickingKey: String { prefix + "picking.v1" }

    /// 用户调的大小
    static var scale: CGFloat {
        let v = UserDefaults.standard.double(forKey: scaleKey)
        let s = (v < 0.5 || v > 1.6) ? 1 : v
        return CGFloat(min(1.5, max(0.7, s)))
    }
    /// 用户调的背景不透明度
    static var bgOpacity: Double {
        guard let v = UserDefaults.standard.object(forKey: bgOpacityKey) as? Double else { return 1 }
        return min(1, max(0, v))
    }

    /// 横版胶囊的厚度（高度）
    /// 胶囊中心点（与 HGNavPlaced 的落点公式一致，拖动换算也走这里）
    static func center(posX: Double, posY: Double, size: CGSize,
                       safeBottom: CGFloat, capsuleWidth: CGFloat) -> CGPoint {
        let halfH = width / 2
        let halfW = capsuleWidth / 2
        // 画布（分页容器 + 忽略安全区）会比真实窗口高一截，胶囊按画布算就会沉到屏幕底外。
        // 落点一律按窗口实测高度定位：贴窗口物理边、离底 = 安全区 + 10，任何模式下都不会溢出屏幕。
        let winH = HGNavPlacement.windowHeight
        let canvasH = winH > 1 ? winH : size.height
        let defX = size.width / 2
        let defY = canvasH - safeBottom - 10 - halfH
        let x = posX >= 0 ? posX * size.width : defX
        // 底边最多落在「安全区 + 8」之上：胶囊不能压进 Home 条，否则铺满时看着像溢出了屏幕
        let bottomY = canvasH - HGNavPlacement.bottomGap - halfH
        let y = posY >= 0 ? min(posY * canvasH, bottomY) : defY
        let cx = min(max(x, halfW + 4), max(halfW + 4, size.width - halfW - 4))
        let cy = min(max(y, halfH + 6), max(halfH + 6, bottomY))
        return CGPoint(x: cx, y: cy)
    }

    static var width: CGFloat { (50 * scale * heightScale).rounded() }
    /// 用户调的厚度系数（1 = 50pt）
    static var heightScale: CGFloat {
        guard let v = UserDefaults.standard.object(forKey: heightKey) as? Double else { return 1 }
        return CGFloat(min(1.5, max(0.7, v)))
    }
    /// 用户调的每格宽度系数（1 = 36pt）
    static var widthScale: CGFloat {
        guard let v = UserDefaults.standard.object(forKey: widthKey) as? Double else { return 1 }
        return CGFloat(min(1.8, max(0.7, v)))
    }
    static let edge: CGFloat = 6
    /// 横版胶囊里每一格的宽度
    static var itemHeight: CGFloat { (36 * scale * widthScale).rounded() }
    static var padding: CGFloat { 4 * scale }
    static var moreTile: CGFloat { 70 * scale }
    static var glyphSize: CGFloat {
        min((19 * scale * heightScale).rounded(), max(11, itemHeight - 10))
    }
    // MARK: 更多面板（尺寸全部算出来，不做运行时测量）
    static let panelPad: CGFloat = 14
    static let panelHeaderH: CGFloat = 22
    static let panelGap: CGFloat = 10
    static let panelRowGap: CGFloat = 8
    static let panelColGap: CGFloat = 6
    static let panelLabelH: CGFloat = 13
    /// 一格的高度：图标底 + 间距 + 一行字
    static var panelTileH: CGFloat { (44 * scale).rounded() + 6 + panelLabelH }
    static var panelW: CGFloat { moreTile * 3 + panelColGap * 2 + panelPad * 2 }
    /// 面板总高（含气泡尖角）
    static func panelHeight(rows: Int) -> CGFloat {
        let r = CGFloat(max(1, rows))
        return panelPad * 2 + bubbleTail + panelHeaderH + panelGap
            + r * panelTileH + (r - 1) * panelRowGap
    }
    static var bubbleTail: CGFloat { 12 * scale }
    static var bubbleTailBottom: CGFloat { 34 * scale }
    /// 黑色档的玻璃着色浓度（DouDuo DYConceptMetrics.navTint）
    static let blackTint: Double = 0.45
    /// 设置「菜单栏位置」：胶囊靠左
    static let leftKey = "hg.player.capsuleLeft.v1"
    /// 横版胶囊整条宽度：格子宽 × 数量 + 两端 padding
    static func width(items: Int) -> CGFloat { itemHeight * CGFloat(items) + padding * 2 }
    /// 旧接口（竖版时是整条高度），横版后就是厚度
    static func height(items: Int) -> CGFloat { width }
}

// MARK: - 胶囊颜色（DouDuo DYNavTint）

enum DYNavTint: String, CaseIterable, Identifiable {
    case black, clear, rainbow, white, gray, red, orange, yellow, green, mint, blue, indigo, purple, pink, custom
    var id: String { rawValue }

    static let key = "hg.player.navTint.v1"
    static let customKey = "hg.player.navTintCustom.v1"
    static let defaultCustom = "#3A7BFF"

    var title: String {
        switch self {
        case .black: "黑色"
        case .clear: "透明"
        case .rainbow: "彩虹"
        case .white: "白色"
        case .gray: "灰色"
        case .red: "红色"
        case .orange: "橙色"
        case .yellow: "黄色"
        case .green: "绿色"
        case .mint: "薄荷"
        case .blue: "蓝色"
        case .indigo: "靛蓝"
        case .purple: "紫色"
        case .pink: "粉色"
        case .custom: "自定义"
        }
    }

    func solid(custom: String) -> Color? {
        switch self {
        case .black: Color.black
        case .clear, .rainbow: nil
        case .white: Color(uiColor: .white)
        case .gray: Color(uiColor: .systemGray)
        case .red: Color(uiColor: .systemRed)
        case .orange: Color(uiColor: .systemOrange)
        case .yellow: Color(uiColor: .systemYellow)
        case .green: Color(uiColor: .systemGreen)
        case .mint: Color(uiColor: .systemMint)
        case .blue: Color(uiColor: .systemBlue)
        case .indigo: Color(uiColor: .systemIndigo)
        case .purple: Color(uiColor: .systemPurple)
        case .pink: Color(uiColor: .systemPink)
        case .custom: Self.color(hex: custom) ?? Color(uiColor: .systemBlue)
        }
    }

    var tintOpacity: Double {
        switch self {
        case .black: HGNavMetrics.blackTint
        case .white: 0.7
        default: 0.6
        }
    }

    static let rainbowColors: [Color] = [
        Color(uiColor: .systemRed), Color(uiColor: .systemOrange), Color(uiColor: .systemYellow),
        Color(uiColor: .systemGreen), Color(uiColor: .systemBlue), Color(uiColor: .systemPurple),
    ]

    func prefersDarkGlyph(custom: String) -> Bool {
        switch self {
        case .white, .yellow: return true
        case .custom:
            guard let c = Self.rgb(hex: custom) else { return false }
            return 0.299 * c.r + 0.587 * c.g + 0.114 * c.b > 0.7
        default: return false
        }
    }

    func needsOutline(custom: String) -> Bool {
        switch self {
        case .black: return true
        case .custom:
            guard let c = Self.rgb(hex: custom) else { return false }
            return 0.299 * c.r + 0.587 * c.g + 0.114 * c.b < 0.25
        default: return false
        }
    }

    static func rgb(hex: String) -> (r: Double, g: Double, b: Double)? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    static func color(hex: String) -> Color? {
        rgb(hex: hex).map { Color(uiColor: UIColor(red: $0.r, green: $0.g, blue: $0.b, alpha: 1)) }
    }

    static func hex(_ color: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        func c(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
    }
}

/// 胶囊玻璃底：按设置着色
struct DYNavTintGlass: ViewModifier {
    @AppStorage(DYNavTint.key) private var raw = DYNavTint.black.rawValue
    @AppStorage(DYNavTint.customKey) private var custom = DYNavTint.defaultCustom
    @AppStorage(HGNavMetrics.bgOpacityKey) private var bgOpacity = 1.0

    func body(content: Content) -> some View {
        let t = DYNavTint(rawValue: raw) ?? .black
        let bg = min(1, max(0, bgOpacity))
        switch t {
        case .clear:
            content.hgTintedGlass(nil, in: Capsule(), alpha: bg)
        case .rainbow:
            content
                .background(LinearGradient(colors: DYNavTint.rainbowColors, startPoint: .top, endPoint: .bottom)
                    .opacity(0.55 * bg), in: Capsule())
                .hgTintedGlass(nil, in: Capsule(), alpha: bg)
        default:
            let outline = t.needsOutline(custom: custom)
            content
                .hgTintedGlass((t.solid(custom: custom) ?? .black).opacity(t.tintOpacity), in: Capsule(), alpha: bg)
                .overlay { if outline && bg > 0.02 { Capsule().strokeBorder(Color.white.opacity(0.22 * bg), lineWidth: 0.75) } }
                .shadow(color: Color.white.opacity(outline ? 0.12 * bg : 0), radius: 6)
        }
    }
}

extension View {
    /// 着色玻璃：iOS 26 液态玻璃；老系统退到材质 + 颜色。alpha = 背景不透明度（0 就完全不画底）
    @ViewBuilder func hgTintedGlass<S: Shape>(_ tint: Color?, in shape: S, alpha: Double = 1) -> some View {
        if alpha <= 0.01 {
            self
        } else if #available(iOS 26.0, *), alpha >= 0.995 {
            if let tint { self.glassEffect(.regular.tint(tint), in: shape) } else { self.glassEffect(.regular, in: shape) }
        } else {
            self.background {
                shape.fill(.ultraThinMaterial)
                    .overlay(shape.fill(tint ?? .clear))
                    .opacity(alpha)
            }
        }
    }
}

/// 设置 → 菜单胶囊颜色（DouDuo DYNavTintScreen）
struct DYNavTintScreen: View {
    @AppStorage(DYNavTint.key) private var raw = DYNavTint.black.rawValue
    @AppStorage(DYNavTint.customKey) private var custom = DYNavTint.defaultCustom
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 5)

    var body: some View {
        List {
            Section {
                HStack { Spacer(); preview; Spacer() }
                    .listRowBackground(Color.clear)
            }
            Section {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(DYNavTint.allCases.filter { $0 != .custom }) { t in swatch(t) }
                }
                .padding(.vertical, 8)
            } header: { Text("颜色") }
            .listRowBackground(HGTheme.groupedRow)
            Section {
                ColorPicker(selection: Binding(
                    get: { DYNavTint.color(hex: custom) ?? Color(uiColor: .systemBlue) },
                    set: { custom = DYNavTint.hex($0); raw = DYNavTint.custom.rawValue }),
                            supportsOpacity: false) {
                    HStack(spacing: 10) {
                        Text("自定义颜色")
                        if raw == DYNavTint.custom.rawValue {
                            Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(.tint)
                        }
                    }
                }
                .accessibilityIdentifier("hg.settings.navTint.custom")
            } footer: {
                Text("浅色底（白、黄、浅色自定义）时图标自动换成深色。")
            }
            .listRowBackground(HGTheme.groupedRow)
        }
        .scrollContentBackground(.hidden)
        .background(HGTheme.groupedBackground)
        .navigationTitle("菜单胶囊颜色")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var preview: some View {
        let t = DYNavTint(rawValue: raw) ?? .black
        let glyph: Color = t.prefersDarkGlyph(custom: custom) ? .black : .white
        return ZStack {
            LinearGradient(colors: [Color(uiColor: .systemTeal), Color(uiColor: .systemIndigo)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(width: 140, height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 18))
            VStack(spacing: 0) {
                ForEach(["info.circle", "arrow.up.left.and.arrow.down.right", "rectangle.expand.vertical", "tv", "ellipsis"],
                        id: \.self) { icon in
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .regular, design: .rounded))
                        .foregroundStyle(glyph.opacity(icon == "info.circle" ? 1 : 0.62))
                        .frame(width: HGNavMetrics.width, height: HGNavMetrics.itemHeight)
                }
            }
            .padding(.vertical, HGNavMetrics.padding)
            .modifier(DYNavTintGlass())
            .environment(\.colorScheme, .dark)
        }
        .accessibilityIdentifier("hg.settings.navTint.preview")
    }

    private func swatch(_ t: DYNavTint) -> some View {
        let on = raw == t.rawValue
        return Button { raw = t.rawValue } label: {
            VStack(spacing: 6) {
                ZStack {
                    switch t {
                    case .clear:
                        Circle().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    case .rainbow:
                        Circle().fill(AngularGradient(colors: DYNavTint.rainbowColors + [DYNavTint.rainbowColors[0]], center: .center))
                    default:
                        Circle().fill(t.solid(custom: custom) ?? .black)
                            .overlay(Circle().strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.5))
                    }
                    if on {
                        Image(systemName: "checkmark").font(.system(size: 14, weight: .bold))
                            .foregroundStyle(t.prefersDarkGlyph(custom: custom) || t == .clear ? Color.primary : Color.white)
                    }
                }
                .frame(width: 40, height: 40)
                .overlay(Circle().strokeBorder(on ? Color.accentColor : Color.clear, lineWidth: 2).padding(-4))
                Text(t.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.title)
        .accessibilityValue(on ? "已选择" : "")
        .accessibilityIdentifier("hg.settings.navTint.\(t.rawValue)")
    }
}

// MARK: - 双指上下滑（DouDuo DYTwoFingerSwipe 的设置项）

enum HGTwoFingerChoice: String, CaseIterable, Identifiable {
    case more, immersive, episodes, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .more: "打开更多菜单"
        case .immersive: "进入 / 退出沉浸"
        case .episodes: "打开选集"
        case .none: "不响应"
        }
    }
    static let upKey = "hg.twoFinger.up.v1"
    static let downKey = "hg.twoFinger.down.v1"
    static let upDefault = HGTwoFingerChoice.more
    static let downDefault = HGTwoFingerChoice.immersive
}

// MARK: - 「更多」对话框的一格

struct HGNavMoreItem: Identifiable {
    let id: String
    let title: String
    let icon: String
    var isOn: Bool? = nil
    var closes = true
    let action: () -> Void
}

struct HGNavEntry {
    let id: String
    let title: String
    let icon: String
    var selected = false
    let action: () -> Void
}

// MARK: - 胶囊本体（DouDuo DYConceptNavCapsule）

struct HGNavCapsule: View {
    let entries: [HGNavEntry]
    let moreItems: [HGNavMoreItem]
    @Binding var moreOpen: Bool
    /// 整剧播放页那颗：读 hg.navp.* 那套设置，跟推荐页那颗互不影响
    var playerStyle = false
    var title = "更多"
    var onLeft = false
    var onMore: (() -> Void)? = nil
    var progress: (() -> Double)? = nil
    var seeking = false

    private struct Touch: Equatable { var start: Int; var current: Int }

    @AppStorage(DYNavTint.key) private var navTintRaw = DYNavTint.black.rawValue
    @AppStorage(DYNavTint.customKey) private var navTintCustom = DYNavTint.defaultCustom
    @AppStorage(HGNavMetrics.scaleKey) private var sizeScale = 1.0
    @AppStorage(HGNavMetrics.heightKey) private var heightScale = 1.0
    @AppStorage(HGNavMetrics.widthKey) private var widthScale = 1.0
    @AppStorage(HGNavMetrics.bgOpacityKey) private var bgAlpha = 1.0
    @AppStorage(HGNavMetrics.posXKey) private var posX = -1.0
    @AppStorage(HGNavMetrics.posYKey) private var posY = -1.0
    @AppStorage(HGNavMetrics.pinnedKey) private var pinned = false
    @AppStorage(HGNavMetrics.pickingKey) private var picking = false
    @State private var touch: Touch?
    @State private var moving = false
    @State private var dragOffset = CGSize.zero
    @State private var baseFrame: CGRect = .zero

    /// 面板固定高度（按行数算，不再测量）
    private var panelBox: CGFloat {
        HGNavMetrics.panelHeight(rows: max(1, (moreItems.count + 2) / 3))
    }

    private var navGlyph: Color {
        (DYNavTint(rawValue: navTintRaw) ?? .black).prefersDarkGlyph(custom: navTintCustom) ? .black : .white
    }
    private var glyphShadow: Bool { (DYNavTint(rawValue: navTintRaw) ?? .black) == .rainbow }

    private var list: [HGNavEntry] {
        var out = entries
        if !moreItems.isEmpty {
            out.append(HGNavEntry(id: "more", title: title, icon: "ellipsis", selected: moreOpen,
                                  action: { set(!moreOpen) }))
        }
        return out
    }

    /// 横胶囊整条宽度
    private var capsuleWidth: CGFloat { HGNavMetrics.width(items: list.count) }
    /// 面板宽度（3 列格子 + 内边距）
    private var panelWidth: CGFloat { HGNavMetrics.panelW }

    private func set(_ open: Bool) {
        if open { onMore?() }
        moreOpen = open          // 动画交给 body 顶层的 .animation(value: moreOpen)
    }

    // MARK: 自由摆放

    /// 胶囊在屏幕上的上下边界（与 HGNavPlaced 同一公式）
    private var capsuleScreenBox: (top: CGFloat, bottom: CGFloat, safeTop: CGFloat, safeBottom: CGFloat) {
        let size = UIScreen.main.bounds.size
        let ins = HGNavPlacement.windowInsets
        let c = HGNavMetrics.center(posX: posX, posY: posY, size: size,
                                    safeBottom: ins.bottom, capsuleWidth: capsuleWidth)
        let half = HGNavMetrics.width / 2
        return (c.y - half, c.y + half, ins.top + 10, size.height - ins.bottom - 10)
    }

    /// 面板优先开在空间更大的一侧，空间够就跟着胶囊走
    private var panelBelow: Bool {
        let box = capsuleScreenBox
        let h = max(panelBox, 1)
        let above = box.top - 8 - box.safeTop
        let below = box.safeBottom - box.bottom - 8
        if below >= h + 8 { return true }
        if above >= h + 8 { return false }
        return below >= above
    }

    /// 面板顶边相对胶囊顶边的偏移，并夹在屏幕安全区里
    private var panelOffsetY: CGFloat {
        let box = capsuleScreenBox
        let desiredTop = panelBelow ? box.bottom + 8 : box.top - 8 - panelBox
        let lo = box.safeTop
        let hi = max(lo, box.safeBottom - panelBox)
        return min(max(desiredTop, lo), hi) - box.top
    }
    /// 胶囊在屏幕左半边时，面板改左对齐，避免出屏
    private var panelOnLeft: Bool { posX > 0 ? posX < 0.45 : onLeft }
    private var panelAlignment: Alignment {
        // 整剧播放页那颗只有一格：面板正对胶囊居中弹，不再贴左/右边缘（原来会横跨半屏还出屏）
        if playerStyle { return .top }
        // 统一贴胶囊上沿，再由 panelOffsetY 决定往上/往下并夹在屏内
        return panelOnLeft ? .topLeading : .topTrailing
    }

    /// 「更多」格中心：距胶囊右端的距离
    private var moreCenterFromTrailing: CGFloat { HGNavMetrics.padding + HGNavMetrics.itemHeight / 2 }

    /// 尖角中心距面板右端的距离（跟着「更多」格走）
    private var tailFromTrailing: CGFloat {
        if playerStyle { return panelWidth / 2 }
        var x = moreCenterFromTrailing
        if panelOnLeft { x = panelWidth - (capsuleWidth - moreCenterFromTrailing) }
        return min(panelWidth - 28, max(28, x))
    }

    var body: some View {
        let _ = (HGNavStyleBox.shared.player = playerStyle)   // 这颗读哪套设置
        let _ = (sizeScale, heightScale, widthScale, bgAlpha, posX, posY)   // 大小/高度/宽度/透明度/位置一改就重画
        return capsule
            .background(
                GeometryReader { g in
                    Color.clear.preference(key: HGNavFrameKey.self, value: g.frame(in: .global))
                }
            )
            .onPreferenceChange(HGNavFrameKey.self) { f in
                if !moving, f.width > 1 { baseFrame = f }
            }
            .offset(dragOffset)
            .overlay(alignment: panelAlignment) {
                // 常驻挂载、只切透明度：第一帧就把图层建好，点开时没有首次渲染的卡顿
                panel
                    .offset(y: panelOffsetY)
                    .opacity(moreOpen ? 1 : 0)
                    .allowsHitTesting(moreOpen)
                    .accessibilityHidden(!moreOpen)
            }
            .animation(.easeOut(duration: 0.16), value: moreOpen)
    }

    // MARK: 胶囊本体

    private var capsule: some View {
        let items = list
        return HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, e in
                cell(e, index: i)
            }
        }
        .padding(.horizontal, HGNavMetrics.padding)
        .frame(width: capsuleWidth, height: HGNavMetrics.width)
        .modifier(DYNavTintGlass())
        .environment(\.colorScheme, .dark)
        .overlay { if let progress { HGNavProgressOverlay(read: progress, seeking: seeking) } }
        .shadow(color: .black.opacity(0.24 * bgAlpha), radius: 10, y: 3)
        .contentShape(Capsule())
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if moving {
                        touch = nil
                        dragOffset = pinned ? .zero : v.translation
                    } else {
                        touch = Touch(start: index(v.startLocation.x, items.count),
                                      current: index(v.location.x, items.count))
                    }
                }
                .onEnded { v in
                    let from = index(v.startLocation.x, items.count)
                    let to = index(v.location.x, items.count)
                    let wasMoving = moving
                    moving = false
                    touch = nil
                    let t = v.translation
                    dragOffset = .zero
                    if wasMoving {
                        commitMove(t)
                        return
                    }
                    let dx = abs(t.width), dy = abs(t.height)
                    if from == to {
                        if dx < 12, dy < 12, items.indices.contains(to) { items[to].action() }
                    } else if dx > 12, dy < 46, items.indices.contains(to) {
                        items[to].action()
                    }
                }
        )
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.6, maximumDistance: 6)
                .onEnded { _ in
                    guard !moving, !pinned else { return }
                    touch = nil
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.72)) { moving = true }
                }
        )
        .overlay {
            if moving {
                Capsule().strokeBorder(Color.white.opacity(0.55),
                                       style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) { lens(items) }
        .onChange(of: picking) { v in
            if v {
                touch = nil
                withAnimation(.easeOut(duration: 0.16)) { moreOpen = false }
            }
        }
        .scaleEffect(moving ? 1.05 : (touch == nil ? 1 : 1.08), anchor: .center)
        .animation(.spring(response: 0.28, dampingFraction: 0.72), value: touch)
        .animation(.spring(response: 0.26, dampingFraction: 0.72), value: moving)
        .sensoryFeedback(.selection, trigger: touch?.current)
    }

    /// 拖动结束：把落点的中线换算成屏幕比例存起来（HGNavPlaced 下次按这个摆）
    private func commitMove(_ t: CGSize) {
        let screen = UIScreen.main.bounds.size
        guard screen.width > 40, screen.height > 40 else { return }
        let cur = HGNavMetrics.center(posX: posX, posY: posY, size: screen,
                                      safeBottom: HGNavPlacement.windowInsets.bottom,
                                      capsuleWidth: capsuleWidth)
        let halfW = min(capsuleWidth / 2 + 4, screen.width / 2)
        let halfH = min(HGNavMetrics.width / 2 + 4, screen.height / 2)
        var cx = cur.x + t.width
        var cy = cur.y + t.height
        cx = min(max(cx, halfW), screen.width - halfW)
        cy = min(max(cy, halfH + 6), screen.height - halfH - HGNavPlacement.bottomGap)
        guard !pinned else { return }
        posX = Double(cx / screen.width)
        posY = Double(cy / screen.height)
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    private func index(_ x: CGFloat, _ n: Int) -> Int {
        guard n > 0 else { return 0 }
        let p = (x - HGNavMetrics.padding) / max(1, HGNavMetrics.itemHeight)
        return min(n - 1, max(0, Int(floor(p))))
    }

    private func cell(_ e: HGNavEntry, index i: Int) -> some View {
        Group {
            if e.id == "play" {
                // 胶囊最右边那颗：照「为你推荐」缩略图上那颗白圈播放键，字号跟胶囊里的图标一样大
                Image(systemName: e.icon)
                    .font(.system(size: max(11, HGNavMetrics.glyphSize + 1), weight: .regular, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(glyphShadow || bgAlpha < 0.5 ? 0.5 : 0.25), radius: 1.6, y: 1)
            } else {
                Image(systemName: e.icon)
                    .font(.system(size: max(11, HGNavMetrics.glyphSize), weight: e.selected ? .semibold : .regular, design: .rounded))
                    .foregroundStyle(navGlyph.opacity(e.selected ? 1 : 0.72))
                    .shadow(color: .black.opacity(glyphShadow || bgAlpha < 0.5 ? 0.45 : 0), radius: 2, y: 1)
            }
        }
        .frame(width: HGNavMetrics.itemHeight, height: HGNavMetrics.width)
            .contentShape(Rectangle())
            .opacity(touch?.current == i ? 0.001 : 1)
            .accessibilityLabel(e.title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { e.action() }
            .accessibilityIdentifier("hg.nav.\(e.id)")
    }

    // MARK: 放大镜（横版：悬在胶囊上方，跟着手指出格）

    @ViewBuilder private func lens(_ items: [HGNavEntry]) -> some View {
        if let t = touch, items.indices.contains(t.current) {
            let e = items[t.current]
            let d: CGFloat = 54
            HStack(spacing: 6) {
                lensIcon(e, d: d)
                lensTitle(e)
            }
            .environment(\.colorScheme, .dark)
            .offset(x: HGNavMetrics.padding + HGNavMetrics.itemHeight * (CGFloat(t.current) + 0.5) - capsuleWidth / 2,
                    y: -d - 12)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func lensIcon(_ e: HGNavEntry, d: CGFloat) -> some View {
        Image(systemName: e.icon)
            .font(.system(size: d * 0.4, weight: .semibold, design: .rounded))
            .foregroundStyle(navGlyph)
            .frame(width: d, height: d)
            .background(Circle().fill((DYNavTint(rawValue: navTintRaw) ?? .black).solid(custom: navTintCustom) ?? Color.black)
                .overlay(Circle().fill(.ultraThinMaterial).opacity(0.35)))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.18)))
    }

    private func lensTitle(_ e: HGNavEntry) -> some View {
        Text(e.title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(navGlyph)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .hgTintedGlass((DYNavTint(rawValue: navTintRaw) ?? .black).solid(custom: navTintCustom),
                           in: Capsule(), alpha: HGNavMetrics.bgOpacity)
    }

    // MARK: 更多面板（横胶囊上方 / 下方，尖角指着「更多」格）

    private var panel: some View {
        VStack(alignment: .trailing, spacing: HGNavMetrics.panelGap) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Button { set(false) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hg.nav.more.close")
            }
            .frame(height: HGNavMetrics.panelHeaderH)

            // 手写行代替 LazyVGrid：十几格一次排完，没有懒加载的二次布局
            VStack(alignment: .trailing, spacing: HGNavMetrics.panelRowGap) {
                ForEach(0 ..< rowCount, id: \.self) { r in
                    HStack(spacing: HGNavMetrics.panelColGap) {
                        ForEach(rowItems(r)) { item in
                            tile(item)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(HGNavMetrics.panelPad)
        .padding(panelBelow ? .top : .bottom, HGNavMetrics.bubbleTail)
        .frame(width: panelWidth, height: panelBox, alignment: .top)
        .background {
            HGBubbleTail(radius: 26, tail: HGNavMetrics.bubbleTail,
                         tailFromTrailing: tailFromTrailing, pointsUp: panelBelow)
                .fill(Color(red: 0.07, green: 0.07, blue: 0.08).opacity(0.94))
        }
        .overlay {
            HGBubbleTail(radius: 26, tail: HGNavMetrics.bubbleTail,
                         tailFromTrailing: tailFromTrailing, pointsUp: panelBelow)
                .stroke(Color.white.opacity(0.10), lineWidth: 0.8)
        }
        .environment(\.colorScheme, .dark)
        .compositingGroup()
        .shadow(color: .black.opacity(0.32), radius: 12, y: 6)
        .accessibilityIdentifier("hg.nav.more.panel")
    }

    private var rowCount: Int { (moreItems.count + 2) / 3 }

    private func rowItems(_ r: Int) -> ArraySlice<HGNavMoreItem> {
        let lo = min(r * 3, moreItems.count)
        let hi = min(lo + 3, moreItems.count)
        return moreItems[lo ..< hi]
    }

    private func tile(_ item: HGNavMoreItem) -> some View {
        Button {
            item.action()
            if item.closes { set(false) }
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: item.icon)
                        .font(.system(size: 19 * HGNavMetrics.scale, weight: .regular, design: .rounded))
                        .foregroundStyle(item.isOn == true ? Color.white : Color.white.opacity(0.88))
                        .frame(width: 44 * HGNavMetrics.scale, height: 44 * HGNavMetrics.scale)
                        .background(RoundedRectangle(cornerRadius: 12 * HGNavMetrics.scale, style: .continuous)
                            .fill(Color.white.opacity(item.isOn == true ? 0.22 : 0.08)))
                    if let on = item.isOn {
                        Circle()
                            .fill(on ? Color.green : Color.white.opacity(0.25))
                            .frame(width: 7, height: 7)
                            .padding(5)
                    }
                }
                Text(item.title)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(item.isOn == false ? 0.55 : 0.9))
                    .lineLimit(1)
                    .frame(height: HGNavMetrics.panelLabelH)
            }
            .frame(width: HGNavMetrics.moreTile)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("hg.nav.more.\(item.id)")
    }
}

/// 横胶囊「更多」面板的对话框：主体 + 底部（或顶部）一个弯尖角
struct HGBubbleTail: Shape {
    var radius: CGFloat = 26
    var tail: CGFloat = 12
    /// 尖角中心距矩形右端的距离
    var tailFromTrailing: CGFloat = 22
    /// true = 尖角朝上（面板在胶囊下面）
    var pointsUp = false

    func path(in rect: CGRect) -> Path {
        let bodyY = pointsUp ? rect.minY + tail : rect.minY
        let body = CGRect(x: rect.minX, y: bodyY, width: rect.width, height: rect.height - tail)
        let r = max(0, min(radius, body.width / 2, body.height / 2))
        let half: CGFloat = 10
        let cx = min(max(rect.maxX - tailFromTrailing, body.minX + r + half + 2), body.maxX - r - half - 2)
        var p = Path()
        p.move(to: CGPoint(x: body.minX + r, y: body.minY))
        if pointsUp {
            p.addLine(to: CGPoint(x: cx - half, y: body.minY))
            p.addQuadCurve(to: CGPoint(x: cx + 3, y: rect.minY), control: CGPoint(x: cx - 2, y: body.minY - tail * 0.45))
            p.addQuadCurve(to: CGPoint(x: cx + half, y: body.minY), control: CGPoint(x: cx + half - 1, y: body.minY - tail * 0.35))
            p.addLine(to: CGPoint(x: body.maxX - r, y: body.minY))
        } else {
            p.addLine(to: CGPoint(x: body.maxX - r, y: body.minY))
        }
        p.addArc(center: CGPoint(x: body.maxX - r, y: body.minY + r), radius: r,
                 startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: body.maxX, y: body.maxY - r))
        p.addArc(center: CGPoint(x: body.maxX - r, y: body.maxY - r), radius: r,
                 startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        if pointsUp {
            p.addLine(to: CGPoint(x: body.minX + r, y: body.maxY))
            p.addArc(center: CGPoint(x: body.minX + r, y: body.maxY - r), radius: r,
                     startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
            p.addLine(to: CGPoint(x: body.minX, y: body.minY + r))
            p.addArc(center: CGPoint(x: body.minX + r, y: body.minY + r), radius: r,
                     startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        } else {
            p.addLine(to: CGPoint(x: cx + half, y: body.maxY))
            p.addQuadCurve(to: CGPoint(x: cx - 3, y: rect.maxY), control: CGPoint(x: cx + 2, y: body.maxY + tail * 0.45))
            p.addQuadCurve(to: CGPoint(x: cx - half, y: body.maxY), control: CGPoint(x: cx - half + 1, y: body.maxY + tail * 0.35))
            p.addLine(to: CGPoint(x: body.minX + r, y: body.maxY))
            p.addArc(center: CGPoint(x: body.minX + r, y: body.maxY - r), radius: r,
                     startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
            p.addLine(to: CGPoint(x: body.minX, y: body.minY + r))
            p.addArc(center: CGPoint(x: body.minX + r, y: body.minY + r), radius: r,
                     startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        }
        p.closeSubpath()
        return p
    }
}

struct HGNavFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

/// 漫画对话框：圆角矩形 + 一侧一个弯弯的尖角（DouDuo DYSpeechBubble）
struct DYSpeechBubble: Shape {
    var radius: CGFloat
    var tail: CGFloat
    var tailBottom: CGFloat
    var tailOnLeading = false

    func path(in rect: CGRect) -> Path {
        let body = CGRect(x: rect.minX, y: rect.minY, width: rect.width - tail, height: rect.height)
        let r = min(radius, body.height / 2, body.width / 2)
        let cy = min(max(rect.maxY - tailBottom, body.minY + r + 10), body.maxY - r - 10)
        let half: CGFloat = 10
        var p = Path()
        p.move(to: CGPoint(x: body.minX + r, y: body.minY))
        p.addLine(to: CGPoint(x: body.maxX - r, y: body.minY))
        p.addArc(center: CGPoint(x: body.maxX - r, y: body.minY + r), radius: r,
                 startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: body.maxX, y: cy - half))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: cy + 3), control: CGPoint(x: body.maxX + tail * 0.45, y: cy - 2))
        p.addQuadCurve(to: CGPoint(x: body.maxX, y: cy + half), control: CGPoint(x: body.maxX + tail * 0.35, y: cy + half - 1))
        p.addLine(to: CGPoint(x: body.maxX, y: body.maxY - r))
        p.addArc(center: CGPoint(x: body.maxX - r, y: body.maxY - r), radius: r,
                 startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: body.minX + r, y: body.maxY))
        p.addArc(center: CGPoint(x: body.minX + r, y: body.maxY - r), radius: r,
                 startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: body.minX, y: body.minY + r))
        p.addArc(center: CGPoint(x: body.minX + r, y: body.minY + r), radius: r,
                 startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        guard tailOnLeading else { return p }
        return p.applying(CGAffineTransform(scaleX: -1, y: 1).concatenating(CGAffineTransform(translationX: rect.width, y: 0)))
    }
}

// MARK: - 底部一排（DouDuo TikTok 概念版）

enum DYTikTokBar {
    static let glyph: CGFloat = 21.5
    static let iconBox: CGFloat = 28
    static let number: CGFloat = 14
    static let iconTextGap: CGFloat = 5
    static let rowHeight: CGFloat = 40
    static let gapAboveBar: CGFloat = 12
    static func iconScale(_ icon: String) -> CGFloat {
        switch icon {
        case "ellipsis.bubble.fill": min(121.0 / 132, 108.0 / 120)
        case "star.fill": min(121.0 / 128, 108.0 / 123)
        case "arrowshape.turn.up.right.fill": min(121.0 / 125, 108.0 / 108)
        default: 1
        }
    }
}

/// 底部那排的一格：图标左、数字右，四格等宽、内容靠左
struct DYTikTokBarButton: View {
    let icon: String
    let text: String
    let tint: Color
    let id: String
    let name: String
    var iconScale: CGFloat = 1
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: DYTikTokBar.iconTextGap) {
                Image(systemName: icon)
                    .font(.system(size: DYTikTokBar.glyph * DYTikTokBar.iconScale(icon) * iconScale, weight: .regular))
                    .foregroundStyle(tint)
                    .frame(width: DYTikTokBar.iconBox, height: DYTikTokBar.iconBox)
                Text(text).font(.system(size: DYTikTokBar.number, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(height: DYTikTokBar.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(name + "，" + text)
        .accessibilityIdentifier(id)
    }
}


// MARK: - 固定位置（DouDuo DYConceptMetrics.edge / bottom + DYStatusColumnAlign）

/// 下胶囊在所有页面同一个位置：贴窗口物理边（不认安全区），离底 34pt；
/// 有竖着的系统状态列（Duo 灵动岛 / 时间信号那根竖胶囊）时，中线跟它对齐
enum HGNavPlacement {
    static let bottom: CGFloat = 34
    /// 拖动时允许贴到离屏幕物理底多近：以前下限是「安全区 34 + 8」，一拉到最下面就弹回去，
    /// 用户要「放到最下面」就给他放到最下面（2pt 只是别让描边被裁掉）
    static let bottomGap: CGFloat = 2
    /// 真实窗口高度缓存（读 windowInsets 时顺手更新，给落点计算用）
    private static var cachedWindowHeight: CGFloat = 0
    /// 真实窗口高度：分页／忽略安全区的画布有时比窗口高一截，
    /// 直接拿画布算落点会把胶囊沉到屏幕底边外（铺满时看不见黑色留边，就显示成「溢出」）。
    static var windowHeight: CGFloat { cachedWindowHeight }
    @MainActor static var windowInsets: UIEdgeInsets {
        let win = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        cachedWindowHeight = win?.bounds.height ?? 0
        return win?.safeAreaInsets ?? .zero
    }
    /// 胶囊中线离贴靠那一侧窗口边的距离
    /// 设置里「下胶囊离边」：在自动位置上再往里收多少（被右侧状态胶囊挡住时调）
    static let insetKey = "hg.nav.extraInset"
    @MainActor static func centerFromEdge(left: Bool) -> CGFloat {
        let extra = CGFloat(UserDefaults.standard.double(forKey: insetKey))
        return autoCenter(left: left) + extra
    }
    @MainActor private static func autoCenter(left: Bool) -> CGFloat {
        let base = HGNavMetrics.edge + HGNavMetrics.width / 2
        let column = left ? windowInsets.left : windowInsets.right
        guard column > 20 else { return base }
        // 直板机横屏：这一侧的安全区是灵动岛 / 刘海，胶囊整根挪到安全区里面，别被岛挡住
        if !DYDuoMetrics.isDuoHardware { return column + HGNavMetrics.edge + HGNavMetrics.width / 2 }
        return min(max(base, column / 2 + 6), base + 120)
    }
    /// 内容要给胶囊让出的宽度（胶囊外沿 + 8pt 缝）
    @MainActor static func reserve(left: Bool) -> CGFloat {
        // 胶囊改成浮在底部之后，左右不再需要给竖栏留宽，只留常规边距
        DDMedia.chromeSidePadding + 10
    }
}

/// 摆位：横胶囊默认在底部居中，拖动过一次之后按存下来的屏幕比例落点。
struct HGNavPlaced: ViewModifier {
    let onLeft: Bool
    var lift: CGFloat = 0          // 需要避开底部系统标签栏时传高一些
    @AppStorage(HGNavMetrics.enabledKey) private var on = true
    @AppStorage(HGNavMetrics.posXKey) private var posX = -1.0
    @AppStorage(HGNavMetrics.posYKey) private var posY = -1.0
    @AppStorage(HGNavMetrics.scaleKey) private var scale = 1.0
    @AppStorage(HGNavMetrics.heightKey) private var heightScale = 1.0
    @AppStorage(HGNavMetrics.widthKey) private var widthScale = 1.0
    @AppStorage(HGNavMetrics.bgOpacityKey) private var bgOpacity = 1.0
    @AppStorage(HGNavMetrics.pickingKey) private var picking = false

    func body(content: Content) -> some View {
        GeometryReader { g in
            let w = HGNavMetrics.width          // 已按设置里的「大小」缩放
            let _ = scale + heightScale + widthScale + bgOpacity            // 设置一改就重排
            let half = w / 2
            let safe = HGNavPlacement.windowInsets.bottom
            // 画布有时比真实窗口高一截：铺满时画布一直铺到屏幕底，胶囊就沉到屏幕外
            // 落点一律按窗口实测高度定位，保证胶囊永远留在安全区内
            let winH = HGNavPlacement.windowHeight
            let canvasH = winH > 1 ? winH : g.size.height
            let defX = g.size.width / 2
            let defY = canvasH - safe - 10 - lift - half
            let x = posX >= 0 ? posX * g.size.width : defX
            // 底边最多落在「安全区 + 8」之上：胶囊不能压进 Home 条，否则铺满时看着像溢出了屏幕
            let bottomY = canvasH - HGNavPlacement.bottomGap - half
            let y = posY >= 0 ? min(posY * canvasH, bottomY) : defY
            ZStack {
                content
                    .position(
                        x: min(max(x, half + 4), max(half + 4, g.size.width - half - 4)),
                        y: min(max(y, half + 6), max(half + 6, bottomY))
                    )
                    .opacity(on ? 1 : 0)
                    .allowsHitTesting(on)
                if picking {
                    ZStack(alignment: .top) {
                        Color.black.opacity(0.42)
                            .contentShape(Rectangle())
                            .gesture(
                                SpatialTapGesture().onEnded { v in
                                    let nx = min(max(v.location.x / max(g.size.width, 1), 0.06), 0.94)
                                    let ny = min(max(v.location.y / max(canvasH, 1), 0.06), 0.94)
                                    posX = Double(nx)
                                    posY = Double(ny)
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    picking = false
                                }
                            )
                        VStack(spacing: 6) {
                            Text("点一下：菜单胶囊放到这里")
                                .font(.subheadline.weight(.semibold))
                            Text("点屏幕任意位置放置，点「取消」放弃")
                                .font(.caption2).foregroundStyle(.white.opacity(0.72))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 64)
                        .allowsHitTesting(false)
                        Button {
                            picking = false
                        } label: {
                            Text("取消")
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 18).padding(.vertical, 8)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 20).padding(.top, 24)
                    }
                    .transition(.opacity)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .ignoresSafeArea()
        .accessibilityHidden(!on)
        .animation(.easeInOut(duration: 0.18), value: picking)
    }
}

// MARK: - 胶囊边上的播放进度（DouDuo DYConceptProgressRing / DYRainbowCapsuleView）

struct HGNavProgressRing: UIViewRepresentable {
    let fraction: Double
    var seeking = false
    func makeUIView(context: Context) -> HGRainbowCapsuleView { HGRainbowCapsuleView() }
    func updateUIView(_ v: HGRainbowCapsuleView, context: Context) {
        v.setSeeking(seeking)
        v.set(fraction)
    }
}

/// 玻璃边彩虹反光进度：很细、很淡的角向彩虹，缓慢流转；从胶囊顶端正中出发顺时针一圈
final class HGRainbowCapsuleView: UIView {
    private let track = CAShapeLayer()
    private let lineBox = CALayer(), lineGradient = CAGradientLayer(), lineMask = CAShapeLayer()
    private let glowBox = CALayer(), glowGradient = CAGradientLayer(), glowMask = CAShapeLayer()
    private var last: Double = -1
    private var lineWidth: CGFloat = 1.2
    private var progressScale: CGFloat = 1.5
    private var lineOpacity: Float = 0.42
    private var glowOpacity: Float = 0.12
    private var baseWidth: CGFloat = 1.2

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        track.fillColor = UIColor.clear.cgColor
        track.strokeColor = UIColor.white.withAlphaComponent(0.07).cgColor
        layer.addSublayer(track)
        let hues: [CGFloat] = [0.0, 0.08, 0.15, 0.33, 0.5, 0.6, 0.75, 0.88, 1.0]
        let colors = hues.map { UIColor(hue: $0.truncatingRemainder(dividingBy: 1), saturation: 0.45, brightness: 1, alpha: 1).cgColor }
        for (box, gradient, mask) in [(glowBox, glowGradient, glowMask), (lineBox, lineGradient, lineMask)] {
            gradient.type = .conic
            gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
            gradient.endPoint = CGPoint(x: 0.5, y: 0)
            gradient.colors = colors
            box.addSublayer(gradient)
            mask.fillColor = UIColor.clear.cgColor
            mask.strokeColor = UIColor.black.cgColor
            mask.lineCap = .round
            mask.strokeStart = 0
            mask.strokeEnd = 0
            box.mask = mask
            layer.addSublayer(box)
        }
        lineBox.opacity = lineOpacity
        glowBox.opacity = glowOpacity
    }
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        spin()
    }

    private func spin() {
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        for g in [lineGradient, glowGradient] where g.animation(forKey: "spin") == nil {
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = 0
            a.toValue = 2 * Double.pi
            a.duration = 8
            a.repeatCount = .infinity
            a.isRemovedOnCompletion = false
            g.add(a, forKey: "spin")
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let progressWidth = lineWidth * progressScale
        let path = Self.capsulePath(bounds.insetBy(dx: progressWidth / 2, dy: progressWidth / 2))
        let side = hypot(bounds.width, bounds.height) + 24
        let square = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        track.frame = bounds; track.path = path; track.lineWidth = lineWidth
        for (box, gradient, mask, width) in [(lineBox, lineGradient, lineMask, progressWidth), (glowBox, glowGradient, glowMask, lineWidth * 3.5)] {
            box.frame = bounds
            gradient.frame = square
            mask.frame = bounds
            mask.path = path
            mask.lineWidth = width
        }
        CATransaction.commit()
        spin()
    }

    static func capsulePath(_ r: CGRect) -> CGPath {
        let radius = min(r.width, r.height) / 2
        let p = UIBezierPath()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        if r.width > r.height {
            p.addLine(to: CGPoint(x: r.maxX - radius, y: r.minY))
            p.addArc(withCenter: CGPoint(x: r.maxX - radius, y: r.midY), radius: radius,
                     startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: true)
            p.addLine(to: CGPoint(x: r.minX + radius, y: r.maxY))
            p.addArc(withCenter: CGPoint(x: r.minX + radius, y: r.midY), radius: radius,
                     startAngle: .pi / 2, endAngle: 1.5 * .pi, clockwise: true)
            p.close()
            return p.cgPath
        }
        p.addArc(withCenter: CGPoint(x: r.midX, y: r.minY + radius), radius: radius,
                 startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - radius))
        p.addArc(withCenter: CGPoint(x: r.midX, y: r.maxY - radius), radius: radius,
                 startAngle: 0, endAngle: .pi, clockwise: true)
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
        p.addArc(withCenter: CGPoint(x: r.midX, y: r.minY + radius), radius: radius,
                 startAngle: .pi, endAngle: 1.5 * .pi, clockwise: true)
        return p.cgPath
    }

    func setSeeking(_ on: Bool) {
        let w: CGFloat = on ? max(2.5, baseWidth + 1) : baseWidth
        guard w != lineWidth else { return }
        lineWidth = w
        lineBox.opacity = on ? max(0.9, lineOpacity) : lineOpacity
        glowBox.opacity = on ? max(0.35, glowOpacity) : glowOpacity
        setNeedsLayout()
    }

    func set(_ f: Double) {
        let v = CGFloat(max(0, min(1, f)))
        guard Double(v) != last else { return }
        let back = last >= 0 && Double(v) < last
        last = Double(v)
        CATransaction.begin()
        if back { CATransaction.setDisableActions(true) }
        else { CATransaction.setAnimationDuration(0.25); CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear)) }
        lineMask.strokeEnd = v
        glowMask.strokeEnd = v
        CATransaction.commit()
    }
}

/// 单独一小块读播放进度：进度每 0.25s 变一次只重画这一圈，不连带整根胶囊
private struct HGNavProgressOverlay: View {
    let read: () -> Double
    let seeking: Bool
    var body: some View {
        let f = read()
        HGNavProgressRing(fraction: max(f, 0.004), seeking: seeking)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("hg.nav.progress")
            .accessibilityValue("\(Int(f * 100))%")
    }
}

// MARK: - 胶囊最右边的红播放键

/// 红播放键：详情页开着就播这一部（有进度接着看），没详情就续播上次看到的那一集，都没有就回推荐流
@MainActor
enum HGNavPlay {
    static func tap(_ router: HGRootRouter) {
        Task { @MainActor in
            let base = router.detail ?? HGLibrary.shared.history.first?.series
            guard let base else { router.go(.feed); return }
            guard let d = try? await HGAPI.detail(base.series_id), !d.episodes.isEmpty else { return }
            let p = HGLibrary.shared.history.first { $0.series.series_id == base.series_id }
            let i = min(max(p?.episodeIndex ?? 0, 0), d.episodes.count - 1)
            var s = base
            s.episode_count = d.episodes.count
            if (s.cover ?? "").isEmpty { s.cover = d.cover }
            router.player = HGPlayerRequest(series: s, episodes: d.episodes, index: i, startAt: p?.position ?? 0)
        }
    }
}
