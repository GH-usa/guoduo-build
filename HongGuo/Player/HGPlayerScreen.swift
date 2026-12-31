import SwiftUI
import AVKit

/// DouDuo 式竖滑短剧播放页：一集一页，上下滑切集；手势层原样用 DouDuo 的 PlayerGestureView。
/// 推荐流把一屏播放页嵌进来时提供的回调
struct HGFeedHooks {
    /// 进整部剧（带上当前进度，第 1 集接着放）
    var openSeries: (Double) -> Void
    /// 书本姿态右侧选集：直接跳到第 i 集
    var openEpisode: (Int) -> Void
    /// 横屏返回键：推荐页回到发现
    var back: () -> Void = {}
    /// 桌面姿态触控板上下滑：下一部 / 上一部
    var next: () -> Void = {}
    var previous: () -> Void = {}
}

/// 右侧栏数字的上一次值：划到下一部、新数字还没读到时先显示上一部的，读到了再换
enum HGRailMemo {
    nonisolated(unsafe) private static var last: [String: String] = [:]
    static func text(_ key: String, _ value: String?) -> String {
        if let value, !value.isEmpty { last[key] = value; return value }
        return last[key] ?? ""
    }
}

/// 推荐页当前视频的菜单栏（右侧按钮栏 / 标题 / 返回键）：由当前这部交出来，推荐页画在滚动视图上面，滑动时不动
/// bare：沉浸式 / 极简播放中——推荐页顶部频道跟着藏；极简暂停时显示
struct HGFeedChrome { let id: String; let size: CGSize; let view: AnyView; var bare = false }
/// 沉浸式开关：右侧栏「沉浸式」按钮（本次打开 App 有效）+ 设置里的「自动沉浸式」。
/// 开着时：播放满 5 秒自动藏菜单；暂停立刻出菜单；继续播放再过 5 秒又藏起来。
@MainActor @Observable final class HGImmersive {
    static let shared = HGImmersive()
    /// v2：默认开（2026-12 老板定：沉浸式默认开，只留按钮开关，不再用双指右滑）
    static let autoKey = "hg.immersive.auto.v2"
    static let delay: Double = 5
    /// 手动点过按钮就以它为准；设置里改了自动开关时清掉
    var override: Bool?
    /// 推荐页上一部是不是正处在沉浸式：滑到下一部接着沉浸，不先闪 5 秒菜单
    var lastClean = false
    func isOn(auto: Bool) -> Bool { override ?? auto }
}

struct HGFeedChromeKey: PreferenceKey {
    static var defaultValue: HGFeedChrome? { nil }
    static func reduce(value: inout HGFeedChrome?, nextValue: () -> HGFeedChrome?) { if let n = nextValue() { value = n } }
}

/// 判断一张图是不是「黑场」：缩到 16x16 算平均亮度（开场淡入的帧都很黑，直接拿去顶会露黑）
enum HGShot {
final class Box: @unchecked Sendable { static let shared = Box(); var cache: [ObjectIdentifier: Bool] = [:] }
static func isBlack(_ img: UIImage) -> Bool {
    let key = ObjectIdentifier(img)
    if let v = Box.shared.cache[key] { return v }
    var black = false
    if let cg = img.cgImage {
        let w = 16, h = 16
        var buf = [UInt8](repeating: 0, count: w * h)
        if let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8,
                               bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                               bitmapInfo: CGImageAlphaInfo.none.rawValue) {
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            let mean = buf.reduce(0) { $0 + Int($1) } / (w * h)
            black = mean < 14
        }
    }
    Box.shared.cache[key] = black
    return black
}
}

