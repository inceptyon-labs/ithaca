import SwiftUI
import UIKit

enum MainTabItem: Hashable, Identifiable {
    case home
    case library(PlexLibraryType)
    case liveTV
    case downloads
    case discover
    case search
    case settings
    case more
    /// tvOS only: Pick Something, with Describe It, as its own tab.
    case pickSomething

    var id: Self { self }

    var title: String {
        switch self {
        case .home:
            "Home"
        case .library(let libraryType):
            libraryType.tabTitle
        case .liveTV:
            "Live TV"
        case .downloads:
            "Downloads"
        case .discover:
            "Discover"
        case .search:
            "Search"
        case .settings:
            "Settings"
        case .more:
            "More"
        case .pickSomething:
            "Pick Something"
        }
    }

    var systemImage: String {
        switch self {
        case .home:
            "house"
        case .library(let libraryType):
            libraryType.systemImage
        case .liveTV:
            "dot.radiowaves.left.and.right"
        case .downloads:
            "arrow.down.circle"
        case .discover:
            "binoculars"
        case .search:
            "magnifyingglass"
        case .settings:
            "gearshape"
        case .more:
            "ellipsis"
        case .pickSomething:
            "dice"
        }
    }
}

/// Shared between the tvOS tab bar and the pages under it. Focus itself lives
/// in the bar, not the shell: a focus change in the shell re-rendered every
/// tab's page on each move.
@Observable
final class IthacaTVTabBarState {
    /// Whether the viewer is moving through the bar: focus has gone from one
    /// tab to another, or Back on the bar went Home, since it last came into
    /// the bar. A page that takes focus when it appears (Home's hero) leaves
    /// it alone then. Focus merely landing on the bar, as at launch, doesn't
    /// count, so Home still takes it there.
    var isBrowsing = false
    /// Bumped to ask the bar to take focus.
    var focusRequestCount = 0
}

struct MainTabIOSShell<Content: View>: View {
    let tabs: [MainTabItem]
    let selection: Binding<MainTabItem>
    let content: (MainTabItem) -> Content

    var body: some View {
        TabView(selection: selection) {
            ForEach(tabs) { tab in
                Tab(
                    tab.title,
                    systemImage: tab.systemImage,
                    value: tab
                ) {
                    content(tab)
                }
            }
        }
    }
}

#if os(tvOS)
/// The Apple TV shell: a `TabView` whose system tab bar is hidden, under the
/// app's own floating glass bar.
///
/// The system bar scrolled sideways once there were more tabs than fit, so
/// Home slid off the leading edge. This bar fits every tab by showing places
/// (Home, libraries, Live TV) as words and tools (Pick Something, Discover,
/// Search, Settings) as symbols that grow their name while focused. Moving
/// focus across it switches the page after a short pause, as the system bar
/// did, so a quick sweep doesn't load every page on the way. It is shown
/// while focus is in it and slides away when focus moves into the page. The
/// `TabView` still hosts the pages, so each keeps its state and lifecycle.
struct MainTabTVShell<Content: View>: View {
    let tabs: [MainTabItem]
    let selection: Binding<MainTabItem>
    /// Asked on each Siri Remote Back press at the root of the selected tab
    /// for what it does; `nil` moves focus up to the bar. Asked per press,
    /// not passed in as a value, so the state it reads (Home's scroll
    /// position) never re-renders the shell. See `MainTabView.rootBackAction`.
    let rootBackAction: () -> (() -> Void)?
    /// Asked when Select is pressed on the current tab in the bar: what
    /// reselecting it does, or `nil`. See `MainTabView.reselectAction`.
    let reselectAction: () -> (() -> Void)?
    let content: (MainTabItem) -> Content

    @State private var barState = IthacaTVTabBarState()

    var body: some View {
        TabView(selection: selection) {
            ForEach(tabs) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                    content(tab)
                        .toolbarVisibility(.hidden, for: .tabBar)
                        // Pages start below the bar, as they did below the
                        // system tab bar, or the bar covers their top (the
                        // Search field). Full-bleed art still runs under it.
                        .safeAreaPadding(.top, IthacaTVTabBar.pageClearance)
                }
            }
        }
        .environment(barState)
        .background(Color.ithacaBackground.ignoresSafeArea())
        .overlay(alignment: .top) {
            IthacaTVTabBar(
                tabs: tabs,
                selection: selection,
                state: barState,
                reselectAction: reselectAction
            )
        }
        .background {
            IthacaTVRootBackInterceptor(resolveAction: {
                rootBackAction() ?? { barState.focusRequestCount += 1 }
            })
            .frame(width: 0, height: 0)
        }
    }
}

