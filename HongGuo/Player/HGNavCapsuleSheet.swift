import SwiftUI

/// 胶囊自己的「更多」页里那个「胶囊设置」按钮弹出的面板。
/// 只管胶囊本身：显示、大小、厚度、每格宽度、背景不透明度、固定位置、复位位置。
struct HGNavCapsuleSheet: View {
    @Environment(\.dismiss) private var dismiss

    @AppStorage(HGNavMetrics.enabledKey) private var enabled = true
    @AppStorage(HGNavMetrics.scaleKey) private var scale = 1.0
    @AppStorage(HGNavMetrics.heightKey) private var height = 1.0
    @AppStorage(HGNavMetrics.widthKey) private var width = 1.0
    @AppStorage(HGNavMetrics.bgOpacityKey) private var bgOpacity = 1.0
    @AppStorage(HGNavMetrics.pinnedKey) private var pinned = false
    @AppStorage(HGNavMetrics.posXKey) private var posX = -1.0
    @AppStorage(HGNavMetrics.posYKey) private var posY = -1.0

    var body: some View {
        NavigationStack {
            Form {
                Section("显示") {
                    Toggle("显示菜单胶囊", isOn: $enabled)
                    Toggle("固定胶囊位置", isOn: $pinned)
                }
                Section("大小") {
                    slider("整体大小", value: $scale, range: 0.7...1.5, percent: true)
                    slider("胶囊厚度", value: $height, range: 0.7...1.5, percent: true)
                    slider("每格宽度", value: $width, range: 0.7...1.8, percent: true)
                    Button("复位大小") {
                        scale = 1; height = 1; width = 1
                    }
                }
                Section("外观") {
                    slider("背景透明度", value: $bgOpacity, range: 0...1, percent: false, invert: true)
                }
                Section {
                    Button("复位胶囊位置") {
                        posX = -1; posY = -1
                    }
                    .disabled(posX < 0 && posY < 0)
                } footer: {
                    Text("长按胶囊可以拖动它去任意位置，松手后会记住。")
                }
            }
            .navigationTitle("胶囊设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private func slider(_ title: String, value: Binding<Double>,
                        range: ClosedRange<Double>, percent: Bool, invert: Bool = false) -> some View {
        let shown = invert ? (1 - value.wrappedValue) : value.wrappedValue
        let lo = invert ? (1 - range.upperBound) : range.lowerBound
        let hi = invert ? (1 - range.lowerBound) : range.upperBound
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(percent ? "\(Int((shown * 100).rounded()))%" : "\(Int((shown * 100).rounded()))%")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: Binding(get: { shown },
                                  set: { value.wrappedValue = invert ? (1 - $0) : $0 }),
                   in: lo...hi)
        }
    }
}