struct HGPlayerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var hSize
    @State private var session: HGPlaybackSession
    @State private var page: Int?
    /// 程序化对齐（转屏/回前台/首帧）期间屏蔽落页探针，避免把过渡位置当成用户翻页
    @State private var pagerProbeHoldUntil = Date.distantPast
    @State private var library = HGLibrary.shared

    @AppStorage("hg.danmaku.on") private var danmakuOn = true
    @AppStorage(HGAppearance.key) private var appearance = HGAppearance.dark.rawValue
    @AppStorage(DYDanmakuPolicy.densityKey) private var danmakuDensity = DYDanmakuPolicy.Density.standard.rawValue
    @AppStorage(DYDanmakuStyle.opacityKey) private var danmakuOpacity = 1.0
    @AppStorage(DYDanmakuStyle.fontKey) private var danmakuFont = 17.0
    @AppStorage(DYDanmakuPolicy.linesKey) private var danmakuLines = 0
    @AppStorage(DYDanmakuPolicy.placementKey) private var danmakuPlacement = DYDanmakuPolicy.Placement.top.rawValue
    @AppStorage("hg.fillWidth") private var fillWidth = true
    @AppStorage(DYVideoAmbient.key) private var ambientLevel = DYVideoAmbient.defaultLevel
    /// 遮罩兜底：首帧海报压在画面层上时，起播 2 秒后无条件掀开（防止陈旧的「显示就绪」标志把画面糊死）
    @State private var posterHold = true          // 首帧海报/接力帧是否还在顶（就绪后淡出，最多 1.8 秒）
    @State private var posterHoldToken = 0        // 复位占位计时用（每次切页重新起算，防止旧计时把新的顶掉）
    /// 环境光：本剧封面做的静止模糊图
    @State private var coverArt: UIImage?
    /// 极简模式（DouDuo 同款）：不显示菜单栏和标题，只留右下一颗带进度外圈的返回圆键；
    /// 单击圆键弹菜单、按住看标题，点屏幕暂停时显示详情
    @AppStorage("hg.minimal") private var minimal = false
    /// 菜单栏顶边（屏幕坐标，未下推前）；外屏竖屏信号圈比安全区伸得更下，栏顶要躲开它
    @State private var railTopY: CGFloat = 999
    /// 播放层自己的安全区（量出来的，不读窗口）
    @State private var layerInsets = EdgeInsets(top: 0, leading: 0, bottom: 34, trailing: 0)
    @State private var railPush: CGFloat = 0
    @State private var peek = false

    @State private var clean = false               // 沉浸式（原「全屏」）：只留画面
    @AppStorage(HGImmersive.autoKey) private var autoImmersive = true
    @AppStorage(HGCameraCutout.key) private var cameraRing = true
    @State private var immersive = HGImmersive.shared
    @State private var cleanTask: Task<Void, Never>?
    /// 首次进视频：双指左滑进全集的动画提示（只出一次，几秒后自动消失）
    @State private var twoFingerHint = false
    /// 完整播放页：双指左滑打开的剧详情（推荐页走 feed.openSeries，同一个详情页）
    @State private var detailShown = false
    @State private var resumeAfterDetail = false
    @State private var resumeAfterEpisodes = false
    @State private var coveredByDetail = false
    /// 播放页里的「更多 → 设置」：根上的 sheet 在 fullScreenCover 之上弹不出来（点了一点反应都没有），
    /// 所以在播放层自己挂一个同样的设置弹层
    @State private var rootRouter = HGRootRouter.shared
    @State private var playerSettingsSignedIn = false
    /// 沉浸式下 2× 锁定提示只显示 5 秒
    @State private var lockBadgeExpired = false
    @State private var lockBadgeTask: Task<Void, Never>?
    @State private var showComments = false
    @State private var showEpisodes = false
    @State private var showMore = false
    /// 下胶囊「更多」对话框（DouDuo 概念模式）
    @State private var navMoreOpen = false
    /// Duo 外屏竖屏没铺满时画面往左挪的量（按集）
    @State private var leftShift: [String: CGFloat] = [:]
    @AppStorage(HGNavMetrics.leftKey) private var capsuleLeft = false
    @AppStorage(HGNavMetrics.enabledKey) private var capsuleOn = true
    @AppStorage(HGNavMetrics.scaleKey) private var capsuleScale = 1.0
    @AppStorage(HGNavMetrics.posXKey) private var capsulePosX = -1.0
    @AppStorage(HGNavMetrics.posYKey) private var capsulePosY = -1.0
    @AppStorage(HGNavMetrics.pickingKey) private var capsulePicking = false
    @AppStorage(HGNavMetrics.pinnedKey) private var capsulePinned = false
    @AppStorage(HGTwoFingerChoice.upKey) private var twoUp = HGTwoFingerChoice.upDefault.rawValue
    @AppStorage(HGTwoFingerChoice.downKey) private var twoDown = HGTwoFingerChoice.downDefault.rawValue
    @State private var moreSub: MoreSub?
    @State private var moreDetent: PresentationDetent = .height(360)
    /// 投到电视：绑过多台时弹选择；一台没绑过走系统投屏列表
    @State private var castPick = false
    /// 清晰度设置（全局记住，HGQuality.current 同一个键）
    @AppStorage(HGQuality.key) private var qualityRaw = HGQuality.auto.rawValue
    private var quality: HGQuality {
        get { HGQuality(rawValue: qualityRaw) ?? .auto }
        nonmutating set { qualityRaw = newValue.rawValue }
    }
    /// 「更多」里清晰度那行右边：这集实际在放的档位
    private var qualityNote: String {
        let t = session.playingTier
        guard t > 0 else { return "" }
        let now = t >= 1000 ? "1080P" : "\(t)P"
        if quality == .auto { return "自动 · 当前 \(now)" }
        return t == quality.rawValue ? "当前 \(now)" : "当前 \(now)（本集无 \(quality.title)）"
    }
    /// 普通投屏：选电视 / 当前投屏状态
    @State private var castPickerShown = false
    @State private var cast = HGCastSession.shared
    @State private var commentTip = false
    @State private var commentTipTask: Task<Void, Never>?
    /// 评论是否占着一侧（侧滑 / 半折常驻）：本视图自己的 body 里算出来，不能用环境值读回自己
    @State private var commentsInPane = false
    /// 桌面姿态操作台在：弹幕搬到操作台上，视频上不再画
    @State private var consoleShown = false
    /// 转屏后一小段时间内，滚动位置变化不当成翻页
    @State private var resizeGuard = Date.distantPast
    /// 选集分页正在滑 / 刚停 0.3 秒内：相邻集可见；停稳后只显示当前集（DouDuo DYFeedPager 同款，防页高和视口差几点时漏出下一集）
    @State private var pagerMoving = false
    @State private var pagerIdleTask: Task<Void, Never>?
    @AppStorage("hg.deskLight") private var deskLight = true
    /// 桌面姿态弹幕位置：false = 影片区（上半屏），true = 触控区（下半屏）
    @AppStorage("hg.danmaku.inConsole") private var danmakuInConsole = false
    @State private var consoleControls = false
    @State private var seeking = false
    @State private var seekPreview: Double = 0
    @State private var seekAnchor: Double = 0
    @State private var pinchScale: CGFloat = 1
    @State private var userScale: CGFloat = 1
    @State private var edgeOffset: CGFloat = 0
    @State private var toast: String?
    @State private var heartBurst = false
    @State private var landscape = false

    private static let rates: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0, 3.0]

    /// 推荐流：外面传进来的会话（一部剧一个），竖滑由外层推荐页接管，本页只画一屏
    private let feed: HGFeedHooks?
    /// 推荐流换片时上一部“最后这一帧”：新片出画前用它顶住，切换瞬间就不会黑一下/糊一下地“跳”
    private let handoff: UIImage?

    init(request: HGPlayerRequest) {
        _session = State(initialValue: HGPlaybackSession.session(for: request))
        _page = State(initialValue: request.index)
        feed = nil
        handoff = nil
    }

    init(feedSession: HGPlaybackSession, handoff: UIImage? = nil, hooks: HGFeedHooks) {
        _session = State(initialValue: feedSession)
        _page = State(initialValue: feedSession.index)
        feed = hooks
        self.handoff = handoff
    }

    /// DouDuo DYCommentStage / DYCommentPlayerLayout 同一套几何（原样搬的 DYCommentPaneMetrics）：
    /// - 内屏平放 / 横屏（宽 ≥ 700）：点评论 → 视频缩窄，评论从右侧滑出
    /// - 半折叠书本：左视频、右评论常驻；桌面：上视频、下评论常驻 + 倒影环境光（dyDeskLight）
    /// - 外屏 / 普通竖屏：贴边底部液态玻璃面板
    /// 完整播放页自己套一层导航栈：双指左滑把剧详情推进来，详情页靠系统边缘右滑 / 返回键回视频——
    /// 跟推荐页（HGFeedView 的 navigationDestination）同一套机制。推荐页里的播放页已在推荐的导航栈里，不再套
    var body: some View {
        if feed == nil {
            NavigationStack {
                playerBody
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(isPresented: $detailShown) {
                        HGDetailView(series: session.series, onPlay: { playFromDetail($0) })
                    }
            }
        } else {
            playerBody
        }
    }

    private var playerBody: some View {
        GeometryReader { outer in
            let showsComments = showComments && session.series.source == .hongguo
            let layout = DYCommentPaneMetrics(outer, isPresented: showsComments, allowsResident: true)
            ZStack(alignment: .topLeading) {
                pager
                    .frame(width: layout.videoSize.width, height: layout.videoSize.height)
                    .clipped()
                if layout.resident && !layout.sideBySide && showsComments {
                    // 桌面姿态点了「更多 → 评论」：评论直接铺在触控板上，双指左滑 / 关闭键收起
                    HGCommentPanel(series: session.series, episode: session.episode, total: session.episodeStat?.comments,
                                   session: session,
                                   onClose: { showComments = false },
                                   fillsPane: true, trailingInset: layout.trailingInset)
                        .id(session.episode.vid)
                        .padding(.top, layout.creaseInset)
                        .background(Color.black)
                        .overlay { HGTwoFingerSwipeCatcher { showComments = false }.allowsHitTesting(false) }
                        .frame(width: layout.paneSize.width, height: layout.paneSize.height)
                        .clipped()
                        .offset(x: layout.paneOrigin.x, y: layout.paneOrigin.y)
                        .transition(.move(edge: .bottom))
                        .accessibilityIdentifier("hg.comments.console")
                } else if layout.resident && !layout.sideBySide {
                    // 竖屏半折叠（桌面）：下半屏 = 笔记本触控板
                    HGConsolePane(session: session, deskLight: $deskLight, titleShown: $consoleControls,
                                  danmakuOn: $danmakuOn, danmakuInConsole: $danmakuInConsole,
                                  creaseTop: layout.creaseInset, videoHeight: layout.videoSize.height,
                                  bottomInset: DYDuoMetrics.windowBottomInset,
                                  immersive: clean, fillWidth: fillWidth, castActive: cast.active,
                                  onBack: { if let feed { feed.back() } else { dismiss() } },
                                  onEpisodes: { if let feed { feed.openSeries(session.position) } else { showEpisodes = true } },
                                  onComments: {
                                      let locked = session.episode.number > HGCommentPolicy.publicEpisodes
                                      if locked { flash("第 \(HGCommentPolicy.publicEpisodes) 集以后的评论，目前不支持观看") }
                                      else { showComments = true }
                                  },
                                  onLikeBurst: { likeBurst() },
                                  onToggleImmersive: { toggleConsoleImmersive() },
                                  onToggleFill: {
                                      withAnimation(.easeOut(duration: 0.25)) { fillWidth.toggle(); userScale = 1 }
                                      flash(fillWidth ? "铺满全屏" : "完整画面")
                                  },
                                  onCast: { if cast.active { stopCast() } else { castToTV() } },
                                  onDetail: { openAllEpisodes() },
                                  flash: { flash($0) },
                                  onNext: {
                                      if let feed { feed.next() }
                                      else if session.hasNext { session.next() } else { flash("已经是最后一集") }
                                  },
                                  onPrevious: {
                                      if let feed { feed.previous() }
                                      else if session.index > 0 { session.previous() } else { flash("已经是第一集") }
                                  })
                        .frame(width: layout.paneSize.width, height: layout.paneSize.height)
                        .clipped()
                        .offset(x: layout.paneOrigin.x, y: layout.paneOrigin.y)
                        .transition(.move(edge: .bottom))
                } else if layout.resident && layout.sideBySide && showsComments {
                    // 书本姿态点了评论：右半屏临时换成评论，关掉回选集
                    HGCommentPanel(series: session.series, episode: session.episode, total: session.episodeStat?.comments,
                                   session: session,
                                   onClose: { showComments = false },
                                   fillsPane: true, trailingInset: layout.trailingInset,
                                   horizontalStatus: true, swipeRightClosesAnywhere: true)
                        .id(session.episode.vid)
                        .frame(width: layout.paneSize.width, height: layout.paneSize.height)
                        .clipped()
                        .overlay(alignment: .leading) { Color(uiColor: .separator).frame(width: 0.5) }
                        .offset(x: layout.paneOrigin.x, y: layout.paneOrigin.y)
                        .transition(.move(edge: .trailing))
                        .accessibilityIdentifier("hg.comments.side")
                } else if layout.resident && layout.sideBySide {
                    // 横屏半折叠（书本）：右半屏 = 选集
                    HGEpisodeSheet(session: session, close: {}, fillsPane: true, trailingInset: layout.trailingInset,
                                   onPick: feed.map { f in { i in f.openEpisode(i) } })
                        .padding(.top, DYDuoMetrics.isDuoHardware ? 0 : DYDuoMetrics.windowSafeTop)
                        .frame(width: layout.paneSize.width, height: layout.paneSize.height)
                        .clipped()
                        .overlay(alignment: .leading) { Color(uiColor: .separator).frame(width: 0.5) }
                        .offset(x: layout.paneOrigin.x, y: layout.paneOrigin.y)
                        .transition(.move(edge: .trailing))
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("hg.episodes.resident")
                } else if layout.showsPane {
                    HGCommentPanel(series: session.series, episode: session.episode, total: session.episodeStat?.comments,
                                   session: session,
                                   onClose: { showComments = false },
                                   fillsPane: true, trailingInset: layout.trailingInset,
                                   horizontalStatus: true, swipeRightClosesAnywhere: true)
                        .id(session.episode.vid)
                        .frame(width: layout.paneSize.width, height: layout.paneSize.height)
                        .clipped()
                        .overlay(alignment: .leading) {
                            if layout.sideBySide { Color(uiColor: .separator).frame(width: 0.5) }
                        }
                        .offset(x: layout.paneOrigin.x, y: layout.paneOrigin.y)
                        .transition(.move(edge: .trailing))
                        .accessibilityIdentifier("hg.comments.side")
                }
            }
            .frame(width: outer.size.width, height: outer.size.height, alignment: .topLeading)
            .background {
                // 上下黑边：全透明——直接透出这一段视频本身的画面（逐帧取帧垫底，不压黑）
                if let s = session.slot(for: session.index) {
                    DYAmbientBackdrop(player: s.player, output: s.output, active: true,
                                      dim: 0.28, fillWidth: fillWidth, seed: nil)
                        .ignoresSafeArea()
                } else {
                    Color.black
                }
            }
            // 书本姿态：右边是常驻选集，视频上照常显示完整菜单栏（右侧 DouDuo 液态玻璃栏）
            .onChange(of: layout.showsPane && !(layout.resident && layout.sideBySide && !showsComments), initial: true) { _, v in commentsInPane = v }
            .onChange(of: layout.resident && !layout.sideBySide, initial: true) { _, v in consoleShown = v }
            .animation(.snappy, value: layout.showsPane)
            .animation(.snappy, value: layout.resident)
            .dyBottomSheet(isPresented: Binding(
                get: { showsComments && !layout.sideBySide && !layout.resident },
                set: { if !layout.sideBySide && !layout.resident { showComments = $0 } }
            ), kind: .comments) {
                HGCommentPanel(series: session.series, episode: session.episode, total: session.episodeStat?.comments,
                                   session: session,
                               onClose: { showComments = false })
            }
        }
        .background {
            GeometryReader { g in Color.clear.onChange(of: g.safeAreaInsets, initial: true) { _, v in layerInsets = v } }
        }
        .modifier(DYHingeStateRoot())
        .ignoresSafeArea()
        // 沉浸式（菜单藏起、状态栏也藏）：进度画成一圈套在灵动岛 / 外屏前摄外面；半折叠触控板有自己的进度条，不画
        .overlay {
            if cameraRing && clean && !consoleShown { HGCameraRing(session: session) }
        }
        .statusBarHidden(clean)
        .persistentSystemOverlays(clean ? .hidden : .automatic)
        .overlay(alignment: .top) { toastView }
        .sheet(isPresented: $showMore) {
            // 更多面板做液态玻璃——底透出视频，按钮 / 选项是玻璃小块
            moreSheet
                // 展开清晰度 / 倍速 / 弹幕选项时面板自动长高，收起回到两行按钮的高度
                .presentationDetents([.height(moreSheetHeight), .height(moreSheetHeight + 220), .large], selection: $moreDetent)
                .onChange(of: moreSub) { _, sub in
                    let want: PresentationDetent = sub == nil ? .height(moreSheetHeight) : .height(moreSheetHeight + 220)
                    if moreDetent != .large { withAnimation(.snappy) { moreDetent = want } }
                }
                .onDisappear { moreSub = nil; moreDetent = .height(moreSheetHeight) }
                .presentationDragIndicator(.visible)
                .hgGlassPanelBackground()
        }
        .sheet(isPresented: $castPickerShown) {
            NavigationStack { HGCastPicker { t in startCast(t) } }.presentationDetents([.medium, .large])
        }
        .overlay(alignment: .top) {
            HGCastBanner(session: cast) { stopCast() }.padding(.top, safeTop + (feed != nil ? 44 : 8))
        }
        .confirmationDialog("投到哪台电视", isPresented: $castPick, titleVisibility: .visible) {
            ForEach(HGTVStore.shared.devices) { tv in Button(tv.name) { cast(to: tv) } }
        }
        .sheet(isPresented: $showEpisodes) {
            HGEpisodeSheet(session: session) { showEpisodes = false }
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .onAppear {
            if feed == nil { session.onSeriesEnd = { continueNextSeason() }; session.start() }
            #if DEBUG
            if ProcessInfo.processInfo.environment["HG_DEMO_PAUSE"] == "1" {
                Task {
                    for _ in 0..<40 {   // 等真正开播（取源 + 下载要几秒），再播 3 秒后暂停
                        try? await Task.sleep(for: .seconds(1))
                        if session.isPlaying && session.position > 3 { session.togglePlay(); return }
                    }
                }
            }
            if ProcessInfo.processInfo.environment["HG_DEMO_MORE"] == "1" {
                Task { try? await Task.sleep(for: .seconds(6)); showMore = true }
            }
            if ProcessInfo.processInfo.environment["HG_DEMO_COMMENTS"] == "1" {
                Task { try? await Task.sleep(for: .seconds(6)); showComments = true }
            }
            #endif
        }
        .onAppear {
            if coveredByDetail { coveredByDetail = false; return }   // 从详情页回来，不重复计数
            HGOrientation.playerAppeared()
        }
        .onDisappear {
            // 推剧详情进来时根视图也会 disappear：那不是离开播放页，播放器 / 转屏状态都留着
            if detailShown { coveredByDetail = true; return }
            if feed == nil { session.hide() }
            HGOrientation.playerDisappeared()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, !HGBackgroundPlayback.enabled, !session.pip.active, !session.pip.starting { session.pauseForBackground() }
        }
        .onChange(of: session.lockedBoost) { _, _ in restartLockBadgeTimer() }
        .onChange(of: session.index, initial: true) { _, _ in prefetchLaterSeasons() }
        .onChange(of: clean) { _, v in restartLockBadgeTimer(); immersive.lastClean = v }
        // 沉浸式：播放满 5 秒藏菜单；暂停立刻出菜单
        .onChange(of: wantsAutoClean, initial: true) { _, want in scheduleClean(want) }
        .onChange(of: pausedByUser) { _, paused in
            // 桌面触控板：单击就是暂停 / 继续，沉浸式只由双指右滑开关，暂停不退出
            if paused && clean && !consoleShown { withAnimation(.easeOut(duration: 0.2)) { clean = false } }
        }
        .onAppear {
            // 推荐页滑到下一部：上一部在沉浸式就直接接着沉浸
            if feed != nil, immersiveOn, immersive.lastClean { clean = true }
        }
        // 新手势说明卡（DouDuo 同款）：第一次进播放页弹一次
        .hgGestureGuide(eligible: !consoleShown)
        // 看视频的页面不跟白天模式：始终深色
        .environment(\.colorScheme, .dark)
        // 详情页回来（边缘右滑 / 返回键 / 详情里点了集数）：跟推荐页一样接着放
        .onChange(of: detailShown) { _, shown in
            guard !shown else { return }
            if resumeAfterDetail { session.resumeIfSuspended() }
            resumeAfterDetail = false
        }
        // 选集面板（书本/半屏格子）盖上来时先把声音收掉，关掉再接着放（用户反馈「选集后台播放声音」）
        .onChange(of: showEpisodes) { _, shown in
            if shown {
                resumeAfterEpisodes = session.isPlaying
                if resumeAfterEpisodes { session.hush("选集面板打开，先静默停住") }
            } else {
                if resumeAfterEpisodes { session.resumeIfSuspended() }
                resumeAfterEpisodes = false
            }
        }
        // 播放页（全屏封面）上点「更多 → 设置」：根视图那条 .sheet 被封面压住，弹不出来也不报错，
        // 表现就是「播放页进不了设置」。这里在播放层自己再挂一个设置弹层，谁在最上面谁负责弹
        .sheet(isPresented: Binding(get: { rootRouter.settings && feed == nil },
                                    set: { rootRouter.settings = $0 })) {
            HGSettingsSheet(signedIn: playerSettingsSignedIn, onLogout: {
                Task {
                    HGLibrary.shared.switchAccount(nil)
                    rootRouter.settings = false
                    try? await HGAPI.logout()
                }
            })
            .presentationDetents([.large])
            .task { playerSettingsSignedIn = (try? await HGAPI.accountStatus())?.signedIn == true }
            .onAppear { HGTrace.log("播放页设置：弹层出现了") }
        }
    }

    private var immersiveOn: Bool { immersive.isOn(auto: autoImmersive) }

    /// 该开始数 5 秒了：沉浸式开着、菜单还在、正在播、没开着面板 / 没在拖进度
    private var wantsAutoClean: Bool {
        immersiveOn && !clean && session.isPlaying && !pausedByUser && !seeking
            && !showMore && !showComments && !showEpisodes && !detailShown && !castPickerShown && !castPick
    }

    private func scheduleClean(_ want: Bool) {
        cleanTask?.cancel(); cleanTask = nil
        guard want else { return }
        cleanTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(HGImmersive.delay))
            guard !Task.isCancelled, wantsAutoClean else { return }
            withAnimation(.easeOut(duration: 0.3)) { clean = true }
        }
    }

    /// 右侧栏 / 更多里的「沉浸式」：没开 → 开并立刻藏菜单；开着（菜单露着）→ 关掉
    private func toggleImmersive() {
        showMore = false
        if immersiveOn && !clean {
            immersive.override = false
            cleanTask?.cancel(); cleanTask = nil
            flash(autoImmersive ? "已关闭沉浸式（自动沉浸式可在设置里关）" : "已退出沉浸式")
        } else {
            immersive.override = true
            withAnimation(.easeOut(duration: 0.2)) { clean = true }
            flash("沉浸式：暂停时显示菜单，播放 5 秒后自动隐藏")
        }
    }

    /// 触控板「沉浸式」按钮：开沉浸式（藏菜单只留画面 + 触控板），再滑一次关掉
    private func toggleConsoleImmersive() {
        if clean {
            immersive.override = false
            cleanTask?.cancel(); cleanTask = nil
            withAnimation(.easeOut(duration: 0.2)) { clean = false }
            flash("已退出沉浸式")
        } else {
            immersive.override = true
            showMore = false
            withAnimation(.easeOut(duration: 0.2)) { clean = true }
            flash(consoleShown ? "沉浸式：播放时藏按钮，暂停显示" : "沉浸式：播放 5 秒后藏菜单")
        }
    }

    /// 双指左滑：推荐页、完整播放页都进这部剧的详情
    private func openAllEpisodes() {
        HGGestureHint.markUsed()
        withAnimation(.easeOut(duration: 0.2)) { twoFingerHint = false }
        if let feed { feed.openSeries(session.position); return }
        // 跟推荐页 openDetail 一样：suspend（不算用户暂停，菜单 / 沉浸式不跟着动），回来 resumeIfSuspended
        if session.isPlaying { session.suspend(); resumeAfterDetail = true }
        detailShown = true
    }

    /// 详情里点了某一集：同一集接着放，别的集直接切过去
    private func playFromDetail(_ r: HGPlayerRequest) {
        // 详情里切到了别的季：整个会话换成那一季（同 continueNextSeason），不是同一部剧里换集
        if r.series.series_id != session.series.series_id {
            let old = session
            resumeAfterDetail = false
            old.stop()
            let fresh = HGPlaybackSession.session(for: r)
            fresh.onSeriesEnd = { continueNextSeason() }
            session = fresh
            page = r.index
            detailShown = false
            fresh.start()
            return
        }
        if r.index != session.index {
            if resumeAfterDetail { session.resumeIfSuspended() }   // 先解除挂起，新的一集照常自动开播
            resumeAfterDetail = false
            session.go(to: r.index)
        } else if !session.isPlaying {
            resumeAfterDetail = true
            session.suspend()
        }
        detailShown = false
    }

    /// 第一次进视频：开播后弹一次双指左滑提示，4 秒后自动收
    /// 没用过双指手势时，每次启动 App 后第一次看视频（常规模式）提示一次；半折叠由触控板自己提示
    private func showTwoFingerHintOnce() async {
        guard !HGGestureHint.used, !HGGestureHint.playerShown else { return }
        for _ in 0..<30 {
            if session.isPlaying && session.position > 0.5 { break }
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
        }
        guard !HGGestureHint.used, !HGGestureHint.playerShown, !consoleShown, !Task.isCancelled else { return }
        HGGestureHint.playerShown = true
        withAnimation(.easeOut(duration: 0.3)) { twoFingerHint = true }
        try? await Task.sleep(for: .seconds(4))
        withAnimation(.easeOut(duration: 0.4)) { twoFingerHint = false }
    }

    /// 沉浸式下锁定 2× 后，提示只留 5 秒；退出沉浸式或重新锁定会重新显示
    private func restartLockBadgeTimer() {
        lockBadgeTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { lockBadgeExpired = false }
        guard clean, session.lockedBoost else { return }
        lockBadgeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { lockBadgeExpired = true }
        }
    }

    @ViewBuilder private var pager: some View {
        if feed != nil {
            GeometryReader { geo in
                pageView(session.index, session.episode, size: geo.size)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
            .ignoresSafeArea()
            .background(Color.black)
        } else {
            // 换季后换了一部剧：分页整个重建，从新一季第 1 集开始
            episodePager.id(session.series.series_id)
        }
    }

    private var episodePager: some View {
        GeometryReader { geo in
          ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(session.episodes.enumerated()), id: \.element.id) { i, ep in
                        pageView(i, ep, size: geo.size)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                            .opacity(i == session.index || pagerMoving ? 1 : 0)
                            .id(i)
                    }
                }
                .scrollTargetLayout()
                .hgDisableScrollToTop()   // 点屏幕顶部不再跳回第 1 集
                .background {
                    // iOS 17：.scrollPosition(id:) 向上回滚时常常不回写，落页以真实偏移为准
                    HGPageOffsetProbe(pageHeight: geo.size.height, pageCount: session.episodes.count) { idx in
                        settlePager(idx)
                    }
                }
            }
            // 按页对齐（不是按视口高度整倍数翻）：页高和视口差零点几点时，翻多集也不会越积越偏
            .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
            .scrollPosition(id: $page)
            .scrollIndicators(.hidden)
            .scrollDisabled(seeking)
            .hgObserveScroll(onMoving: { moving in
                pagerIdleTask?.cancel()
                if moving {
                    if !pagerMoving { pagerMoving = true }
                } else {
                    pagerIdleTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled else { return }
                        pagerMoving = false
                    }
                }
            })
            .ignoresSafeArea()
            .background(Color.black)
            .offset(x: edgeOffset)
            // 翻页即切集：下一集的播放器早已挂在它那一页上，切集只是转正，不拆不装
            .onChange(of: page) { _, p in
                guard let p, p != session.index else { return }
                // 刚转屏：页高变了，滚动位置会落到别的页上，不是用户翻页——滚回当前集，不切
                if Date() < resizeGuard {
                    HGTrace.log("转屏中 page \(p) ≠ ep\(session.index + 1)，滚回去不切集")
                    holdPagerProbe(0.6)
                    proxy.scrollTo(session.index, anchor: .top); page = session.index; return
                }
                session.go(to: p)
            }
            .onChange(of: geo.size) { _, s in
                resizeGuard = Date().addingTimeInterval(0.8)
                HGTrace.log("pager 尺寸变了 \(Int(s.width))x\(Int(s.height))，停在 ep\(session.index + 1)")
                holdPagerProbe(1.0)
                proxy.scrollTo(session.index, anchor: .top); page = session.index
                // 尺寸来回变（切后台系统截快照）时 LazyVStack 还按旧页高排着，上面那次会差「集数×页高差」；
                // 等新页高排完再对齐一次，否则当前集被挤出视口，只剩透明的邻页，整屏黑、菜单也点不到
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !pagerMoving else { return }
                    proxy.scrollTo(session.index, anchor: .top)
                }
            }
            // 回前台兜底：后台里那次对齐可能没生效，回来按当前页高重新对准当前集
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, !pagerMoving else { return }
                resizeGuard = Date().addingTimeInterval(0.8)
                holdPagerProbe(0.9)
                proxy.scrollTo(session.index, anchor: .top); page = session.index
                HGTrace.log("pager 回前台对齐 ep\(session.index + 1)")
            }
            .onChange(of: session.index) { _, i in if page != i { withAnimation(.easeInOut(duration: 0.3)) { page = i } } }
            // scrollPosition 的初值对 LazyVStack 不生效：首帧后显式滚到起始集
            .onAppear {
                holdPagerProbe(0.8)
                proxy.scrollTo(session.index, anchor: .top); page = session.index
            }
            .task(id: session.series.cover) {
                // 环境光：封面模糊一次，静止铺底
                coverArt = DYCoverArt.cached(session.series.coverURL)
                if coverArt == nil { coverArt = await DYCoverArt.load(session.series.coverURL) }
            }
            #if DEBUG
            // 真机自动化：每集播到 N 秒就上滑（走和手滑一样的 page 路径）
            .task {
                guard let n = Double(ProcessInfo.processInfo.environment["HG_DEMO_EPSWIPE"] ?? "") else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard session.position > n, session.hasNext else { continue }
                    withAnimation(.easeInOut(duration: 0.3)) { page = session.index + 1 }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            #endif
          }
        }
    }

    /// 转屏/回前台/首帧这类代码对齐时，先压住探针一会儿，免得把过渡位置当成用户落页
    private func holdPagerProbe(_ seconds: Double) {
        let until = Date().addingTimeInterval(seconds)
        if until > pagerProbeHoldUntil { pagerProbeHoldUntil = until }
    }

    /// 分页停稳后的真实页号（手指松开 + 惯性结束才上报）：
    /// iOS 17 的 scrollPosition 向上回滚不更新，会停在旧集 → 该页 opacity 0，全屏黑只剩声音。
    private func settlePager(_ idx: Int) {
        guard Date() >= pagerProbeHoldUntil, Date() >= resizeGuard, session.episodes.indices.contains(idx) else { return }
        if page != idx {
            page = idx                 // 走原有的 onChange 切集
            HGTrace.log("pager 落页 ep\(idx + 1)（scrollPosition 没跟上，补写）")
        } else if session.index != idx {
            session.go(to: idx)
            HGTrace.log("pager 落页 ep\(idx + 1)（page 相同但会话没跟上，补切集）")
        }
    }

    // MARK: 一页

    /// 首帧海报/接力帧的兜底计时（每次切到这一页就重新起算）：最多顶 1.8 秒就撤走，
    /// 免得某个陈旧的「显示就绪」标志、或重新挂载的画面层一直不上报 ready 时把画面永远糊住（有声无画）
    private func armPosterHold() {
        posterHoldToken += 1
        let token = posterHoldToken
        posterHold = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if posterHoldToken == token { posterHold = false }
        }
    }

    @ViewBuilder
    private func pageView(_ i: Int, _ ep: HGEpisode, size: CGSize) -> some View {
        let displayReady: Bool = session.isDisplayReady(i)
            || ((session.slot(for: i)).map { HGVideoLayer.wasShown($0.player, tag: ep.vid) } ?? false)
        // 兜底帧：这一集自己的首帧海报还没合成好 → 拿相邻集（多半是刚播的那集）已缓存的海报顶 0.1 秒。
        // 纯黑兜底就是刷视频时「闪一下」的来源：新页画面层还没出第一帧，这里却什么都没有。
        // 兜底帧顺序重排 + 亮度过滤：海报是「第 0 秒抓的帧」，很多集开场本来是黑场，
        // 抓到的那张本身就是黑的 —— 拿出来顶结果照样一片黑。所以先挑「不黑」的那张。
        let _ = keepStillLater(displayReady: displayReady, ep: ep)
        // DouDuo（同源抖音壳）的做法：首帧出来前盖「封面图」（网格里早就缓存过，立刻就有），
        // 而不是本地抓帧——抓帧要么慢、要么抓到淡入黑场。这里封面已由 DYCoverArt 缓存，同步可取。
        let coverStill: UIImage? = coverArt ?? DYCoverArt.cached(session.series.coverURL)
        let fallbackStill: UIImage? = [session.lastStill,
                                       coverStill,
                                       session.posters[ep.vid],
                                       i > 0 ? session.posters[session.episodes[i - 1].vid] : nil]
            .compactMap { $0 }
            .first { !HGShot.isBlack($0) }
        /// 转圈条件：AVPlayer 在等数据，或画面还没出第一帧
        func needsSpinner(displayReady: Bool, p: AVPlayer) -> Bool {
            p.reasonForWaitingToPlay != nil || !displayReady
        }
        return ZStack {
            Color.black
            // DouDuo 同款：有播放器的页（当前集 / 预备好的下一集 / 刚滑走的上一集）各自挂着自己的环境光和画面层，
            // 这一块不放在「是不是当前集」的分支里——切集时视图身份不变，滑动途中不拆不装、不重新淡入
            if let s = session.slot(for: i) {
                HGVideoLayer(player: s.player, fillWidth: fillWidth, pip: session.pip, container: size,
                             isCurrent: i == session.index,
                             onReadyForDisplay: { [session, p = s.player, tag = ep.vid] in session.setDisplayReady($0, for: p, tag: tag) },
                             onShift: { dx in if leftShift[ep.vid] != dx { leftShift[ep.vid] = dx } },
                             readyTag: ep.vid)
                    .offset(x: leftShift[ep.vid] ?? 0)
                    .clipped()
            } else if let poster = session.posters[ep.vid], ambientLevel > 0, let seed = coverArt ?? session.ambientSeeds[ep.vid] {
                Image(uiImage: seed).resizable().scaledToFill()
                    .frame(width: size.width, height: size.height).clipped()
                    .overlay(Color.black.opacity(Double(ambientLevel) / 100))
                    .ignoresSafeArea().allowsHitTesting(false)
                    .overlay { posterView(poster, size: size).allowsHitTesting(false) }
            }
            // 画面层还没出第一帧：用它自己的首帧海报（没有就用切换前抓下来的上一帧）一直顶住，
            // 等真画面就绪再淡出。原来这里是「先露一帧海报 → 立刻藏起来 → 2 秒后再冒出来」，
            // 切换视频时看到的那一下「跳」就是它。
            if !pausedByUser, let still = fallbackStill ?? handoff {
                posterView(still, size: size)
                    .opacity(posterHold || !displayReady ? 1 : 0)
                    .animation(.easeOut(duration: 0.25), value: displayReady)
                    .animation(.easeOut(duration: 0.25), value: posterHold)
                    .onAppear { if !displayReady { armPosterHold() } }
                    .onChange(of: displayReady) { _, ready in if ready { posterHold = false } }
                    .allowsHitTesting(false)
            } else if !displayReady,
                      !((session.slot(for: i)).map { HGVideoLayer.isShowing($0.player, tag: ep.vid) } ?? false) {
                if let poster = fallbackStill {
                    posterView(poster, size: size).allowsHitTesting(false)
                } else {
                    // 没有首帧海报时，宁可黑屏也别盖 blur 封面——封面图上印着剧名/宣传语，
                    // 切换瞬间闪一下就像插了一条广告（mod34 之后仍能看到）。
                    Color.black.opacity(0.92).allowsHitTesting(false)
                    if i != session.index {
                        Text("第 \(ep.number) 集").font(.headline).foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
            if i == session.index {
                // 沉浸式只藏菜单，弹幕照常
                if danmakuOn && (!consoleShown || !danmakuInConsole) {
                    HGDanmakuHost(session: session, topInset: safeTop, fullPane: consoleShown)
                }
                PlayerGestureView(
                    onSingleTap: { session.togglePlay() },
                    onDoubleTap: { _, _ in doubleTapLike() },
                    onLongPress: { pressing in session.setBoost(pressing) },
                    onLongPressLock: { session.lockBoost(); flash("已锁定 2× 倍速") },
                    onLongPressUnlock: { session.unlockBoost(); flash("已解锁") },
                    onSeekBegan: { seekAnchor = session.position; seekPreview = session.position; seeking = true },
                    onSeekChanged: { dx, w in
                        seekPreview = max(0, min(session.duration, seekAnchor + dx / max(w, 1) * session.duration * 0.9))
                        session.requestPreview(seekPreview)
                    },
                    onSeekEnded: { if seeking { session.seek(to: seekPreview); seeking = false; session.endPreview() } },
                    onEdgeChanged: { if feed == nil { edgeOffset = $0 } },
                    onEdgeEnded: { dx, v, w in
                        if feed == nil, dx > w * 0.3 || v > 800 { dismiss() } else { withAnimation(.spring(duration: 0.25)) { edgeOffset = 0 } }
                    },
                    verticalFirst: true,
                    onPinchBegan: {},
                    // 捏合只切铺满 / 完整画面，画面不跟着手指放大（DouDuo 同款）
                    onPinchChanged: { _ in },
                    onPinchEnded: { s in
                        let want: Bool? = s > 1.12 ? true : (s < 0.9 ? false : nil)
                        guard let want, want != fillWidth else { return }
                        withAnimation(.easeOut(duration: 0.25)) { fillWidth = want }
                        userScale = 1
                        flash(want ? "铺满全屏" : "完整画面")
                    },
                    onPinchCancelled: { pinchScale = 1 },
                    onTwoFingerSwipeLeft: { openAllEpisodes() },
                    onTwoFingerSwipeRight: { HGGestureHint.markUsed(); goBack() },
                    onTwoFingerSwipeUp: { runTwoFinger(twoUp) },
                    onTwoFingerSwipeDown: { runTwoFinger(twoDown) })
                    .modifier(HGSurfaceA11y(session: session, current: page == i, number: ep.number))
                if heartBurst { Image(systemName: "heart.fill").font(.system(size: 96)).foregroundStyle(HGTheme.accent).transition(.scale.combined(with: .opacity)).allowsHitTesting(false) }
                if pausedByUser {
                    Image(systemName: "play.fill").font(.system(size: 54)).foregroundStyle(.white.opacity(0.75)).allowsHitTesting(false)
                }
                if session.boosting || (session.lockedBoost && !lockBadgeExpired) { boostBadge }
                if seeking && !consoleShown { seekOverlay }
                statusOverlay
                if feed == nil { chromeLayer(ep) }   // 横屏评论从右滑出时，视频缩到左边，菜单栏仍贴视频右侧
            }
        }
        .overlay {
            if i == session.index, needsSpinner(displayReady: displayReady, p: session.player) {
                ProgressView().tint(.white).scaleEffect(1.3)
                    .padding(11)
                    .background(Circle().fill(Color.black.opacity(0.34)))
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        // 每次切到这一页都重新起算「占位图最多顶 1.8 秒」的计时。以前只在第一次出现时算过一次，
        // 第二部起 posterHold 永远是 false，占位图直接不显示 —— 切换时就是黑底 + 糊封面闪一下
        .onChange(of: i == session.index, initial: true) { _, isCurrent in
            if isCurrent { armPosterHold() }
        }
        // 推荐页：菜单栏不画在这一页里（页会跟着手指滑）——交给推荐页，画在滚动视图外面的固定层（DouDuo DYActiveVideoActionsKey 同款）
        .preference(key: HGFeedChromeKey.self,
                    value: feed != nil && i == session.index ? HGFeedChrome(id: ep.vid, size: size, view: AnyView(chromeLayer(ep)), bare: clean || (minimal && !pausedByUser)) : nil)
    }

    /// 用户自己点了暂停（加载中 / 出错 / 拖进度时不算）
    private var pausedByUser: Bool { session.userPaused && session.status == nil && session.failed == nil && !seeking }

    @ViewBuilder private func chromeLayer(_ ep: HGEpisode) -> some View {
        // 沉浸式：什么都不画；单击暂停会退出沉浸、整套菜单回来
        if clean { EmptyView() } else if consoleShown { consoleTitle(ep) } else { chrome(ep) }
    }

    private func posterView(_ img: UIImage, size: CGSize) -> some View {
        let fill = DYVideoFit.presentation(fillWidth: fillWidth, videoAspect: img.size.width / max(img.size.height, 1),
                                           screenAspect: size.width / max(size.height, 1)) == .aspectFill
        HGTrace.once("poster \(ObjectIdentifier(img).hashValue % 10000) \(fill ? "FILL" : "FIT") img=\(Int(img.size.width))x\(Int(img.size.height)) page=\(Int(size.width))x\(Int(size.height))")
        let left = !fill && DYDuoMetrics.isDuoHardware && DYDuoMetrics.hingeClosedNow
            && size.height > size.width && img.size.width < img.size.height
        return Image(uiImage: img).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            .frame(width: size.width, height: size.height, alignment: left ? .leading : .center).clipped()
            .accessibilityIdentifier("hg.player.poster")
    }

    // MARK: 叠加层

    private var safeTop: CGFloat {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.safeAreaInsets.top ?? 47
    }

    /// DouDuo 默认模式布局：左下信息、右侧玻璃按钮栏底部对齐，左右 12pt，底部给进度条留位；返回键是玻璃圆。
    private func chrome(_ ep: HGEpisode) -> some View {
        // 横屏（宽 > 高）：返回键并到右侧菜单栏最上面（跟首页右侧胶囊一个位置逻辑）
        let wide = isLandscapeWindow
        // 返回键放到右侧菜单栏最上面：推荐页、完整播放页，外屏 / 展开、横竖屏一律这样
        let backOnRail = true
        _ = wide
        // 极简：菜单栏不变；标题平时隐藏（暂停 / 按住返回键时显示），进度条画成返回键外圈
        let paused = pausedByUser
        let showInfo = !minimal || peek || paused
        return ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if !backOnRail { backButton }
                    Spacer()
                    if let notice = session.danmakuNotice, danmakuOn {
                        Text(notice).font(.caption2).foregroundStyle(DDMedia.onMediaSecondary).ddMediaLabelShadow()
                    }
                }
                .padding(.horizontal, DDMedia.chromeSidePadding).padding(.top, safeTop)
                Spacer()
            }
            // DouDuo TikTok 概念版：剧名 + 底部一排撑到胶囊左边（只给胶囊让位：胶囊外沿 + 8 缝），
            // 离底 max(安全区 − 12, 12)；没有底部进度条，进度画在胶囊玻璃边上
            VStack(alignment: .leading, spacing: DYTikTokBar.gapAboveBar) {
                if showInfo { info(ep).transition(.opacity).accessibilityIdentifier("hg.player.info") }
                tikTokBar
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, DDMedia.chromeSidePadding + islandDodge.leading)
            .padding(.trailing, DDMedia.chromeSidePadding + islandDodge.trailing)
            .padding(.bottom, max(safeBottom - 12, 12) + (capsuleOn ? HGNavMetrics.width + 10 : 0))
            // 「更多」开着：点菜单以外任何地方都收起（这一下只收菜单，不传给视频）
            if navMoreOpen {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation(.easeIn(duration: 0.16)) { navMoreOpen = false } }
                    .simultaneousGesture(DragGesture(minimumDistance: 8).onEnded { _ in
                        withAnimation(.easeIn(duration: 0.16)) { navMoreOpen = false }
                    })
                    .accessibilityIdentifier("hg.nav.more.dismiss")
            }
            // 胶囊：所有页面同一个固定位置
            navCapsule
        }
        .foregroundStyle(.white)
        .animation(.easeOut(duration: 0.15), value: showInfo)
    }

    /// 直板机横屏时灵动岛在哪一侧，就让那一侧的菜单栏 / 剧名往里收：离灵动岛外沿再空 8pt。
    /// 播放层整页忽略安全区，所以要自己躲；Duo（前摄是小圆、外屏不横放）和竖屏不动
    private var islandDodge: (leading: CGFloat, trailing: CGFloat) {
        guard !DYDuoMetrics.isDuoHardware, isLandscapeWindow,
              let win = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow,
              let island = HGCameraCutout.islandInWindow() else { return (0, 0) }
        let w = win.bounds.width
        // 胶囊改成浮在底部，灵动岛只需让开自己的宽度，不再按右侧栏算
        if island.midX > w / 2 {
            return (0, max(0, w - island.minX + 8 - DDMedia.chromeSidePadding))
        } else {
            return (max(0, island.maxX + 8 - DDMedia.chromeSidePadding), 0)
        }
    }

    /// 菜单栏顶边离屏幕上沿至少多少。Duo 外屏竖屏真机实测：窗口安全区顶读出来是 0，
    /// 右上信号 / 时间 / 电量胶囊实际占到 y≈120pt（截图 360px ÷ 3）→ 栏顶压到 168pt 以下，留 ~48pt 空隙；
    /// 内屏 / 普通 iPhone 信号在安全区里，安全区下再空 16 就够
    private var statusClearance: CGFloat {
        guard DYDuoMetrics.isDuoHardware,
              let w = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.bounds.size,
              w.width < 600 else { return 16 }
        // 信号圈下缘 ≈159pt，栏顶 168 只空 9pt 太挤 → 栏顶压到 192（空 ~33pt）
        return w.width < w.height ? 180 : 16
    }

    /// 菜单栏整列的自然高度（DDActionRail 的数值：每格有字 50 / 无字 36，格距 9，胶囊上下 8，胶囊到「更多」12，「更多」50）
    private func railFit(backOnRail: Bool) -> (bottom: CGFloat, scale: CGFloat) {
        let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.bounds.size ?? .zero
        // 下胶囊（几格 × 36 + 上下 4）+ 底部 TikTok 一排
        var natural = HGNavMetrics.height(items: navEntries.count + 1)
        natural += DYTikTokBar.rowHeight + DYTikTokBar.gapAboveBar
        _ = backOnRail
        // 栏下面固定要留的：进度条那 36 + 底部安全区；
        // 栏上面要躲开右上角的信号 / 时间圈：顶部安全区再加 16pt 间隙（外屏的信号圈比安全区还往下伸）
        let below = max(safeBottom, 18) + 36
        let above = max(safeTop, 12) + statusClearance
        let room = window.height - below - above
        // 栏底空白 36（外屏）。内屏：栏底离屏幕下沿的距离直接照抄外屏实际算出来的那个数，
        // 合上 / 展开菜单栏落在同一高度（以前内屏走自己的安全区 + 8，比外屏高一截）
        var gap: CGFloat = 0
        if hSize == .regular, false {
            // 可以是负数（内屏底部安全区比外屏大时往下压），最多压到进度条上方 12pt
            gap = max(-24, HGRailAnchor.outerBottom - below)
        }
        guard window.height > 0 else { return (gap, 1) }
        let result: (bottom: CGFloat, scale: CGFloat)
        if room >= natural + gap {
            result = (gap, 1)
        } else {
            let bottom = max(hSize == .regular ? -24 : 8, min(gap, room - natural))
            result = (bottom, min(1, max(0.6, (room - bottom) / natural)))
        }
        if hSize == .compact, window.width < 600 { HGRailAnchor.outerBottom = below + result.bottom }
        return result
    }

    /// 系统右侧栏宽（横屏时状态栏竖在右边）：全屏播放层读到的安全区为 0，只能读窗口（DouDuo systemColumnInset 同款）
    private var systemColumnInset: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows).first(where: \.isKeyWindow)?.safeAreaInsets.right ?? 0
    }

    /// 胶囊宽度（DDActionRail：外屏 50 / 展开 54）
    /// 内屏（regular）不再按内屏标签栏放大：统一用外屏的胶囊宽
    private var railCapsuleWidth: CGFloat { hSize == .regular ? HGTabBarMetrics.compactWidth : (tabCapsule?.width ?? DDMedia.railWidthCompact) }
    /// 首页系统标签栏胶囊（同一窗口尺寸下量到的）：右侧栏照它的宽度和中线
    private var tabCapsule: CGRect? {
        guard let w = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.bounds.size else { return nil }
        return HGTabBarMetrics.capsule(for: w)
    }

    private var outerPortrait: Bool {
        guard DYDuoMetrics.isDuoHardware,
              let w = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.bounds.size else { return false }
        return w.width < 600 && w.width < w.height
    }

    private var isLandscapeWindow: Bool {
        guard let w = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.bounds.size else { return false }
        return w.width > w.height
    }

    @ViewBuilder private var backButton: some View {
        if minimal { ringBackButton } else {
            Button { goBack() } label: {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: railCapsuleWidth, height: railCapsuleWidth)
                    .contentShape(Circle())
                    .ddMediaGlassCircle()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hg.player.close")
        }
    }

    private func goBack() { if let feed { feed.back() } else { dismiss() } }

    /// 极简返回键：DouDuo 极简入口同款——外圈是视频进度（环 50pt、线宽 3.2、底轨 22%，12 点顺时针，拖进度变粗）；
    /// 单击返回，按住显示标题、松手消失
    private var ringBackButton: some View {
        // 外径跟下面胶囊同宽
        let d: CGFloat = railCapsuleWidth, lw: CGFloat = 3
        return ZStack {
            Image(systemName: "chevron.backward")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: d - lw * 2, height: d - lw * 2)
                .ddMediaGlassCircle()
            Circle().stroke(.white.opacity(0.22), lineWidth: lw).padding(lw / 2)
            HGProgressRing(session: session, seeking: seeking, seekPreview: seekPreview, lineWidth: lw)
        }
        .frame(width: d, height: d)
        .contentShape(Circle())
        .modifier(DDPressHold(threshold: 0.35, onPressChanged: { pressing in
            withAnimation(.easeOut(duration: pressing ? 0.1 : 0.15)) { peek = pressing }
        }, onTap: { goBack() }))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("返回")
        .accessibilityIdentifier("hg.player.close")
        .accessibilityAction { goBack() }
    }

    /// 第 5 集以后：评论按钮旁边弹一个小气泡，2.5 秒自动收
    private func showCommentTip() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        commentTipTask?.cancel()
        withAnimation(.snappy) { commentTip = true }
        commentTipTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { commentTip = false }
        }
    }

    /// 评论按钮左侧的提示气泡（锚在菜单栏上，跟着栏走：视频上 / 操作台右栏都适用）
    private var commentTipBubble: some View {
        Text("第 \(HGCommentPolicy.publicEpisodes) 集以后的评论，目前不支持观看")
            .font(.caption.weight(.medium)).foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .ddMediaGlassCapsule()
            .fixedSize()
            .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
            .accessibilityIdentifier("hg.comments.lockedTip")
    }

    /// 桌面姿态：控制面板呼出时视频左上角显示剧名 + 第几集 · 时长，跟面板一起收
    @ViewBuilder private func consoleTitle(_ ep: HGEpisode) -> some View {
        if consoleControls {
            VStack(alignment: .leading, spacing: 3) {
                Text(session.series.series_title).font(.headline).lineLimit(1)
                Text("第\(ep.number)集" + (session.duration > 0 ? " | \(Int((session.duration / 60).rounded(.up)))分钟" : ""))
                    .font(.caption).foregroundStyle(.white.opacity(0.8))
            }
            .foregroundStyle(.white)
            .ddMediaLabelShadow()
            .padding(.leading, 16).padding(.top, max(safeTop, 12))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityIdentifier("hg.console.title")
        }
    }

    /// 桌面姿态操作台右侧竖栏：返回键在上，下面就是视频上那根 DouDuo 菜单栏
    private var consoleColumn: some View {
        VStack(spacing: 12) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.backward").font(.title2.weight(.medium)).foregroundStyle(.white)
                    .frame(width: 44, height: 44).contentShape(Circle()).ddMediaGlassCircle()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hg.player.close")
            rail
        }
        .environment(\.horizontalSizeClass, .compact)
    }

    /// 评论占一侧时视频上只留返回键（DouDuo：评论打开 / 常驻时按钮栏直接隐藏）
    private var paneChrome: some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.backward").font(.title2.weight(.medium)).foregroundStyle(.white)
                        .frame(width: 44, height: 44).contentShape(Circle()).ddMediaGlassCircle()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hg.player.close")
                Spacer()
            }
            .padding(.horizontal, DDMedia.chromeSidePadding).padding(.top, safeTop)
            Spacer()
            if !consoleShown { progressBar.padding(.bottom, capsuleOn ? HGNavMetrics.width + 16 : 12) }
        }
    }

    /// 底部安全区：用播放层自己量到的（DouDuo 同款，读整个窗口的在展开横屏会偏大、把菜单栏抬高）
    /// 外屏竖屏保持原来的：读窗口
    private var safeBottom: CGFloat {
        outerPortrait ? ((UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.safeAreaInsets.bottom ?? 34) : layerInsets.bottom
    }

    /// 左下信息：剧名（加粗）+ 集数 / 播放量（次要色），DouDuo 信息区同款字号与阴影
    private func info(_ ep: HGEpisode) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(session.series.series_title).font(.subheadline.weight(.semibold)).lineLimit(1)
            HStack(spacing: 8) {
                Text(feed == nil ? "第 \(ep.number) 集 · 共 \(session.episodes.count) 集" : "推荐 · 第 \(ep.number) 集")
                if let plays = session.stats?.plays { Text("\(DDMedia.count(plays))次播放") }
            }
            .font(.subheadline).foregroundStyle(DDMedia.onMediaSecondary)
            if let d = session.series.description, !d.isEmpty {
                Text(d).font(.subheadline).foregroundStyle(.white).lineLimit(2)
            }
        }
        .ddMediaLabelShadow()
    }

    /// DouDuo 同款右侧栏：玻璃胶囊（点赞 / 评论 / 收藏）+ 玻璃圆「更多」（铺满在更多里）
    // MARK: 下胶囊（DouDuo 概念模式）

    /// 胶囊 5 格跟首页同一根：首页 / 推荐 / 搜索 / 我的 / 更多
    /// 出画后 0.8 秒再存一帧当接力帧：132 之前是「一出画立刻抓」，
    /// 那十几毫秒正好压在最开始那几帧上（开头顿一下的来源），挪到后面去。
    private func keepStillLater(displayReady: Bool, ep: HGEpisode) {
        guard displayReady, session.lastStillTag != ep.vid else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard session.lastStillTag != ep.vid else { return }
            if let shot = session.grabHoldFrame() {
                session.lastStill = shot
                session.lastStillTag = ep.vid
            }
        }
    }

    /// 跟详情页红色「播放」按钮同一件事：拿整部剧的集数，从当前这集开播
    private func playWholeSeries() {
        let base = session.series
        let cur = session.episode
        let seed = session.episodes
        Task { @MainActor in
            var eps = seed
            if let d = try? await HGAPI.detail(base.series_id), !d.episodes.isEmpty { eps = d.episodes }
            guard !eps.isEmpty else { return }
            let idx = eps.firstIndex(where: { $0.vid == cur.vid }) ?? 0
            HGRootRouter.shared.player = HGPlayerRequest(series: base, episodes: eps, index: idx, startAt: 0)
        }
    }

    private var navEntries: [HGNavEntry] {
        // 整剧播放页（从详情页红色「播放」进来的独立播放器）：胶囊只留「更多」
        // 推荐/真人剧/漫剧 这些 feed 页照旧保留全部按钮
        if feed == nil { return [] }
        var e = HGRootTab.navOrder.map { t in
            HGNavEntry(id: "tab.\(t)", title: t.navTitle, icon: t.navIcon, selected: feed != nil && t == .feed) {
                if feed != nil && t == .feed { return }
                HGRootRouter.shared.go(t)
                if feed == nil { dismiss() }
            }
        }
        // 胶囊最右边：跟「为你推荐」缩略图上那颗一样的白圈播放键，点了播整部（进选集/全集界面）
        e.append(HGNavEntry(id: "play", title: "播放全集", icon: "play.circle") {
            playWholeSeries()
        })
        return e
    }

    private var playerQuickEntries: [HGNavEntry] {
        var e: [HGNavEntry] = [
            HGNavEntry(id: "episodes", title: feed == nil ? "选集" : "看全集", icon: "list.number") { openAllEpisodes() },
            HGNavEntry(id: "immersive", title: "沉浸式",
                       icon: immersiveOn ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                       selected: immersiveOn) { toggleImmersive() },
            HGNavEntry(id: "fill", title: fillWidth ? "完整画面" : "铺满全屏",
                       icon: fillWidth ? "rectangle.arrowtriangle.2.inward" : "rectangle.arrowtriangle.2.outward",
                       selected: fillWidth) { fillWidth.toggle(); userScale = 1; flash(fillWidth ? "铺满：开" : "完整画面") },
        ]
        e.append(HGNavEntry(id: "tv", title: cast.active ? "停止投屏" : "投到电视", icon: "tv", selected: cast.active) {
            if cast.active { stopCast() } else { castToTV() }
        })
        // 最右边那颗红播放键：播放 / 暂停当前视频
        return e
    }

    private var navMoreItems: [HGNavMoreItem] {
        var m: [HGNavMoreItem] = playerQuickEntries.map { e in
            HGNavMoreItem(id: "hg.more.\(e.id)", title: e.title, icon: e.icon, isOn: e.id == "episodes" ? nil : e.selected, action: e.action)
        }
        m += [
            HGNavMoreItem(id: "hg.more.quality", title: quality == .auto ? "清晰度" : quality.title, icon: "sparkles.tv") { openMoreSheet(.quality) },
            HGNavMoreItem(id: "hg.more.rate", title: session.rate == 1 ? "倍速" : String(format: "%g×", session.rate),
                          icon: "gauge.with.dots.needle.33percent", isOn: session.rate != 1) { openMoreSheet(.rate) },
            HGNavMoreItem(id: "hg.more.danmaku", title: danmakuOn ? "弹幕" : "弹幕关",
                          icon: danmakuOn ? "captions.bubble.fill" : "captions.bubble", isOn: danmakuOn) { toggleDanmaku() },
            HGNavMoreItem(id: "hg.more.minimal", title: minimal ? "退出极简" : "极简模式", icon: "rectangle", isOn: minimal) {
                withAnimation(.easeOut(duration: 0.2)) { minimal.toggle() }
                flash(minimal ? "极简模式：暂停时显示详情" : "已退出极简")
            },
        ]
        if session.pip.supported {
            m.append(HGNavMoreItem(id: "hg.more.pip", title: "画中画", icon: "pip.enter") { session.pip.start() })
        }
        if UIDevice.current.userInterfaceIdiom == .phone {
            let wide = isLandscapeWindow
            m.append(HGNavMoreItem(id: "hg.more.rotate", title: wide ? "竖屏" : "横屏", icon: "rotate.right") { setOrientation(landscape: !wide) })
        }
        m.append(HGNavMoreItem(id: "hg.more.pin", title: capsulePinned ? "已固定" : "固定胶囊",
                               icon: capsulePinned ? "pin.fill" : "pin", isOn: capsulePinned) {
            capsulePinned.toggle()
            flash(capsulePinned ? "胶囊已固定，长按不再拖动" : "胶囊可长按拖动")
        })
        m.append(HGNavMoreItem(id: "hg.more.settings", title: "设置", icon: "gearshape") {
            HGRootRouter.shared.settings = true
        })
        if feed == nil { m.append(HGNavMoreItem(id: "hg.more.back", title: "返回", icon: "chevron.backward") { goBack() }) }
        return m
    }

    private var navCapsule: some View {
        HGNavCapsule(entries: navEntries, moreItems: navMoreItems, moreOpen: $navMoreOpen, playerStyle: feed == nil,
                     title: session.title, onLeft: capsuleLeft,
                     progress: { [session] in session.duration > 0 ? session.position / session.duration : 0 },
                     seeking: seeking)
            .overlay(alignment: .topLeading) {
                if commentTip {
                    commentTipBubble
                        .frame(width: 0, height: 34, alignment: .trailing)
                        .offset(x: -10, y: -40)
                }
            }
            .modifier(HGNavPlaced(onLeft: capsuleLeft))
                }

    /// 底部 TikTok 一排：点赞 / 评论 / 收藏 / 选集
    private var tikTokBar: some View {
        let fav = library.isFavorite(session.series.id)
        let liked = library.isLiked(session.episode.vid)
        let stat = session.episodeStat
        let locked = session.episode.number > HGCommentPolicy.publicEpisodes
        return HStack(spacing: 0) {
            if session.series.source == .hongguo {
                DYTikTokBarButton(icon: "heart.fill",
                                  text: HGRailMemo.text("likes", stat?.likes.map { DDMedia.count($0 + (liked ? 1 : 0)) }) ?? "点赞",
                                  tint: liked ? DDMedia.danger : .white, id: "hg.rail.likes", name: "点赞") { toggleLike() }
                DYTikTokBarButton(icon: "ellipsis.bubble.fill",
                                  text: HGRailMemo.text("comments", stat?.comments.map(DDMedia.count)) ?? "评论",
                                  tint: locked ? .white.opacity(0.45) : .white, id: "hg.rail.comments", name: "评论") {
                    if locked { showCommentTip() } else { showComments = true }
                }
            }
            DYTikTokBarButton(icon: "star.fill",
                              text: HGRailMemo.text("favorite", session.stats?.follows.map { DDMedia.count($0 + (fav ? 1 : 0)) }) ?? "收藏",
                              tint: fav ? DDMedia.warning : .white, id: "hg.rail.favorite", name: "收藏") { library.toggleFavorite(session.series) }
            DYTikTokBarButton(icon: "square.stack.fill", text: "第\(session.episode.number)集",
                              tint: .white, id: "hg.rail.episodes", name: "选集") { openAllEpisodes() }
        }
        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hg.rail")
        .accessibilityValue(fav ? "已收藏" : "未收藏")
    }

    private func openMoreSheet(_ sub: MoreSub) {
        moreSub = sub
        showMore = true
    }

    private func runTwoFinger(_ raw: String) {
        switch HGTwoFingerChoice(rawValue: raw) ?? .none {
        case .more:
            // 沉浸着先把菜单放出来，再弹「更多」
            if clean { cleanTask?.cancel(); cleanTask = nil; withAnimation(.easeOut(duration: 0.2)) { clean = false } }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.55)) { navMoreOpen.toggle() }
        case .immersive: navMoreOpen = false; toggleConsoleImmersive()
        case .episodes: openAllEpisodes()
        case .none: break
        }
    }

    private var rail: some View {
        let fav = library.isFavorite(session.series.id)
        let liked = library.isLiked(session.episode.vid)
        let stat = session.episodeStat
        var items: [DDActionRail.Item] = []
        if session.series.source == .hongguo {
            items.append(.init(id: "hg.rail.likes", icon: liked ? "heart.fill" : "heart",
                               text: HGRailMemo.text("likes", stat?.likes.map { DDMedia.count($0 + (liked ? 1 : 0)) }),
                               tint: liked ? DDMedia.danger : .white, reservesText: true) { toggleLike() })
            let locked = session.episode.number > HGCommentPolicy.publicEpisodes
            items.append(.init(id: "hg.rail.comments", icon: "ellipsis.bubble",
                               text: HGRailMemo.text("comments", stat?.comments.map(DDMedia.count)),
                               tint: locked ? .white.opacity(0.45) : .white, reservesText: true) {
                if locked { showCommentTip() } else { showComments = true }
            })
        }
        items.append(.init(id: "hg.rail.favorite", icon: fav ? "star.fill" : "star",
                           text: HGRailMemo.text("favorite", session.stats?.follows.map { DDMedia.count($0 + (fav ? 1 : 0)) }),
                           tint: fav ? DDMedia.warning : .white, reservesText: true) { library.toggleFavorite(session.series) })
        // 收藏下面：沉浸式（开着时图标换成「收拢」，再点一下关掉）
        items.append(.init(id: "hg.rail.immersive",
                           icon: immersiveOn ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           text: "沉浸式", glyphScale: 0.72) { toggleImmersive() })
        // 铺满按钮从右侧栏挪进「更多」（hg.more.fill）；双指捏合照样能切
        return DDActionRail(items: items, width: railCapsuleWidth) { showMore = true }
            .overlay(alignment: .topLeading) {
                if commentTip {
                    // 宽 0 + 右对齐：气泡从栏左边缘往左长，不会出屏
                    commentTipBubble
                        .frame(width: 0, height: 34, alignment: .trailing)
                        .offset(x: -10, y: 92 - 17)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("hg.rail")
            .accessibilityValue(fav ? "已收藏" : "未收藏")
    }

    /// 「更多」面板：
    /// 顶部让开拖动条；内容限宽 560 居中；功能格用自适应列（宽屏不再被拉散）；
    /// 下面是倍速、弹幕（密度 / 透明度 / 字号）两组，统一「标签在左、选项在右」；放不下就滚动。
    private var moreSheet: some View {
        GeometryReader { g in
        // 内容宽：面板宽减两侧 20，最宽 600（展开横屏不铺散）；功能格按宽度分列（每格 ≥70）、等分铺满
        // 外屏右侧有系统状态栏列，安全区会把内容往左挤、右边空一截——面板在它下面，横向忽略安全区
        let w = min(g.size.width - 40, 600)
        let cols = max(4, min(7, Int(w / 70)))
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(session.title).font(.headline).lineLimit(1).foregroundStyle(HGTheme.textPrimary)
                // 跟桌面触控板同一套：第一行 点赞 / 评论 / 收藏；第二行功能键；清晰度 / 倍速 / 弹幕是按钮，点开在下面展开选项
                HStack(spacing: 8) { socialItems }.frame(height: 50)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), alignment: .leading, spacing: 14) {
                    moreItem("list.number", feed == nil ? "选集" : "看全集", id: "hg.more.episodes") {
                        showMore = false
                        if let feed { feed.openSeries(session.position) } else { showEpisodes = true }
                    }
                    moreItem("sparkles.tv", quality == .auto ? "清晰度" : quality.title, on: moreSub == .quality, id: "hg.more.quality") { toggleMoreSub(.quality) }
                    moreItem("gauge.with.dots.needle.33percent", session.rate == 1 ? "倍速" : String(format: "%g×", session.rate),
                             on: moreSub == .rate, id: "hg.more.rate") { toggleMoreSub(.rate) }
                    moreItem(danmakuOn ? "captions.bubble.fill" : "captions.bubble", danmakuOn ? "弹幕" : "弹幕关",
                             on: danmakuOn, id: "hg.more.danmaku") {
                        showMore = false
                        toggleDanmaku()
                    }
                    moreItem(fillWidth ? "rectangle.arrowtriangle.2.inward" : "rectangle.arrowtriangle.2.outward",
                             fillWidth ? "完整画面" : "铺满全屏", id: "hg.more.fill") {
                        showMore = false
                        fillWidth.toggle(); userScale = 1
                        flash(fillWidth ? "铺满：开" : "完整画面")
                    }
                    moreItem("arrow.up.left.and.arrow.down.right.rectangle", "沉浸式", on: immersiveOn, id: "hg.more.clean") {
                        toggleImmersive()
                    }
                    moreItem("rectangle", minimal ? "退出极简" : "极简模式", on: minimal, id: "hg.more.minimal") {
                        showMore = false
                        withAnimation(.easeOut(duration: 0.2)) { minimal.toggle() }
                        flash(minimal ? "极简模式：按住返回键看标题，暂停时显示详情" : "已退出极简")
                    }
                    moreItem("tv", cast.active ? "停止投屏" : "投到电视", on: cast.active, id: "hg.more.tv") {
                        showMore = false
                        if cast.active { stopCast() } else { castToTV() }
                    }
                    if session.pip.supported {
                        moreItem("pip.enter", "画中画", id: "hg.more.pip") { showMore = false; session.pip.start() }
                    }
                    // Duo 也给：平时跟重力感应转，这里点了锁定横屏，再点「竖屏」解锁回竖屏
                    if UIDevice.current.userInterfaceIdiom == .phone {
                        let wide = isLandscapeWindow
                        moreItem("rotate.right", wide ? "竖屏" : "横屏", id: "hg.more.rotate") {
                            showMore = false
                            setOrientation(landscape: !wide)
                        }
                    }
                }
                Button { toggleMoreSub(.danmaku) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 11, weight: .semibold))
                        Text("弹幕设置").font(.caption)
                        Image(systemName: moreSub == .danmaku ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(HGTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hg.more.danmakuSettings")
                if let moreSub {
                    VStack(alignment: .leading, spacing: 10) {
                        switch moreSub {
                        case .quality:
                            HStack {
                                sheetGroup("清晰度")
                                Spacer()
                                Text(qualityNote).font(.caption).foregroundStyle(HGTheme.textSecondary)
                                    .accessibilityIdentifier("hg.more.quality.now")
                                    .accessibilityValue(session.availableTiers.map(String.init).joined(separator: ","))
                            }
                            HStack(spacing: 6) {
                                ForEach(HGQuality.allCases) { q in
                                    sheetPill(q.title, on: quality == q, id: "hg.more.quality.\(q.title)") {
                                        session.setQuality(q)   // 先换（它要比较新旧设置），界面的 @AppStorage 跟着同一个键刷新
                                        if q != .auto, let w = HGQuality.pick(tiers: session.availableTiers, pref: q), w != q.rawValue {
                                            flash("本集没有 \(q.title)，用 \(w)P")
                                        }
                                    }
                                }
                            }
                        case .rate:
                            sheetGroup("倍速")
                            HStack(spacing: 6) {
                                ForEach(Self.rates, id: \.self) { r in
                                    sheetPill(String(format: "%g×", r), on: r == session.rate, id: "hg.more.rate.\(r)") { session.setRate(r) }
                                }
                            }
                        case .danmaku:
                            Toggle(isOn: $danmakuOn) { sheetGroup("弹幕") }
                                .tint(.green)
                                .accessibilityIdentifier("hg.more.danmaku.toggle")
                            Group {
                                optionRow("密度") {
                                    ForEach(DYDanmakuPolicy.Density.allCases) { d in
                                        sheetPill(d.title, on: danmakuDensity == d.rawValue, id: "hg.danmaku.density.\(d.rawValue)") { danmakuDensity = d.rawValue }
                                    }
                                }
                                optionRow("透明度") {
                                    ForEach(DYDanmakuStyle.opacities, id: \.value) { o in
                                        sheetPill(o.title, on: abs(danmakuOpacity - o.value) < 0.01, id: "hg.danmaku.opacity.\(Int(o.value * 100))") { danmakuOpacity = o.value }
                                    }
                                }
                                optionRow("字号") {
                                    ForEach(DYDanmakuStyle.fontSizes, id: \.size) { f in
                                        sheetPill(f.title, on: abs(danmakuFont - f.size) < 0.1, id: "hg.danmaku.font.\(Int(f.size))") { danmakuFont = f.size }
                                    }
                                }
                                optionRow("显示行数") {
                                    ForEach(DYDanmakuPolicy.lineOptions, id: \.value) { o in
                                        sheetPill(o.title, on: danmakuLines == o.value, id: "hg.danmaku.lines.\(o.value)") { danmakuLines = o.value }
                                    }
                                }
                                optionRow("显示位置") {
                                    ForEach(DYDanmakuPolicy.Placement.allCases) { p in
                                        sheetPill(p.title, on: danmakuPlacement == p.rawValue, id: "hg.danmaku.placement.\(p.rawValue)") { danmakuPlacement = p.rawValue }
                                    }
                                }
                            }
                            .disabled(!danmakuOn).opacity(danmakuOn ? 1 : 0.45)
                        }
                    }
                    .padding(12)
                    .hgGlassTile(on: false, radius: HGTheme.radius, solidWhenOn: false)
                    .transition(.opacity)
                    .accessibilityIdentifier("hg.more.sub")
                }
            }
            .frame(width: w, alignment: .leading)
            .padding(.top, 28)      // 让开系统拖动条
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        }
        .ignoresSafeArea(.container, edges: .horizontal)
        // 面板的玻璃底跟窗口外观走（白天是浅色玻璃），文字 / 选项块必须同一套外观，不能沿用播放页的强制深色
        .environment(\.colorScheme, HGAppearance.resolvedScheme(appearance))
        .accessibilityIdentifier("hg.more.sheet")
    }

    private func sheetGroup(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(HGTheme.textSecondary)
    }

    private func optionRow<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.footnote).foregroundStyle(HGTheme.textSecondary).frame(width: 62, alignment: .leading)
            content()
        }
    }

    private func sheetPill(_ title: String, on: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.footnote.weight(on ? .semibold : .regular).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 34)
                .hgGlassTile(on: on, radius: HGTheme.radiusSmall, solidWhenOn: true)
                .foregroundStyle(on ? HGTheme.tileOnText : HGTheme.textPrimary)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityValue(on ? "on" : "off")
    }

    /// 「更多」默认高度：标题 + 社交行 + 两排功能 ≈ 360；展开选项时可上拉到全屏
    private var moreSheetHeight: CGFloat {
        let h = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.bounds.height ?? 700
        return min(360, h * 0.8)
    }

    /// 「更多」第一行：点赞 / 评论 / 收藏（横排宽按钮，三个等分）
    @ViewBuilder private var socialItems: some View {
        let fav = library.isFavorite(session.series.id)
        let liked = library.isLiked(session.episode.vid)
        let stat = session.episodeStat
        if session.series.source == .hongguo {
            wideItem(liked ? "heart.fill" : "heart", stat?.likes.map { DDMedia.count($0 + (liked ? 1 : 0)) } ?? "点赞",
                     tint: liked ? HGTheme.accent : nil, id: "hg.more.like") { toggleLike() }
            let locked = session.episode.number > HGCommentPolicy.publicEpisodes
            wideItem("ellipsis.bubble", locked ? "评论" : (stat?.comments.map { DDMedia.count($0) } ?? "评论"),
                     id: "hg.more.comments") {
                if locked { flash("第 \(HGCommentPolicy.publicEpisodes) 集以后的评论，目前不支持观看") }
                else { showMore = false; showComments = true }
            }
        }
        wideItem(fav ? "star.fill" : "star", fav ? "已收藏" : "收藏", tint: fav ? .yellow : nil, id: "hg.more.favorite") {
            library.toggleFavorite(session.series)
        }
    }

    private func wideItem(_ icon: String, _ title: String, tint: Color? = nil, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 18, weight: .medium)).foregroundStyle(tint ?? HGTheme.textPrimary)
                Text(title).font(.subheadline.weight(.medium).monospacedDigit()).foregroundStyle(HGTheme.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .hgGlassTile(on: false, radius: HGTheme.radius, solidWhenOn: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private enum MoreSub { case quality, rate, danmaku }
    private func toggleMoreSub(_ s: MoreSub) { withAnimation(.easeOut(duration: 0.2)) { moreSub = moreSub == s ? nil : s } }

    private func moreItem(_ icon: String, _ title: String, on: Bool = false, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title3).frame(width: 52, height: 52)
                    .hgGlassTile(on: on, radius: HGTheme.radius, solidWhenOn: false)
                    .foregroundStyle(on ? HGTheme.tileOnText : HGTheme.textPrimary)
                Text(title).font(.caption).foregroundStyle(HGTheme.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }


    /// 进度条单独成视图：播放进度每 0.25 秒一变，只刷这根条，不连带整套菜单栏（玻璃栏重算 = 卡）
    private var progressBar: some View {
        HGProgressBar(session: session, seeking: $seeking, seekPreview: $seekPreview)
    }

    private var seekOverlay: some View {
        VStack(spacing: 8) {
            let vertical = session.videoAspect < 1
            Group {
                if let img = session.seekPreviewImage {
                    Image(uiImage: img).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color.black.opacity(0.4).overlay(ProgressView().tint(.white))
                }
            }
            .frame(width: vertical ? 124 : 196, height: vertical ? 220 : 110)
            .clipShape(RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
            .accessibilityIdentifier("hg.player.seekPreview")
            HStack(spacing: 8) {
                Text(fmt(seekPreview)).font(.subheadline.weight(.bold).monospacedDigit())
                Text("/ " + fmt(session.duration)).font(.caption.monospacedDigit()).opacity(0.6)
                let delta = seekPreview - session.position
                Text((delta >= 0 ? "+" : "") + String(format: "%.0fs", delta)).font(.caption.weight(.semibold))
                    .foregroundStyle(delta >= 0 ? HGTheme.textPrimary : HGTheme.textSecondary)
            }
        }
        .padding(10)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
        .foregroundStyle(.white)
        .allowsHitTesting(false)
    }

    /// 长按 2× / 锁定提示：屏幕最上方居中
    private var boostBadge: some View {
        Text(session.lockedBoost ? "2× 已锁定 · 上滑解锁" : "2× 快进中 · 下滑锁定")
            .font(.caption.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 6)
            .background(.black.opacity(0.5), in: Capsule()).foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 12)   // 沉浸式与普通状态同一位置：最上方
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityIdentifier("hg.player.boostBadge")
    }

    @ViewBuilder private var statusOverlay: some View {
        if let status = session.status {
            VStack(spacing: 10) { ProgressView().tint(.white); Text(status).font(.footnote).foregroundStyle(.white.opacity(0.8)) }
                .allowsHitTesting(false)
        }
        if let failed = session.failed {
            VStack(spacing: 12) {
                Text(failed).font(.footnote).foregroundStyle(.white.opacity(0.85)).multilineTextAlignment(.center)
                HStack {
                    Button("重试") { session.retry() }.buttonStyle(.borderedProminent).tint(HGTheme.accent)
                    if session.hasNext { Button("下一集") { session.next() }.buttonStyle(.bordered).tint(.white) }
                }
            }
            .padding(32)
        }
    }

    @ViewBuilder private var toastView: some View {
        if let toast {
            Text(toast).font(.footnote.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.65), in: Capsule()).foregroundStyle(.white)
                .padding(.top, safeTop + 50).transition(.opacity)
        }
    }

    // MARK: 动作

    /// 点赞只记在本机（红果账号登录也是只读，没法替你在官方点赞）；数字显示官方点赞数 + 自己这一下。
    private func toggleLike() { library.toggleLike(session.episode.vid, series: session.series) }

    private func doubleTapLike() {
        if !library.isLiked(session.episode.vid) { library.toggleLike(session.episode.vid, series: session.series) }
        likeBurst()
    }

    /// 画面中间冒一个心
    private func likeBurst() {
        withAnimation(.spring(duration: 0.25)) { heartBurst = true }
        Task { try? await Task.sleep(for: .milliseconds(650)); withAnimation(.easeOut(duration: 0.2)) { heartBurst = false } }
    }

    /// 手机 → 电视：电视从这一集这一秒接着播，手机暂停
    private func castToTV() {
        let tvs = HGTVStore.shared.devices
        // 一台果多 TV 都没绑过：普通投屏（AirPlay / DLNA 推网址，电视自己来拉）
        guard !tvs.isEmpty else { castPickerShown = true; return }
        if tvs.count == 1 { cast(to: tvs[0]) } else { castPick = true }
    }

    private func startCast(_ t: HGCastTarget) {
        let ep = session.episode, t0 = session.position
        let title = "\(session.series.series_title) 第 \(ep.number) 集"
        // 投出去的这集手机先停（不跟电视双声道）；手机可以接着划别的视频，各放各的
        if session.isPlaying { session.togglePlay() }
        Task {
            do {
                try await cast.cast(vid: ep.vid, title: title, from: t0, to: t)
                flash(feed != nil ? "电视在放了，手机可以接着刷" : "电视在放了")
            }
            catch {
                HGTrace.log("cast 失败 \(error.localizedDescription)")
                cast.note = nil; flash("投屏失败：\(error.localizedDescription)")
            }
        }
    }

    /// 停止投屏：手机正停在电视放的那集 → 从电视的进度接着放；已经划到别的视频 → 只关电视，不动手机
    private func stopCast() {
        Task {
            let same = cast.vid == session.episode.vid
            let pos = same ? await cast.position() : nil
            await cast.stop()
            HGTrace.log("cast 收回 同一集=\(same) 电视进度=\(pos.map { String(Int($0)) } ?? "-")")
            guard same else { flash("已停止投屏"); return }
            if let pos, pos > 1 { session.seek(to: pos) }
            if !session.isPlaying { session.togglePlay() }
            flash("已收回手机")
        }
    }

    private func cast(to tv: HGRemoteTV) {
        let s = session.series, i = session.index, t = session.position
        if session.isPlaying { session.togglePlay() }
        flash("正在投到 \(tv.name)…")
        Task { flash(await HGTVHandoff.send(series: s, index: i, seconds: t, to: tv)) }
    }

    private func flash(_ s: String, seconds: Double = 1.4) {
        withAnimation { toast = s }
        Task { try? await Task.sleep(for: .seconds(seconds)); withAnimation { if toast == s { toast = nil } } }
    }

    /// 「弹幕」按钮：点一下直接开关，不走二级面板（面板里看不到 Toggle 等于没反应）
    private func toggleDanmaku() {
        danmakuOn.toggle()
        flash(danmakuOn ? "弹幕已打开" : "弹幕已关闭")
    }

    /// 同一系列里排在当前季之后的各季（含还没有分集的）：放到最后一集时提前查好，播完直接用
    @State private var laterSeasons: (sid: String, list: [HGSeason])?
    @State private var laterSeasonsTask: Task<[HGSeason]?, Never>?

    /// 查当前季之后的各季；不是多季剧返回空数组，查不到返回 nil。
    /// 可播的下一季用原生核心查（跟电视版同一套）；原生核心的列表不含还没有分集的季，
    /// 没有可播的下一季时再用 JS 查「待上线」的季（JS 详情接口偶尔连续失败，隔几秒多试几次）
    private static func fetchLaterSeasons(_ sid: String, tries: Int) async -> [HGSeason]? {
        var native: [HGSeason]?
        do {
            // 原生调用不响应取消，不能用任务组（任务组要等所有子任务结束）：两个独立任务谁先到用谁，最多等 8 秒
            let list: [HGSeason] = try await withCheckedThrowingContinuation { cont in
                let once = HGOnce()
                Task { do { let l = try await LVCore.shared.seasons(sid); if once.take() { cont.resume(returning: l) } }
                       catch { if once.take() { cont.resume(throwing: error) } } }
                Task { try? await Task.sleep(for: .seconds(8)); if once.take() { cont.resume(throwing: HGError.message("超时")) } }
            }
            if let now = list.first(where: { $0.series_id == sid })?.season {
                native = list.filter { $0.season > now && $0.series_id != sid }.sorted { $0.season < $1.season }
            } else if list.isEmpty { native = [] }
        } catch { HGTrace.log("player 下一季：原生核心失败 \(error.localizedDescription)") }
        if let native, native.contains(where: { ($0.episode_count ?? 0) > 0 }) { return native }
        for n in 0..<tries {
            if Task.isCancelled { break }
            if n > 0 { try? await Task.sleep(for: .seconds(3)) }
            guard let info = try? await HGAPI.seriesInfo(sid) else { continue }
            guard let album = info.album else { return native ?? [] }
            guard let list = try? await HGAPI.seasons(sid, album: album).results else { continue }
            let now = list.first { $0.series_id == sid }?.season ?? info.season ?? 0
            guard list.count > 1, now > 0 else { return native ?? [] }
            return list.filter { $0.season > now && $0.series_id != sid }.sorted { $0.season < $1.season }
        }
        HGTrace.log("player 下一季：JS 查季失败")
        return native
    }

    /// 放到本季最后一集：后台先把后面的季查好
    private func prefetchLaterSeasons() {
        let sid = session.series.series_id
        guard feed == nil, session.series.source == .hongguo, !session.hasNext,
              laterSeasons?.sid != sid, laterSeasonsTask == nil else { return }
        laterSeasonsTask = Task {
            let list = await Self.fetchLaterSeasons(sid, tries: 6)
            if let list, session.series.series_id == sid { laterSeasons = (sid, list) }
            laterSeasonsTask = nil
            return list
        }
    }

    /// 本季最后一集放完：同一系列里有已上线的下一季就接着放它的第 1 集；
    /// 下一季已公布但还没有分集，就提示待上线
    private func continueNextSeason() {
        let old = session
        guard feed == nil, old.series.source == .hongguo else { return }
        let sid = old.series.series_id
        HGTrace.log("player 本季播完，查下一季 \(sid)")
        Task {
            var later: [HGSeason]?
            if let c = laterSeasons, c.sid == sid { later = c.list }
            else if let t = laterSeasonsTask { later = await t.value }
            if later == nil { later = await Self.fetchLaterSeasons(sid, tries: 4) }
            guard let later else { HGTrace.log("player 下一季：查不到系列信息"); return }
            guard session === old, !old.stopped, !old.isPlaying else { return }
            if let next = later.first(where: { ($0.episode_count ?? 0) > 0 }) {
                flash("本季已播完 · 正在加载第 \(next.season) 季", seconds: 3)
                var d: HGDetail?
                for n in 0..<3 where d == nil {
                    if n > 0 { try? await Task.sleep(for: .seconds(2)) }
                    if let x = try? await HGAPI.detail(next.series_id), !x.episodes.isEmpty { d = x }
                }
                guard let d else { flash("本季已播完 · 第 \(next.season) 季加载失败", seconds: 4); return }
                guard session === old, !old.stopped, !old.isPlaying else { return }
                HGTrace.log("player 本季播完，接第 \(next.season) 季 \(next.series_id)")
                let s = HGSeries(series_id: d.series_id, series_title: d.series_title, cover: d.cover ?? next.cover,
                                 episode_count: d.episodes.count, description: d.description)
                old.stop()
                let fresh = HGPlaybackSession.session(for: HGPlayerRequest(series: s, episodes: d.episodes, index: 0, startAt: 0))
                fresh.onSeriesEnd = { continueNextSeason() }
                session = fresh
                page = 0
                fresh.start()
            } else if let soon = later.first {
                HGTrace.log("player 本季播完，第 \(soon.season) 季待上线")
                flash("本季已播完 · 第 \(soon.season) 季待上线", seconds: 4)
            }
        }
    }

    private func setOrientation(landscape on: Bool) {
        landscape = on
        // 所有机型都把方向锁进允许集合：否则切出 App / 下拉通知再回来，系统按握持姿态把界面转回竖屏
        HGOrientation.manualMask = on ? .landscape : nil
        HGOrientation.allowLandscape = on
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: on ? .landscapeRight : .portrait))
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }


    private func rateText(_ r: Float) -> String { String(format: "%g×", r) }
    private func fmt(_ t: Double) -> String {
        guard t.isFinite else { return "0:00" }
        let s = Int(t); return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// AVPlayerLayer + DouDuo 同款铺满规则（只在视频与屏幕同向时铺满）+ 画中画挂载。
struct HGVideoLayer: UIViewRepresentable {
    let player: AVPlayer
    let fillWidth: Bool
    let pip: DYPictureInPicture
    /// 这一页的尺寸：铺满 / 完整画面按它判断，不按画面层的临时 bounds（换页挪 view 时会有一瞬是错的尺寸）
    var container: CGSize = .zero
    /// 当前集那一页才接画中画（预备页的画面层不接）
    var isCurrent = true
    var onReadyForDisplay: ((Bool) -> Void)? = nil
    var onShift: ((CGFloat) -> Void)? = nil
    /// 这块画面层挂的是哪一集：解出画面时用它把「显示就绪」标在该集上（不依赖上报的时序）
    var readyTag: String = ""
    /// 同一个 AVPlayer 复用同一块画面层：推荐页预热的下一部转正时，页面从「预热画面」换成完整播放页，
    /// 新建 AVPlayerLayer 会让解码管线重建（真机：起播 1.5 秒、播 1 秒跳回开头）。挪同一个 view 过去就不重建。
    /// 表必须是 weakToWeak：AVPlayerLayer 会强持有 player，改成 weakToStrong 会让每个 player
    /// （每次翻页都新建一个）连带解码器全被图层表钉住，刷几十条就吃光内存。
    fileprivate static let views = NSMapTable<AVPlayer, HGPlayerLayerView>.weakToWeakObjects()

    /// 活着的画面层清单（弱引用）。推荐流里一页一块画面层、却共用一个 AVPlayer，
    /// 只按 player 记一块的话，后一页建层会把前一块顶掉 → 正在看那一页的体检/踢一脚
    /// 全部落到别的页上（真机：一边播一边每 1 秒踢一次，踢到 12 秒判定「没画面」直接停住）。
    fileprivate final class HGWeakLayer {
        weak var view: HGPlayerLayerView?
        init(_ v: HGPlayerLayerView) { view = v }
    }
    fileprivate static var liveLayers: [HGWeakLayer] = []
    fileprivate static func track(_ v: HGPlayerLayerView) {
        liveLayers.removeAll { $0.view == nil }
        liveLayers.append(HGWeakLayer(v))
        if liveLayers.count > 16 { liveLayers.removeFirst(liveLayers.count - 16) }
    }
    /// 取「这一路播放器 + 这一集」对应的那块画面层，优先已经在窗口里的
    static func layer(_ p: AVPlayer, tag: String) -> HGPlayerLayerView? {
        liveLayers.removeAll { $0.view == nil }
        let same = liveLayers.compactMap { $0.view }.filter { $0.playerLayer.player === p }
        if !tag.isEmpty {
            if let hit = same.first(where: { $0.readyTag == tag && $0.window != nil }) { return hit }
            if let hit = same.first(where: { $0.readyTag == tag }) { return hit }
        }
        if let hit = same.first(where: { $0.window != nil }) { return hit }
        return views.object(forKey: p)
    }

    /// 这一集此刻是不是真的在屏幕上出画了（直接看画面层，不依赖上报时序）
    static func isShowing(_ p: AVPlayer, tag: String) -> Bool {
        guard let v = layer(p, tag: tag) else { return false }
        return v.playerLayer.player === p && v.window != nil && v.playerLayer.isReadyForDisplay
    }

    /// 已经出过画的 (player, tag)。SwiftUI 在「预热页 → 播放页」之间搬运画面层，或者临时重建一块新层时，
    /// isReadyForDisplay / presentationSize 会有一小段时间是 false，新层据此上报 false，播放页就会
    /// 把模糊封面整个盖上来（切换瞬间闪一下剧名海报）。这里按 player + 集逐条记下「出过画」，
    /// 同一路播放器换集时才重新等首帧（只记一条 tag 的话，旁边预热页一上报就把这条冲掉，
    /// 正在播的这页会每隔两秒被封面盖一次 = 一直闪）。
    fileprivate static let shown = NSMapTable<AVPlayer, NSMutableArray>.weakToStrongObjects()
    fileprivate static func wasShown(_ p: AVPlayer, tag: String) -> Bool {
        guard !tag.isEmpty, let a = shown.object(forKey: p) else { return false }
        return a.contains(tag)
    }
    fileprivate static func markShown(_ p: AVPlayer, tag: String) {
        guard !tag.isEmpty else { return }
        let a: NSMutableArray
        if let x = shown.object(forKey: p) { a = x } else { a = NSMutableArray(); shown.setObject(a, forKey: p) }
        if !a.contains(tag) { a.add(tag) }
        while a.count > 12 { a.removeObject(at: 0) }
    }

    /// 画面层的体检摘要（供会话的画面哨兵打日志）
    static func diagnostic(_ p: AVPlayer, tag: String = "") -> String {
        guard let v = layer(p, tag: tag) else { return "层=无" }
        let l = v.playerLayer
        return "层=\(l.player === p ? "同位" : "错位") 层就绪=\(l.isReadyForDisplay ? "是" : "否") 层透明=\(String(format: "%.1f", Double(l.opacity))) 层集=\(v.readyTag.prefix(10))"
    }

    /// 踢一脚画面层：重算尺寸/重力，并让它重新上报一次就绪（KVO 漏报也能救回来）
    static func nudge(_ p: AVPlayer, tag: String = "") {
        guard let v = layer(p, tag: tag) else { return }
        if v.playerLayer.player !== p {
            v.playerLayer.player = p
            v.watchItem()
        } else if !v.playerLayer.isReadyForDisplay {
            // 层拿不到帧：摘一次再挂回，逼它重建渲染管线、重新回调 readyForDisplay
            v.playerLayer.player = nil
            v.playerLayer.player = p
            v.watchItem()
        }
        v.applyGravity()
        v.reportReady()
        if !tag.isEmpty, v.playerLayer.isReadyForDisplay, v.window != nil { Self.markShown(p, tag: tag) }
    }

    func makeUIView(context: Context) -> HGPlayerLayerView {
        // 只认「同一条目」的复用（预热页 → 播放页的转正）：不同集共用同一个 AVPlayer 时，
        // 从前这里会 removeFromSuperview 把别人页面上的画面层拽走 → 正在看的那一页黑屏，
        // 声音照常（画面层被搬到隔壁页去了）。条目不同就新建一块，各自安好。
        if let v = Self.views.object(forKey: player), !readyTag.isEmpty, v.readyTag == readyTag {
            v.removeFromSuperview()
            if v.playerLayer.player !== player { v.playerLayer.player = player; v.watchItem() }
            v.container = container
            v.fillWidth = fillWidth
            v.readyTag = readyTag
            v.onReadyForDisplay = onReadyForDisplay
            v.onShift = onShift
            Self.track(v)
            return v
        }
        let v = HGPlayerLayerView()
        if !readyTag.isEmpty {
            HGTrace.log("画面层 新建 tag=\(readyTag.prefix(10)) 同播器已有层=\(Self.views.object(forKey: player) != nil ? "是" : "否")")
        }
        Self.views.setObject(v, forKey: player)
        v.playerLayer.player = player
        v.readyTag = readyTag
        v.watchItem()
        Self.track(v)
        v.container = container
        v.fillWidth = fillWidth
        v.onReadyForDisplay = onReadyForDisplay
        v.onShift = onShift
        v.pip = pip
        if isCurrent { pip.prepareManual(layer: v.playerLayer) }   // 不建控制器：退出 App 不会自动画中画
        return v
    }

    func updateUIView(_ v: HGPlayerLayerView, context: Context) {
        if v.playerLayer.player !== player, UIApplication.shared.applicationState != .background {
            v.playerLayer.player = player
            v.watchItem()
        }
        v.container = container
        v.fillWidth = fillWidth
        v.readyTag = readyTag
        v.onReadyForDisplay = onReadyForDisplay
        v.onShift = onShift
        if isCurrent { v.pip = pip; pip.prepareManual(layer: v.playerLayer) }
        v.applyGravity()
    }
}

final class HGPlayerLayerView: UIView {
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    /// 铺满（杜比页面那张 16:9 图按屏幕同向铺满）还是完整显示
    var fillWidth = true { didSet { if oldValue != fillWidth { applyGravity() } } }
    /// Duo 外屏上没铺满的竖屏视频要靠左：算出偏移量交给外层去挪 chrome
    var onShift: ((CGFloat) -> Void)?
    private var shift: CGFloat = 0
    /// 这一页的尺寸（不是画面层的临时 bounds）
    var container: CGSize = .zero { didSet { if oldValue != container { applyGravity() } } }
    weak var pip: DYPictureInPicture?
    /// 这块层代表哪一集，出画时用它给该集打「可以撤海报」的标记
    var readyTag = ""
    /// 画中画 / 页面用来判断「这层真的出画了」
    var onReadyForDisplay: ((Bool) -> Void)? { didSet { reportReady() } }

    private var showObs: NSKeyValueObservation?
    private var rectObs: NSKeyValueObservation?
    private var itemObs: NSKeyValueObservation?
    private var presObs: NSKeyValueObservation?
    private var bgObs: [NSObjectProtocol] = []
    private var detached = false
    private weak var resolvedItem: AVPlayerItem?
    private var reported: Bool?
    /// 回前台重挂画面层后，当前位置那一帧还没解出来：先别撤首帧海报
    private var arming = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        playerLayer.backgroundColor = UIColor.clear.cgColor
        playerLayer.videoGravity = .resizeAspect
        showObs = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.reportReady() }
        }
        rectObs = playerLayer.observe(\.videoRect, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applyGravity() }
        }
        bgObs.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.pip?.active != true else { return }
            self.detached = true
            // 后台把渲染面摘掉：不摘的话 LiveContainer 多任务窗口里会留一块常驻解码面
            self.playerLayer.player = nil
        })
        bgObs.append(NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.restoreSurface()
        })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        showObs?.invalidate()
        rectObs?.invalidate()
        itemObs?.invalidate()
        presObs?.invalidate()
        bgObs.forEach { NotificationCenter.default.removeObserver($0) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
        applyGravity()
    }

    /// 换了播放器 / 换了 item：重新盯当前 item 的尺寸和状态
    func watchItem() {
        itemObs?.invalidate()
        presObs?.invalidate()
        resolvedItem = nil
        reported = nil
        guard let p = playerLayer.player else { return }
        itemObs = p.observe(\.currentItem, options: [.initial, .new]) { [weak self] player, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.presObs = player.currentItem?.observe(\.presentationSize, options: [.initial, .new]) { [weak self] _, _ in
                    DispatchQueue.main.async { self?.applyGravity(); self?.reportReady() }
                }
                self.applyGravity(); self.reportReady()
            }
        }
    }

    private var resolved: Bool {
        guard let item = playerLayer.player?.currentItem else { return false }
        return resolvedItem === item
    }

    /// 后台回来画面层可能不再出帧（渲染面被系统摘走过），必要时重建一次渲染面，
    /// 再按当前位置零容差重解一帧；那一帧出来之前继续盖着首帧海报，避免露黑底。
    private func restoreSurface() {
        guard let p = playerLayer.player else { return }
        if detached {
            detached = false
            playerLayer.player = p
            watchItem()
        }
        guard pip?.active != true, pip?.starting != true else { return }
        if p.timeControlStatus == .paused {
            if !playerLayer.isReadyForDisplay { rearm(p) }
            return
        }
        guard !playerLayer.isReadyForDisplay else { return }
        // 在放但画面层没出帧：先给它半秒自己恢复，还不出来再重挂
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.playerLayer.player === p, !self.playerLayer.isReadyForDisplay else { return }
            self.rearm(p)
        }
    }

    /// 画面层重挂一次：渲染面跟着重建，再按当前位置重解一帧
    private func rearm(_ p: AVPlayer) {
        let now = p.currentTime()
        reported = false
        arming = true
        onReadyForDisplay?(false)
        playerLayer.player = nil
        playerLayer.player = p
        watchItem()
        applyGravity()
        if now.isValid, now.seconds.isFinite {
            p.seek(to: now, toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.arming = false
                    self.applyGravity()
                    self.reportReady()
                }
            }
        } else {
            arming = false
        }
        // 兜底：解帧回调万一来不了，也别把首帧海报永远盖在画面上
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.arming else { return }
            self.arming = false
            self.applyGravity()
            self.reportReady()
        }
    }

    /// 出画判定：原生 isReadyForDisplay 就算；LiveContainer / iOS17 上这个标志常常不翻 true，
    /// 所以「拿到 presentationSize + item 已 ready」也当成出画（尺寸有了就说明原子已解出）。
    func reportReady() {
        guard !arming else { return }   // 重挂后先把海报留住，等当前位置那一帧解出来
        let native = playerLayer.isReadyForDisplay && resolved
        let sized = resolved && (playerLayer.player?.currentItem?.status == .readyToPlay)
        var r = native || sized
        // 这个 player+集已经出过画：新挂/被搬动的层不做「未就绪」上报，避免顶回模糊封面
        if !r, let p = playerLayer.player, HGVideoLayer.wasShown(p, tag: readyTag) { r = true }
        if r, let p = playerLayer.player { HGVideoLayer.markShown(p, tag: readyTag) }
        guard reported != r else { return }
        reported = r
        onReadyForDisplay?(r)
    }

    func applyGravity() {
        let box = container.width > 1 && container.height > 1 ? container : bounds.size
        let item = playerLayer.player?.currentItem
        guard let item, case let size = item.presentationSize, size.width > 1, size.height > 1,
              box.width > 1, box.height > 1 else {
            // 尺寸还没到：先藏着，不按默认方式露一帧
            if !resolved, playerLayer.opacity != 0 {
                CATransaction.begin(); CATransaction.setDisableActions(true); playerLayer.opacity = 0; CATransaction.commit()
            }
            return
        }
        let g: AVLayerVideoGravity = DYVideoFit.presentation(fillWidth: fillWidth, videoAspect: size.width / size.height,
                                                             screenAspect: box.width / box.height) == .aspectFill ? .resizeAspectFill : .resizeAspect
        CATransaction.begin(); CATransaction.setDisableActions(true)   // 不要隐式动画（改 gravity 默认会动画过渡）
        // Duo 外屏：没铺满的竖屏视频靠最左放，右边空出来给竖胶囊 / 状态列
        let fitW = box.height * size.width / size.height
        let dx: CGFloat = (g == .resizeAspect && DYDuoMetrics.isDuoHardware && DYDuoMetrics.hingeClosedNow
                               && box.height > box.width && size.width < size.height && fitW < box.width - 1)
            ? -(box.width - fitW) / 2 : 0
        // 画面层会跨页面复用（推荐页预热 → 完整播放页挪同一个 view）：新页面的 leftShift 是空的，
        // 只在 shift 变化时才报 = 复用过来的视频永远不靠左。要靠左时每次都报，接收方自己去重
        if shift != dx || dx != 0 { shift = dx; let f = onShift; DispatchQueue.main.async { f?(dx) } }
        if playerLayer.videoGravity != g { playerLayer.videoGravity = g }
        resolvedItem = item
        CATransaction.commit()
        if playerLayer.opacity != 1 {
            // 首帧和底下的首帧海报/接力帧交叉淡入（0.18 秒），硬切会“啪”一下
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.18)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            playerLayer.opacity = 1
            CATransaction.commit()
        }
        reportReady()
    }
}