private extension MainTabItem {
    /// Tools sit in the bar as a symbol, with their name in a caption below
    /// while focused; places show their name.
    var isTVBarTool: Bool {
        switch self {
        case .pickSomething, .discover, .search, .settings:
            true
        default:
            false
        }
    }
}

/// The floating glass bar of `MainTabTVShell`.
///
/// Its size never changes: a resizing glass capsule flashes a bright edge
/// and shifts every item after the one that grew. The focus plate slides
/// between items, and a focused tool's name shows in a caption below.
private struct IthacaTVTabBar: View {
    let tabs: [MainTabItem]
    @Binding var selection: MainTabItem
    let state: IthacaTVTabBarState
    let reselectAction: () -> (() -> Void)?

    @FocusState private var focusedTab: MainTabItem?
    @Namespace private var plateNamespace

    /// How far below the top of the screen the bar sits.
    private static let topInset: CGFloat = 44
    /// Extra top safe area for the pages: the bar's height, plus a gap, less
    /// the system's own top inset of 60.
    static let pageClearance: CGFloat = 84

    /// How long focus rests on a tab before its page is shown, so a swipe
    /// across the bar doesn't load every page on the way.
    private static let switchDelay: Duration = .milliseconds(300)

    private var isActive: Bool { focusedTab != nil }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(tabs) { tab in
                Button {
                    press(tab)
                } label: {
                    IthacaTVTabBarItem(
                        tab: tab,
                        isSelected: tab == selection,
                        isFocused: focusedTab == tab
                    )
                }
                .buttonStyle(IthacaTVTabBarButtonStyle())
                .focused($focusedTab, equals: tab)
                .matchedGeometryEffect(id: tab, in: plateNamespace)
            }
        }
        // One plate that moves to the focused item. A plate per item fades
        // out on the item focus leaves while another fades in, which blinks.
        .background {
            Capsule()
                .fill(Color.ithacaTextPrimary)
                .matchedGeometryEffect(
                    id: focusedTab ?? selection,
                    in: plateNamespace,
                    isSource: false
                )
                .opacity(isActive ? 1 : 0)
        }
        .padding(8)
        .glassEffect(.regular, in: .capsule)
        .animation(.smooth(duration: 0.22), value: focusedTab)
        .animation(.smooth(duration: 0.22), value: selection)
        // Full width, so Up from anywhere along the top of a page lands in
        // the bar, and on the current tab rather than the nearest one.
        .frame(maxWidth: .infinity)
        .focusSection()
        .defaultFocus($focusedTab, selection, priority: .userInitiated)
        .padding(.top, Self.topInset)
        .ignoresSafeArea(edges: .top)
        // Not quite 0: the focus engine skips fully transparent views, and
        // the bar has to stay reachable with Up while it is out of sight.
        .opacity(isActive ? 1 : 0.011)
        .offset(y: isActive ? 0 : -24)
        .animation(.easeOut(duration: 0.25), value: isActive)
        // Back on the bar goes Home; on Home it leaves the bar's handling
        // to the system, which leaves the app.
        .onExitCommand(perform: selection == .home ? nil : {
            state.isBrowsing = true
            focusedTab = .home
            selection = .home
        })
        .onChange(of: state.focusRequestCount) { focusedTab = selection }
        .onChange(of: focusedTab) { old, new in
            if new == nil {
                state.isBrowsing = false
            } else if old != nil {
                state.isBrowsing = true
            }
        }
        .task(id: focusedTab) {
            guard let tab = focusedTab, tab != selection else { return }
            try? await Task.sleep(for: Self.switchDelay)
            guard !Task.isCancelled else { return }
            selection = tab
        }
    }

    private func press(_ tab: MainTabItem) {
        if tab == selection {
            reselectAction()?()
        } else {
            selection = tab
        }
    }
}

private struct IthacaTVTabBarItem: View {
    let tab: MainTabItem
    let isSelected: Bool
    let isFocused: Bool

