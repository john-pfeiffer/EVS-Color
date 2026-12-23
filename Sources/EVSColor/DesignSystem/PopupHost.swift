import AppKit
import SwiftUI

/// One row of a dropdown menu.
struct EVSMenuItem: Identifiable {
    enum Kind {
        case action, separator, caption
    }

    let id = UUID()
    var kind = Kind.action
    var title = ""
    var isSelected = false
    var isEnabled = true
    var isDestructive = false
    var action: () -> Void = {}
    /// A second action at the end of the row, such as deleting a saved preset. It shows
    /// while the row is highlighted; from the keyboard, Delete triggers it.
    var trailingIcon: String?
    var trailingLabel = ""
    var trailingAction: (() -> Void)?

    static var separator: EVSMenuItem {
        EVSMenuItem(kind: .separator)
    }

    static func caption(_ title: String) -> EVSMenuItem {
        EVSMenuItem(kind: .caption, title: title)
    }

    static func action(_ title: String, selected: Bool = false, enabled: Bool = true, destructive: Bool = false,
                       action: @escaping () -> Void) -> EVSMenuItem {
        EVSMenuItem(title: title, isSelected: selected, isEnabled: enabled, isDestructive: destructive, action: action)
    }

    var height: CGFloat {
        switch kind {
        case .action: return 28
        case .separator: return 9
        case .caption: return 24
        }
    }
}

/// Owns the menus and tooltips drawn over the window. There is one per app; the
/// `PopupLayer` at the root of the window draws whatever it holds.
@MainActor
final class PopupCenter: ObservableObject {
    static let shared = PopupCenter()

    struct Menu: Identifiable {
        let id = UUID()
        /// The control that opened it, which stays highlighted while the menu is up.
        var owner: UUID?
        var anchor: CGRect
        var items: [EVSMenuItem]
        var minWidth: CGFloat
        var alignTrailing: Bool
    }

    struct Tip: Identifiable {
        let id = UUID()
        var text: String
        var anchor: CGRect
    }

    @Published private(set) var menu: Menu?
    @Published var highlighted: Int?
    @Published private(set) var tip: Tip?

    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var tipTask: Task<Void, Never>?
    private var tipOwner: UUID?
    private var lastTipHidden = Date.distantPast

    init() {
        // Any click or scroll puts tooltips away.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            self?.hideTip()
            return event
        }
    }

    var isMenuOpen: Bool { menu != nil }

    // MARK: Menus

    /// Opens a menu beside `anchor` (a frame in window coordinates, top-left origin).
    func presentMenu(
        owner: UUID? = nil, anchor: CGRect, items: [EVSMenuItem], minWidth: CGFloat = 0, alignTrailing: Bool = false
    ) {
        hideTip()
        highlighted = nil
        menu = Menu(owner: owner, anchor: anchor, items: items, minWidth: minWidth, alignTrailing: alignTrailing)
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.handleKey(event) else { return event }
                return nil
            }
        }
    }

    func dismissMenu() {
        menu = nil
        highlighted = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }

    func activate(_ index: Int) {
        guard let menu, menu.items.indices.contains(index) else { return }
        let item = menu.items[index]
        guard item.kind == .action, item.isEnabled else { return }
        // The menu goes away at once; the action never waits for the fade. It runs on
        // the next turn of the run loop so one that opens a panel is not inside the click.
        dismissMenu()
        DispatchQueue.main.async {
            item.action()
        }
    }

    func activateTrailing(_ index: Int) {
        guard let menu, menu.items.indices.contains(index), let action = menu.items[index].trailingAction else { return }
        dismissMenu()
        DispatchQueue.main.async {
            action()
        }
    }

    private func moveHighlight(_ delta: Int) {
        guard let menu else { return }
        let selectable = menu.items.indices.filter { menu.items[$0].kind == .action && menu.items[$0].isEnabled }
        guard !selectable.isEmpty else { return }
        if let current = highlighted, let position = selectable.firstIndex(of: current) {
            highlighted = selectable[(position + delta + selectable.count) % selectable.count]
        } else if let selected = selectable.first(where: { menu.items[$0].isSelected }) {
            highlighted = selected
        } else {
            highlighted = delta > 0 ? selectable.first : selectable.last
        }
    }

    /// While a menu is open it owns the keyboard: arrows move, Return chooses, Escape closes.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard menu != nil else { return false }
        if event.modifierFlags.contains(.command) {
            return false
        }
        switch event.keyCode {
        case 125: moveHighlight(1)
        case 126: moveHighlight(-1)
        case 36, 76, 49:
            if let highlighted {
                activate(highlighted)
            }
        case 51, 117:
            if let highlighted {
                activateTrailing(highlighted)
            }
        case 53: dismissMenu()
        default: break
        }
        return true
    }

    // MARK: Tooltips

    /// A tooltip waits before it first appears. Once one has shown, moving to a
    /// neighbouring control shows the next at once, so a row of buttons can be scanned.
    func pointerEntered(owner: UUID, text: String, anchor: AnchorBox) {
        tipTask?.cancel()
        tipOwner = owner
        guard menu == nil else { return }
        if tip != nil || Date().timeIntervalSince(lastTipHidden) < 0.4 {
            tip = Tip(text: text, anchor: anchor.frame)
            return
        }
        tipTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled, let self, self.tipOwner == owner, self.menu == nil else { return }
            self.tip = Tip(text: text, anchor: anchor.frame)
        }
    }

    func pointerExited(owner: UUID) {
        guard tipOwner == owner else { return }
        tipOwner = nil
        hideTip()
    }

    func hideTip() {
        tipTask?.cancel()
        tipTask = nil
        if tip != nil {
            tip = nil
            lastTipHidden = Date()
        }
    }
}