/// 普通 iPhone（非 Duo、非 iPad）的横竖屏：
/// - 播放页（推荐页 / 完整播放页）在屏上时跟着手机重力感应转；
/// - 离开播放页回到发现 / 搜索 / 我的：锁回竖屏，并主动把界面转回来；
/// - 「更多 → 横屏 / 竖屏」仍可手动强制。
@MainActor enum HGOrientation {
    nonisolated(unsafe) static var allowLandscape = false
    /// 屏上的播放页个数（推荐流翻页时新旧两页会短暂同时在）
    private(set) static var players = 0
    nonisolated(unsafe) static var followsSensor = false
    /// 触控板「锁定」开着时，界面方向冻结在当下这个方向，不再跟握持姿态转；nil = 不冻结
    nonisolated(unsafe) static var frozenMask: UIInterfaceOrientationMask?
    /// 播放页「更多 → 横屏」手动锁成横屏（各机型通用）。离开播放页自动解锁
    nonisolated(unsafe) static var manualMask: UIInterfaceOrientationMask?
    static func setFrozen(_ on: Bool) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            frozenMask = nil; return
        }
        frozenMask = on ? UIInterfaceOrientationMask(rawValue: 1 << UInt(scene.effectiveGeometry.interfaceOrientation.rawValue)) : nil
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
    static func playerAppeared() {
        players += 1
        followsSensor = true
        refresh()
    }
    static func playerDisappeared() {
        players = max(0, players - 1)
        // 翻页时旧页先 disappear、新页随后 appear：稍等再判断，避免中途锁回竖屏闪一下
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard players == 0 else { return }
            followsSensor = false
            allowLandscape = false
            manualMask = nil
            refresh(forcePortrait: true)
        }
    }
    static func refresh(forcePortrait: Bool = false) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        // 直板机首页也支持横屏了：离开播放页不再强制转回竖屏
        _ = forcePortrait
    }
}