    var body: some View {
        Group {
            if tab.isTVBarTool {
                Image(systemName: tab.systemImage)
                    .symbolRenderingMode(.monochrome)
                    .accessibilityLabel(tab.title)
                    .frame(width: 44)
            } else {
                Text(tab.title)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(.body.weight(.medium))
        // Focus is the inverted plate (drawn by the bar), as on the Live TV
        // date pill; the
        // current tab is full-opacity text. No band marks the current tab:
        // the page follows focus, so a band would only linger on the tab
        // focus just left until the page switched.
        .foregroundStyle(
            isFocused
                ? Color.ithacaBackground
                : Color.ithacaTextPrimary.opacity(isSelected ? 1 : 0.6)
        )
        .padding(.horizontal, tab.isTVBarTool ? 18 : 30)
        .padding(.vertical, 14)
        .overlay {
            if tab.isTVBarTool, isFocused {
                // Centred under the item and clear of the bar's glass,
                // without taking any room in the bar's layout.
                GeometryReader { geometry in
                    Text(tab.title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Color.ithacaTextPrimary)
                        .fixedSize()
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: .capsule)
                        .frame(width: geometry.size.width)
                        .offset(y: geometry.size.height + 24)
                }
                .transition(.opacity)
                .accessibilityHidden(true)
            }
        }
    }
}

/// No system focus effect: `IthacaTVTabBarItem` draws its own.
private struct IthacaTVTabBarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// Zero-size helper that takes the Siri Remote's Back press away from the
/// system at the root of a tab, where tvOS would otherwise leave the app.
///
/// A Back-only tap recognizer on the tab bar controller's view sees the press
/// wherever focus is in a tab's page, without each page handling it. The
/// app's own bar sits outside that view and handles Back itself. Anything
/// presented on top (the player, sheets, menus) lives outside it too, so it
/// never sees their presses.
///
/// The recognizer refuses the press, leaving the system's behaviour intact,
/// whenever there is no action or the selected tab has a pushed screen: the
/// navigation stack's own pop must win there.
private struct IthacaTVRootBackInterceptor: UIViewControllerRepresentable {
    let resolveAction: () -> (() -> Void)?

    func makeUIViewController(context: Context) -> IthacaTVRootBackController {
        IthacaTVRootBackController()
    }

    func updateUIViewController(_ uiViewController: IthacaTVRootBackController, context: Context) {
        uiViewController.resolveAction = resolveAction
        uiViewController.installIfNeeded()
    }
}

private final class IthacaTVRootBackController: UIViewController, UIGestureRecognizerDelegate {
    var resolveAction: (() -> (() -> Void)?)?

    private weak var shellTabBarController: UITabBarController?

    private lazy var recognizer: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleBack))
        recognizer.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        // Presses only: a tap on the remote's touch surface is not Back.
        recognizer.allowedTouchTypes = []
        recognizer.delegate = self
        return recognizer
    }()

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        installIfNeeded()
    }

    /// Attaches the recognizer to the shell's tab bar controller, moving it if
    /// SwiftUI has rebuilt that controller since the last look.
    func installIfNeeded() {
        guard let tabBarController = resolvedTabBarController() else { return }
        guard recognizer.view !== tabBarController.view else { return }
        recognizer.view?.removeGestureRecognizer(recognizer)
        tabBarController.view.addGestureRecognizer(recognizer)
        // Each page hides the system tab bar, but only once it has rendered,
        // so it could show for a frame as a page first opens. The shell draws
        // its own bar, so the system one is never drawn at all.
        tabBarController.tabBar.alpha = 0
        shellTabBarController = tabBarController
    }

    @objc private func handleBack() {
        resolveAction?()?()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        guard let tabBarController = shellTabBarController,
              tabBarController.presentedViewController == nil else { return false }
        let selected = tabBarController.selectedViewController ?? tabBarController
        guard resolveAction?() != nil else { return false }
        return !Self.hasPushedScreen(in: selected)
    }

    /// Whether any navigation stack inside `controller` shows more than its
    /// root. SwiftUI's `NavigationStack` is a `UINavigationController` under
    /// the hood, which also covers `NavigationLink(destination:)` pushes that
    /// never appear in the tab's `NavigationPath`.
    private static func hasPushedScreen(in controller: UIViewController) -> Bool {
        if let navigationController = controller as? UINavigationController,
           navigationController.viewControllers.count > 1 {
            return true
        }
        return controller.children.contains { hasPushedScreen(in: $0) }
    }

    private func resolvedTabBarController() -> UITabBarController? {
        // The helper sits beside the `TabView`, not inside it, so the tab bar
        // controller is not in its parent chain. Search from the window root.
        guard let root = view.window?.rootViewController else { return nil }
        return Self.firstTabBarController(in: root)
    }

    private static func firstTabBarController(in controller: UIViewController) -> UITabBarController? {
        if let tabBarController = controller as? UITabBarController {
            return tabBarController
        }
        for child in controller.children {
            if let tabBarController = firstTabBarController(in: child) {
                return tabBarController
            }
        }
        return nil
    }
}
#endif
