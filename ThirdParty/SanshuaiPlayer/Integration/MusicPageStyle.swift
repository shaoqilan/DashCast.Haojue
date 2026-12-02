import SwiftUI

private struct MusicReturnToApplicationsKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    /// 由宿主提供返回应用桌面的操作，不借用页面内部导航栈的返回行为。
    var musicReturnToApplications: @MainActor @Sendable () -> Void {
        get { self[MusicReturnToApplicationsKey.self] }
        set { self[MusicReturnToApplicationsKey.self] = newValue }
    }
}

/// 首页单独提供返回桌面入口，使用一层原生玻璃背景，避免嵌套圆形背景。
struct MusicApplicationReturnButton: View {
    @Environment(\.musicReturnToApplications) private var returnToApplications
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: { returnToApplications() }) {
            Image(systemName: "chevron.backward")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(HimhuuVisualTheme.foreground(for: colorScheme))
        .modifier(MusicReturnSurface())
        .accessibilityLabel("返回应用桌面")
        .accessibilityIdentifier("music.backToApplications")
    }
}

private struct MusicReturnSurface: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .circle)
        } else {
            content.background(.regularMaterial, in: Circle())
        }
    }
}

/// 音乐模块统一使用首页的奶油、桃色与淡紫渐变。
struct MusicPageBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        LinearGradient(colors: colorScheme == .dark
            ? [HimhuuVisualTheme.cocoa, Color(red: 0.28, green: 0.15, blue: 0.13), Color(red: 0.22, green: 0.12, blue: 0.14)]
            : [HimhuuVisualTheme.cream, Color(red: 1, green: 0.89, blue: 0.80), Color(red: 0.94, green: 0.88, blue: 0.96)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
    }
}

private struct MusicListRowBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        (colorScheme == .dark ? HimhuuVisualTheme.cocoa : HimhuuVisualTheme.cream)
            .opacity(colorScheme == .dark ? 0.78 : 0.68)
    }
}

private struct MusicPageStyle: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background { MusicPageBackground() }
            .foregroundStyle(HimhuuVisualTheme.foreground(for: colorScheme))
            .tint(HimhuuVisualTheme.foreground(for: colorScheme))
            .toolbarBackground(.hidden, for: .navigationBar)
    }
}

extension View {
    /// 统一普通音乐页面的背景与前景色，不影响沉浸式播放舞台。
    func musicPageStyle() -> some View {
        return modifier(MusicPageStyle())
    }
}

/// 保留系统列表交互，去掉默认灰底并为行使用音乐主题背景。
struct MusicThemedList<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        List { content.listRowBackground(MusicListRowBackground()) }
            .musicPageStyle()
    }
}

/// 表单与资料库使用相同的渐变背景和分组底色。
struct MusicThemedForm<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        Form { content.listRowBackground(MusicListRowBackground()) }
            .musicPageStyle()
    }
}