enum HGBackgroundPlayback {
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "hg.bgPlay.v2") }
}


/// 推荐页右侧栏进出：读渲染处的 hgRailMorph（栏是经 preference 交给推荐页画的，值要在那边取）。
/// 0 = 压扁成首页标签栏胶囊的大小 / 位置、模糊透明；1 = 原位。visualEffect 不改布局。
struct HGRailMorphEffect: ViewModifier {
    let capsule: CGRect?
    @Environment(\.hgRailMorph) private var morph
    @Environment(\.hgRailEnterAt) private var enterAt
    /// 动画进行中才插进来的视图拿不到中间值（直接是终值、整列蹦出来）→ 自己从 0 长到 1
    @State private var own: CGFloat = 1
    func body(content: Content) -> some View {
        content.visualEffect { [cap = capsule, m = morph * own] c, proxy in
            let f = proxy.frame(in: .global)
            let dx = cap.map { $0.midX - f.midX } ?? 0
            let target = cap ?? CGRect(x: f.minX, y: f.maxY - f.width * 4, width: f.width, height: f.width * 4)
            let sy = max(0.2, min(1, target.height / max(f.height, 1)))
            return c
                .scaleEffect(x: 1, y: sy + (1 - sy) * m, anchor: .center)
                .offset(x: dx, y: (target.midY - f.midY) * (1 - m))
                .opacity(Double(min(1, m * 1.6)))
                .blur(radius: (1 - m) * 6)
        }
        .onAppear {
            guard let t = enterAt, Date().timeIntervalSince(t) < 1.5 else { return }
            own = 0
            withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { own = 1 }
        }
    }
}