/// The menu itself: a raised panel of rows. Also drawn on its own in the gallery.
struct EVSMenuPanel: View {
    let items: [EVSMenuItem]
    let width: CGFloat
    var highlighted: Int?
    var onHighlight: (Int?) -> Void = { _ in }
    var onActivate: (Int) -> Void = { _ in }
    var onTrailing: (Int) -> Void = { _ in }

    static let maxHeight: CGFloat = 372
    private static let padding: CGFloat = 4

    static func naturalHeight(of items: [EVSMenuItem]) -> CGFloat {
        items.reduce(padding * 2) { $0 + $1.height }
    }

    static func height(of items: [EVSMenuItem]) -> CGFloat {
        min(maxHeight, naturalHeight(of: items))
    }

    /// Wide enough for the longest title, within reason; longer ones are cut in the middle.
    static func width(for items: [EVSMenuItem], atLeast minimum: CGFloat) -> CGFloat {
        let longest = items.map { $0.title.count }.max() ?? 0
        let wanted = CGFloat(longest) * 6.8 + 56
        return max(minimum, min(wanted, 340))
    }

    var body: some View {
        let hasChecks = items.contains { $0.isSelected }
        Group {
            if Self.naturalHeight(of: items) > Self.maxHeight {
                ScrollViewReader { proxy in
                    ScrollView {
                        rows(hasChecks: hasChecks)
                    }
                    .scrollIndicators(.never)
                    .onChange(of: highlighted) { _, index in
                        if let index {
                            proxy.scrollTo(index)
                        }
                    }
                }
            } else {
                rows(hasChecks: hasChecks)
            }
        }
        .frame(width: width, height: Self.height(of: items), alignment: .top)
        .raisedSurface(radius: Theme.Radius.surface)
    }

