import SwiftUI

struct ToolbarControl<Content: View>: View {
    @AppStorage("toolbarDisplayMode") private var mode = ToolbarDisplayMode.systemDefault
    @ViewBuilder let content: (ToolbarDisplayMode) -> Content

    var body: some View {
        if mode == .systemDefault {
            content(mode)
        } else {
            // カスタム表示はツールバーがラベルを再構成しないよう、通常のビューとして配置する。
            HStack { content(mode) }
                .buttonStyle(.borderless)
                .menuStyle(.borderlessButton)
                .fixedSize()
        }
    }
}

struct ToolbarActionLabel: View {
    let title: LocalizedStringKey
    let systemImage: String
    let mode: ToolbarDisplayMode

    init(_ title: LocalizedStringKey, systemImage: String, mode: ToolbarDisplayMode) {
        self.title = title
        self.systemImage = systemImage
        self.mode = mode
    }

    var body: some View {
        switch mode {
        case .systemDefault:
            Label(title, systemImage: systemImage)
        case .iconOnly:
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .help(Text(title))
        case .iconAndText:
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .accessibilityHidden(true)
                Text(title)
            }
        }
    }
}