// MARK: - 更多面板液态玻璃

extension View {
    /// 面板底：iOS 26 液态玻璃（透出后面的视频），老系统退到 ultraThinMaterial
    @ViewBuilder func hgGlassPanelBackground() -> some View {
        if #available(iOS 26.0, *) {
            self.presentationBackground { Color.clear.glassEffect(.regular, in: .rect) }
        } else {
            self.presentationBackground(.ultraThinMaterial)
        }
    }

    /// 面板里的按钮 / 选项块：未选是白 10% 薄片（玻璃上再垫一层亮）；
    /// 选中 = 白底黑字（跟首页标签栏选中的白一致，玻璃上最清楚、不跟视频抢色）
    func hgGlassTile(on: Bool, radius: CGFloat, solidWhenOn: Bool) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            if on {
                shape.fill(HGTheme.tileOnFill)
            } else {
                shape.fill(HGTheme.tileOffFill)
                    .overlay(shape.strokeBorder(HGTheme.tileOffStroke, lineWidth: 0.5))
            }
        }
    }
}

/// 首次进视频的手势提示：两个指头圆点从右往左划，循环到消失
struct HGTwoFingerHint: View {
    let text: String
    var lines: [String] = []
    @State private var go = false
    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                // 拖尾箭头
                Image(systemName: "arrow.left")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .offset(x: -70)
                HStack(spacing: 14) {
                    ForEach(0..<2, id: \.self) { _ in
                        Circle().fill(.white.opacity(0.92)).frame(width: 30, height: 30)
                            .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 6).scaleEffect(1.35))
                    }
                }
                .offset(x: go ? -46 : 46)
                .opacity(go ? 0.15 : 1)
            }
            .frame(width: 200, height: 60)
            Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
            if !lines.isEmpty {
                VStack(spacing: 4) {
                    ForEach(lines, id: \.self) { Text($0) }
                }
                .font(.caption).foregroundStyle(.white.opacity(0.75))
                .padding(.top, -8)
            }
        }
        .padding(.horizontal, 26).padding(.vertical, 22)
        .ddMediaGlassCapsule()
        .ddMediaLabelShadow()
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hg.hint.twoFinger")
        .onAppear {
            withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: false)) { go = true }
        }
    }
}


