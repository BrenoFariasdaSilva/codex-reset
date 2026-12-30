import AppKit
import SwiftUI
import Combine

struct StatusItemPresentation {
    let title: String
    let ringPercent: Int?

    static func make(mode: String, stale: Bool, hasError: Bool,
                     limits: AccountRateLimits?, countdown: String?) -> Self {
        guard mode != "connecting", mode != "none", !stale, let limits else {
            switch mode {
            case "none": return Self(title: "Codex ⚠️", ringPercent: nil)
            case "connecting": return Self(title: "Codex…", ringPercent: nil)
            default: return Self(title: stale || hasError ? "Codex ⚠️" : "Codex…", ringPercent: nil)
            }
        }

        let window = limits.exhaustedWindows.first ?? limits.rateLimits.windows.first
        if limits.availability == .unknown {
            return Self(title: "Codex ?", ringPercent: nil)
        }
        if limits.ordinaryUsageAllowed == false && limits.exhaustedWindows.isEmpty &&
            (limits.rateLimits.rateLimitReachedType == nil || limits.rateLimits.rateLimitReachedType == "none") &&
            limits.rateLimits.spendControlReached != true {
            return Self(title: "Codex ⚠️", ringPercent: nil)
        }
        if limits.availability == .exhausted {
            let title = countdown.map { "⏳ \($0)" } ?? "⏳ " + L("已到上限", "limit reached")
            return Self(title: title, ringPercent: limits.exhaustedWindows.first?.usedPercent)
        }
        guard let window else { return Self(title: "Codex ✓", ringPercent: nil) }
        let label = window.windowDurationMins == 300 ? "5h" :
            (window.windowDurationMins == 10080 ? "1w" : L("用量", "usage"))
        return Self(title: "\(label) \(window.usedPercent)%", ringPercent: window.usedPercent)
    }
}

/// 菜单栏控制器：用量进度环 + 百分比文本 + 弹出面板
@MainActor
final class MenuBarController: NSObject {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private let model: AppModel
    /// 独立设置窗口（右上角齿轮打开）
    private var settingsWindow: NSWindow?
    private var cancellables: Set<AnyCancellable> = []
    private var titleTimer: Timer?

    init(model: AppModel) {
        self.model = model
        super.init()
        setup()
    }

    // Both hosting controllers inherit the app appearance, including live system changes.
    static func bindAppearance(model: AppModel) -> AnyCancellable {
        model.$appearance.sink { NSApplication.shared.appearance = $0.override }
    }

    private func setup() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            button.imagePosition = .imageLeading
            button.title = "Codex…"
            button.action = #selector(togglePopover)
            button.target = self
            button.toolTip = L("Codex 用量监控", "Codex usage monitor")
        }

        let rootView = ContentView(onOpenSettings: { [weak self] in
            self?.showSettingsWindow()
        }).environmentObject(model)
        let hosting = NSHostingController(rootView: rootView)
        popover = NSPopover()
        popover.contentSize = NSSize(width: 400, height: 760)
        popover.behavior = .transient
        popover.contentViewController = hosting

        Self.bindAppearance(model: model).store(in: &cancellables)

        // 数据变化时刷新标题
        model.$rateLimits
            .combineLatest(model.$connectionMode, model.$quotaIsStale, model.$lastError)
            .sink { [weak self] _, _, _, _ in
                Task { @MainActor in self?.updateTitle() }
            }
            .store(in: &cancellables)
        model.$presentationRevision
            .sink { [weak self] _ in
                Task { @MainActor in self?.updateTitle() }
            }
            .store(in: &cancellables)

        model.$language
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.settingsWindow?.title = L("CodexReset 设置", "CodexReset Settings")
            }
            .store(in: &cancellables)

        // 每秒刷新倒计时
        titleTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateTitle() }
        }
        updateTitle()
    }

    private func updateTitle() {
        guard let button = statusItem.button else { return }
        let presentation = StatusItemPresentation.make(
            mode: model.connectionMode, stale: model.quotaIsStale,
            hasError: model.lastError != nil, limits: model.rateLimits,
            countdown: model.countdownText()
        )
        button.image = presentation.ringPercent.map(usageRingImage(percent:))
        button.title = presentation.title
    }

    /// 绘制用量进度环（深/浅菜单栏均清晰）：灰底环 + 彩色用量弧
    private func usageRingImage(percent: Int) -> NSImage {
        let pct = min(max(percent, 0), 100)
        // 2 倍尺寸绘制，缩小后更锐利
        let backing = NSImage(size: NSSize(width: 36, height: 36))
        backing.lockFocus()
        let rect = NSRect(x: 4, y: 4, width: 28, height: 28)
        let lineWidth: CGFloat = 4.5

        // 底环（自适应明暗外观）
        let track = NSBezierPath(ovalIn: rect)
        track.lineWidth = lineWidth
        NSColor.tertiaryLabelColor.setStroke()
        track.stroke()

        if pct > 0 {
            let arcColor: NSColor = pct >= 100
                ? .systemRed
                : (pct >= 80 ? .systemOrange : .systemGreen)
            let frac = CGFloat(pct) / 100.0
            let arc = NSBezierPath()
            arc.lineWidth = lineWidth
            arc.lineCapStyle = .round
            arc.appendArc(
                withCenter: NSPoint(x: rect.midX, y: rect.midY),
                radius: rect.width / 2,
                startAngle: 90,          // 12 点方向开始
                endAngle: 90 - 360 * frac, // 顺时针扫过 used%
                clockwise: true
            )
            arcColor.setStroke()
            arc.stroke()
        }
        backing.unlockFocus()
        backing.size = NSSize(width: 18, height: 18)
        return backing
    }

    /// 打开独立设置窗口（右上角齿轮）：只创建一次，再次点击时前置
    private func showSettingsWindow() {
        let win = settingsWindow ?? Self.makeSettingsWindow(model: model)
        settingsWindow = win
        win.title = L("CodexReset 设置", "CodexReset Settings")
        if !win.isVisible {
            // 在弹出面板所在屏幕居中
            if let screen = popover.contentViewController?.view.window?.screen ?? NSScreen.main {
                let rect = screen.visibleFrame
                win.setFrameOrigin(NSPoint(
                    x: rect.midX - win.frame.width / 2,
                    y: rect.midY - win.frame.height / 2
                ))
            }
        }
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func makeSettingsWindow(model: AppModel) -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsPanelView().environmentObject(model))
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .utilityWindow]
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        return window
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            model.refreshAccessibility()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}