    private func rows(hasChecks: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                row(index: index, item: item, hasChecks: hasChecks)
                    .id(index)
            }
        }
        .padding(Self.padding)
    }

    @ViewBuilder private func row(index: Int, item: EVSMenuItem, hasChecks: Bool) -> some View {
        switch item.kind {
        case .separator:
            Rectangle()
                .fill(Theme.Palette.surfaceRaised)
                .frame(height: 1)
                .padding(.vertical, Theme.Space.x1)
                .padding(.horizontal, Theme.Space.x2)
        case .caption:
            Text(item.title)
                .font(Theme.Typography.small)
                .foregroundStyle(Theme.Palette.textQuiet)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.x2)
                .frame(height: item.height)
        case .action:
            let isHighlighted = highlighted == index && item.isEnabled
            HStack(spacing: Theme.Space.x2) {
                if hasChecks {
                    // The slot is kept for every row, so titles line up whether ticked or not.
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .opacity(item.isSelected ? 1 : 0)
                        .frame(width: Theme.Space.x3)
                }
                Text(item.title)
                    .font(Theme.Typography.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: Theme.Space.x2)
                if let icon = item.trailingIcon, item.trailingAction != nil {
                    Button {
                        onTrailing(index)
                    } label: {
                        // The whole end of the row is the target.
                        Image(systemName: icon)
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: item.height, height: item.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.Palette.textTertiary)
                    .opacity(isHighlighted ? 1 : 0)
                    .accessibilityLabel(item.trailingLabel)
                }
            }
            .foregroundStyle(!item.isEnabled ? Theme.Palette.textDisabled : item.isDestructive ? Theme.Palette.negative : Theme.Palette.textPrimary)
            .padding(.leading, Theme.Space.x2)
            .padding(.trailing, item.trailingAction != nil ? 0 : Theme.Space.x2)
            .frame(height: item.height)
            // Row radius plus the panel's padding equals the panel's radius.
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.surface - Self.padding, style: .continuous)
                    .fill(isHighlighted ? Theme.Palette.hover : Color.clear)
            )
            .contentShape(Rectangle())
            .onHover { inside in
                if inside {
                    onHighlight(index)
                } else if highlighted == index {
                    onHighlight(nil)
                }
            }
            .onTapGesture {
                onActivate(index)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
        }
    }
}

/// Draws the open menu and the current tooltip above everything else in the window.
struct PopupLayer: View {
    @ObservedObject var center: PopupCenter

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if let menu = center.menu {
                    // A click anywhere outside closes the menu and is not passed on.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            center.dismissMenu()
                        }
                        .transition(.identity)
                    MenuPresenter(center: center, menu: menu, container: proxy.size)
                        .id(menu.id)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
                if let tip = center.tip {
                    TipView(tip: tip, container: proxy.size)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .animation(Theme.Motion.exit, value: center.menu?.id)
            .animation(Theme.Motion.quick, value: center.tip != nil)
        }
    }
}

private struct MenuPresenter: View {
    @ObservedObject var center: PopupCenter
    let menu: PopupCenter.Menu
    let container: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        let wanted = EVSMenuPanel.width(for: menu.items, atLeast: max(menu.minWidth, menu.anchor.width))
        let width = min(wanted, max(container.width - 16, 120))
        let height = EVSMenuPanel.height(of: menu.items)
        let fitsBelow = menu.anchor.maxY + 4 + height <= container.height - 8
        let y = fitsBelow ? menu.anchor.maxY + 4 : max(8, menu.anchor.minY - 4 - height)
        let rawX = menu.alignTrailing ? menu.anchor.maxX - width : menu.anchor.minX
        let x = min(max(8, rawX), max(8, container.width - width - 8))
        // The menu grows out of its trigger: the corner nearest the trigger stays put,
        // also when the menu has had to open upwards.
        let origin = UnitPoint(x: menu.alignTrailing ? 1 : 0, y: fitsBelow ? 0 : 1)
        EVSMenuPanel(
            items: menu.items,
            width: width,
            highlighted: center.highlighted,
            onHighlight: { center.highlighted = $0 },
            onActivate: { center.activate($0) },
            onTrailing: { center.activateTrailing($0) }
        )
        .scaleEffect(shown || reduceMotion ? 1 : 0.97, anchor: origin)
        .opacity(shown ? 1 : 0)
        .offset(x: x, y: y)
        .onAppear {
            withAnimation(Theme.Motion.enter) {
                shown = true
            }
        }
    }
}

private struct TipView: View {
    let tip: PopupCenter.Tip
    let container: CGSize