// MARK: - 跟着播放进度刷的小视图（菜单栏本体不读进度，不跟着每 0.25 秒重算）

struct HGProgressBar: View {
    let session: HGPlaybackSession
    @Binding var seeking: Bool
    @Binding var seekPreview: Double
    var body: some View {
        GeometryReader { g in
            let pos = seeking ? seekPreview : session.position
            let frac = session.duration > 0 ? min(1, max(0, pos / session.duration)) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25)).frame(height: seeking ? 6 : 3)
                Capsule().fill(.white).frame(width: g.size.width * frac, height: seeking ? 6 : 3)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if !seeking { seeking = true }
                    seekPreview = max(0, min(session.duration, v.location.x / max(g.size.width, 1) * session.duration))
                    session.requestPreview(seekPreview)
                }
                .onEnded { _ in session.seek(to: seekPreview); seeking = false; session.endPreview() })
        }
        .frame(height: 24)
        .padding(.horizontal, 16)
        .accessibilityIdentifier("hg.player.progress")
        .accessibilityValue("\(Int(session.position))")
    }
}

struct HGProgressRing: View {
    let session: HGPlaybackSession
    let seeking: Bool
    let seekPreview: Double
    let lineWidth: CGFloat
    var body: some View {
        let pos = seeking ? seekPreview : session.position
        let frac = session.duration > 0 ? min(1, max(0, pos / session.duration)) : 0
        Circle()
            .trim(from: 0, to: max(frac, 0.004))
            .stroke(.white, style: StrokeStyle(lineWidth: seeking ? lineWidth + 1.5 : lineWidth, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .padding(lineWidth / 2)
            .animation(.linear(duration: 0.25), value: frac)
            .accessibilityValue("\(Int(frac * 100))%")
    }
}

/// 弹幕时钟每 0.25 秒同步一次：只让弹幕层自己读，播放页整页不跟着刷
struct HGDanmakuHost: View {
    let session: HGPlaybackSession
    let topInset: CGFloat
    let fullPane: Bool
    var body: some View {
        DYDanmakuLayer(items: session.danmaku, clock: session.clock, topInset: topInset, fullPane: fullPane)
            .accessibilityElement()
            .accessibilityIdentifier("hg.player.danmaku")
            .accessibilityValue("\(session.danmaku.count)")
    }
}

/// 手势层的无障碍值（UI 测试读「playing-N」「pos=」）：单独 modifier，进度变了只刷它
struct HGSurfaceA11y: ViewModifier {
    let session: HGPlaybackSession
    let current: Bool
    let number: Int
    func body(content: Content) -> some View {
        content
            .accessibilityElement()
            .accessibilityIdentifier("hg.player.surface")
            .accessibilityValue(session.isPlaying && session.position > 0.5 && current ? "playing-\(number)" : "idle")
            .accessibilityHint("pos=\(Int(session.position))")
    }
}

/// 外屏菜单栏底边离屏幕下沿的实际距离（pt）。内屏照这个数摆，合上 / 展开位置一致。
/// 没进过外屏时用 Duo 外屏实测值：底部安全区 34 + 进度条 36 + 栏底 8
enum HGRailAnchor {
    nonisolated(unsafe) static var outerBottom: CGFloat = 78
}
