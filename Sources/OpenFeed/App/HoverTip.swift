import AppKit

/// 状态栏那格的悬停提示，自己画。
///
/// 系统 tooltip（`button.toolTip`）在这个格子上会收不掉：这个 app 是后台 agent，
/// 指针离开格子走向别人家的窗口时拿不到「离开」，提示就永远压在屏幕上。
/// 这里改成自己判指针在不在格子里——离开、按下鼠标、开面板都一定收。
final class HoverTip {
    /// 指针停在格子上多久才出提示。
    private static let dwell: TimeInterval = 0.6

    private let panel: NSPanel
    private let pill = PillView()
    private var inside = false
    private var pending: DispatchWorkItem?
    private var monitors: [Any] = []
    private let text: () -> String
    private let anchor: () -> NSRect?

    init(text: @escaping () -> String, anchor: @escaping () -> NSRect?) {
        self.text = text
        self.anchor = anchor
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        panel.contentView = pill
    }

    var isShown: Bool { panel.isVisible }

    func start() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let handler: (NSEvent) -> Void = { [weak self] event in
            self?.track(pressed: event.type != .mouseMoved)
        }
        // 事件监视器都在主线程回调。
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            handler(event)
            return event
        }) {
            monitors.append(local)
        }
    }

    func hide() {
        pending?.cancel()
        pending = nil
        inside = false
        if panel.isVisible { panel.orderOut(nil) }
    }

    /// 文案跟着状态变（比如拉取时那句进度）：开着就按新的重画一次。
    func refreshIfShown() {
        if panel.isVisible { show() }
    }

    private func track(pressed: Bool) {
        guard !pressed, let frame = anchor(), frame.contains(NSEvent.mouseLocation) else {
            hide()
            return
        }
        guard !inside else { return }
        inside = true
        let work = DispatchWorkItem { [weak self] in self?.show() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.dwell, execute: work)
    }

    private func show() {
        pending = nil
        guard let frame = anchor(), frame.contains(NSEvent.mouseLocation) else {
            hide()
            return
        }
        let size = pill.fit(text())
        var origin = NSPoint(x: frame.midX - size.width / 2, y: frame.minY - size.height - 5)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) })
            ?? NSScreen.main {
            origin.x = min(max(origin.x, screen.frame.minX + 6), screen.frame.maxX - size.width - 6)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
    }
}

/// 深色胶囊 + 一行字，照着系统 tooltip 的样子画。
final class PillView: NSView {
    private var line = NSAttributedString()
    private var textSize = NSSize.zero

    @discardableResult
    func fit(_ text: String) -> NSSize {
        line = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5),
            .foregroundColor: NSColor.white
        ])
        textSize = line.size()
        needsDisplay = true
        return NSSize(width: ceil(textSize.width) + 22, height: ceil(textSize.height) + 11)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.16, alpha: 0.96).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7).fill()
        line.draw(at: NSPoint(x: (bounds.width - textSize.width) / 2,
                              y: (bounds.height - textSize.height) / 2))
    }
}