    var body: some View {
        let estimatedWidth = CGFloat(tip.text.count) * 6.2 + 16
        let height = EVSTipLabel.height
        let gap = Theme.Space.x2
        let fitsBelow = tip.anchor.maxY + gap + height <= container.height - gap
        let y = fitsBelow ? tip.anchor.maxY + gap + height / 2 : tip.anchor.minY - gap - height / 2
        let x = min(max(estimatedWidth / 2 + gap, tip.anchor.midX), max(estimatedWidth / 2 + gap, container.width - estimatedWidth / 2 - gap))
        EVSTipLabel(text: tip.text)
            .position(x: x, y: y)
    }
}

/// The tooltip itself: a light label with dark text, the reverse of the interface.
struct EVSTipLabel: View {
    let text: String

    static let height: CGFloat = 24

    var body: some View {
        Text(text)
            .font(Theme.Typography.small)
            .foregroundStyle(Theme.Palette.onActive)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Theme.Space.x2)
            .frame(height: Self.height)
            .background(GrainLayer(tone: .onLight).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)))
            .background(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous).fill(Theme.Palette.active))
            .shadow(color: Color.black.opacity(0.35), radius: 6, x: 0, y: 3)
    }
}

private struct TooltipModifier: ViewModifier {
    let text: String
    @Environment(\.isBehindModal) private var behindModal
    @State private var anchor = AnchorBox()
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .background(AnchorReader(box: anchor))
            .onHover { inside in
                if inside && !behindModal {
                    PopupCenter.shared.pointerEntered(owner: owner, text: text, anchor: anchor)
                } else {
                    PopupCenter.shared.pointerExited(owner: owner)
                }
            }
            .onDisappear {
                PopupCenter.shared.pointerExited(owner: owner)
            }
    }
}

extension View {
    /// A short label shown beside the control when the pointer rests on it.
    @ViewBuilder func evsTooltip(_ text: String?) -> some View {
        if let text, !text.isEmpty {
            modifier(TooltipModifier(text: text))
        } else {
            self
        }
    }
}

/// Gives a control an `open` action that shows a menu anchored to the control, and
/// tells it while that menu is up, so it can stay highlighted.
///
/// Like the Mac's own menus, the menu opens as the mouse button goes down rather than
/// when it comes back up. The `open` action remains for the keyboard and VoiceOver.
struct MenuAnchor<Content: View>: View {
    var alignTrailing = false
    var minWidth: CGFloat = 0
    let items: () -> [EVSMenuItem]
    @ViewBuilder let content: (_ open: @escaping () -> Void, _ isOpen: Bool) -> Content
    @ObservedObject private var center = PopupCenter.shared
    @State private var anchor = AnchorBox()
    @State private var owner = UUID()
    @GestureState private var isPressing = false
    @State private var openedByPress = false

    var body: some View {
        content({
            // The click that follows a press has nothing left to do.
            guard !openedByPress else { return }
            present()
        }, center.menu?.owner == owner)
        .background(AnchorReader(box: anchor))
        .simultaneousGesture(DragGesture(minimumDistance: 0).updating($isPressing) { _, pressing, _ in
            pressing = true
        })
        .onChange(of: isPressing) { _, pressing in
            if pressing {
                guard center.menu?.owner != owner else { return }
                openedByPress = true
                present()
            } else {
                // After the control has seen the same release.
                DispatchQueue.main.async {
                    openedByPress = false
                }
            }
        }
    }

    private func present() {
        center.presentMenu(
            owner: owner, anchor: anchor.frame, items: items(), minWidth: minWidth, alignTrailing: alignTrailing)
    }
}

/// A field showing the current choice; clicking it opens a menu of the others.
struct EVSDropdown: View {
    let title: String
    var label = ""
    let items: () -> [EVSMenuItem]

    var body: some View {
        MenuAnchor(items: items) { open, isOpen in
            Button(action: open) {
                HStack(spacing: 0) {
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: Theme.Space.x2)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.Palette.textQuiet)
                }
            }
            .evsButtonStyle(EVSFieldButtonStyle(isOpen: isOpen))
            .accessibilityLabel(label.isEmpty ? title : "\(label), \(title)")
        }
    }
}
