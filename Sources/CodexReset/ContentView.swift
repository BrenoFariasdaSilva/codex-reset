import SwiftUI

/// 主面板：单屏展示用量、倒计时、暂停对话与操作
struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    /// 右上角「设置」回调（由 MenuBarController 注入：打开独立设置窗口）
    private let onOpenSettings: (() -> Void)?
    /// 全部对话模块展开状态（默认收起）
    @State private var allExpanded = false
    /// 自定义指令输入区展开状态（默认收起）
    @State private var commandExpanded = false
    /// 当前 Tab：0=概览 1=用量历史 2=日志
    @State private var selectedTab = 0
    /// 是否在概览中显示「全部对话」模块
    @AppStorage("showAllThreads") private var showAllThreads = true

    init(onOpenSettings: (() -> Void)? = nil) {
        self.onOpenSettings = onOpenSettings
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            // 用量摘要固定在顶部，切换 Tab 时仍保留
            usageSection
            Divider()
            Picker("", selection: $selectedTab) {
                Text(L("概览", "Overview")).tag(0)
                Text(L("用量历史", "Usage History")).tag(1)
                Text(L("日志", "Log")).tag(2)
            }
            .pickerStyle(.segmented)
            // Tab 内容占满剩余高度：顶部对齐，概览内「立即继续」卡片置底
            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 380, height: 720, alignment: .top)
        .background(PanelStyle.background)
        .onAppear {
            model.refreshAccessibility()
            model.refreshAllThreads()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAccessibility()
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case 0: overviewTab
        case 1: historyTab
        default: logTab
        }
    }

    /// 概览：暂停对话 + 全部对话（可隐藏）+ 自动继续模块（沉底）
    private var overviewTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !model.interruptionsCurrent {
                        Text(L("无法刷新暂停状态", "Couldn’t refresh paused chats"))
                            .font(.caption)
                    }
                    pausedSection(model.usageLimitedThreads, limited: true)
                    Divider()
                    pausedSection(model.otherPausedThreads, limited: false)
                    if showAllThreads {
                        Divider()
                        allSection
                    }
                }
            }
            controlsSection
        }
    }

    /// 用量历史：5 小时窗口时间线
    private var historyTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("5小时窗口时间线", "5-hour window timeline"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L("共 \(model.resetHistory.count) 个窗口", "\(model.resetHistory.count) windows"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if model.resetHistory.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("暂无记录", "No records yet"))
                    Text(L("App 启动后每 30 秒采样一次，用量窗口重置时自动记录一个点",
                           "Sampled every 30s after launch; a point is recorded automatically when a usage window resets."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(model.resetHistory.enumerated()), id: \.element.id) { idx, evt in
                            HStack(alignment: .top, spacing: 8) {
                                VStack(spacing: 0) {
                                    Circle()
                                        .fill(idx == 0 ? Color.blue : Color.gray.opacity(0.6))
                                        .frame(width: 8, height: 8)
                                    if idx < model.resetHistory.count - 1 {
                                        Rectangle()
                                            .fill(Color.gray.opacity(0.25))
                                            .frame(width: 2, height: 30)
                                    }
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(L("\(timeText(evt.windowStart)) 窗口开始", "\(timeText(evt.windowStart)) window start"))
                                            .font(.subheadline)
                                        if idx == 0 && !model.quotaIsStale && model.rateLimits?.rateLimits.windows.contains(where: {
                                            $0.windowDurationMins == 300 && $0.resetsAt == Int(evt.nextResetAt.timeIntervalSince1970)
                                        }) == true {
                                            Text(L("当前", "Now"))
                                                .font(.caption2)
                                                .foregroundStyle(.primary)
                                        }
                                    }
                                    Text(L("下次重置：\(timeText(evt.nextResetAt)) · 记录时用量 \(Int(evt.usedPercent))%",
                                           "Next reset: \(timeText(evt.nextResetAt)) · usage at record: \(Int(evt.usedPercent))%"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
                .frame(maxHeight: 380)
            }
        }
    }

    private func timeText(_ date: Date) -> String {
        TimePresentation().dateAndTime(date)
    }

    /// 底部：辅助功能状态（左）+ 退出（右）
    private var footer: some View {
        HStack(spacing: 8) {
            if model.accessibilityAuthorized {
                Label(L("辅助功能已授权", "Accessibility granted"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(PanelStyle.success)
            } else {
                Label(L("此版本未获辅助功能权限", "Accessibility off for this build"),
                      systemImage: "info.circle")
                    .foregroundStyle(.secondary)
                    .help(L("自动继续无需辅助功能。若开关已开启，请移除旧条目并重新添加当前安装的应用。",
                            "Auto-continue works without Accessibility. If already enabled, remove the old entry and add the installed app again."))
                Button(L("系统设置…", "Settings…")) {
                    model.openAccessibilitySettings()
                }
                .font(.caption)
            }
            Spacer()
            Button(L("退出", "Quit")) {
                model.quit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .font(.caption)
        .lineLimit(1)
    }

    // MARK: - 状态头

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(statusText)
                .font(.headline)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
            Spacer()
            // 右上角：设置（打开独立设置窗口）
            Button {
                onOpenSettings?()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L("设置", "Settings"))
        }
    }

    private var statusColor: Color {
        guard !model.quotaIsStale, let rl = model.rateLimits else { return .gray }
        if rl.availability == .exhausted { return .red }
        if rl.availability == .unknown { return .gray }
        if rl.availability == .available && rl.rateLimits.windows.isEmpty { return .green }
        guard let highest = rl.rateLimits.windows.map(\.usedPercent).max() else { return .gray }
        return highest >= 80 ? .orange : .green
    }

    private var statusText: String {
        if model.quotaIsStale { return L("用量数据已过期", "Usage data is stale") }
        guard let rl = model.rateLimits else {
            return model.lastError == nil ? L("连接中…", "Connecting…") : L("用量数据不可用", "Usage data unavailable")
        }
        if rl.ordinaryUsageAllowed == false && rl.exhaustedWindows.isEmpty &&
            (rl.rateLimits.rateLimitReachedType == nil || rl.rateLimits.rateLimitReachedType == "none") &&
            rl.rateLimits.spendControlReached != true {
            return L("用量权限不可用", "Usage permission unavailable")
        }
        if rl.availability == .exhausted {
            if let cd = model.countdownText() {
                return L("已到用量上限 · 预计 \(cd) 后重置", "Usage limit reached · resets in \(cd)")
            }
            return L("已到用量上限", "Usage limit reached")
        }
        return rl.availability == .available ? L("用量正常", "Usage OK") : L("用量状态不可用", "Usage status unavailable")
    }

    // MARK: - 用量（固定显示在顶部）

    private var usageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let rl = model.rateLimits {
                ForEach(Array(rl.rateLimits.windows.enumerated()), id: \.offset) { _, window in
                    windowBar(title: windowTitle(window), window: window, color: window.windowDurationMins == 10080 ? .blue : .orange)
                }
                if rl.rateLimits.windows.isEmpty {
                    Text(L("暂无可用的用量窗口数据", "No usage window data available"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.quotaIsStale {
                    Text(L("上次读取的数据；正在重试", "Last known data; retrying"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text(L("计划：", "Plan: ") + (rl.rateLimits.planType ?? "?"))
                    Spacer()
                    if let balance = rl.rateLimits.credits?.balance {
                        Text(L("点数余额：", "Credit balance: ") + balance)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                HStack {
                    if model.lastError == nil { ProgressView().controlSize(.small) }
                    Text(model.lastError == nil ? L("读取用量中…", "Reading usage…") : L("暂时无法读取用量", "Usage data unavailable"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func windowTitle(_ window: RateLimitWindow) -> String {
        switch window.windowDurationMins {
        case 300: return L("5小时用量", "5h usage")
        case 10080: return L("1周用量", "1 week")
        case .some(let minutes): return L("\(minutes)分钟", "\(minutes)m")
        case nil: return L("用量窗口", "Usage window")
        }
    }

    private func windowBar(title: String, window: RateLimitWindow, color: Color) -> some View {
        let percent = window.usedPercent
        let reset = resetText(window)
        return HStack(spacing: 8) {
            Text(title)
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: 80, alignment: .leading)
            ProgressView(value: Double(percent), total: 100)
                .tint(percent >= 100 ? .red : color)
                // AppKit resets the indicator tint when its appearance changes.
                .id(colorScheme)
            Text("\(percent)%")
                .font(.caption)
                .monospacedDigit()
                .frame(width: 38, alignment: .trailing)
            Text(reset)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .minimumScaleFactor(0.85)
                .frame(width: 138, alignment: .trailing)
                .help(L("重置时间：", "Reset: ") + reset + " · " +
                      L("系统时区：", "System time zone: ") + TimePresentation().timeZoneLabel)
        }
    }

    private func resetText(_ window: RateLimitWindow) -> String {
        TimePresentation().futureReset(window.resetsAt) ?? "--"
    }

    // MARK: - 暂停对话（按项目分组）

    /// 按项目路径分组，保留「最新在前」的原始顺序
    private func groupByProject(_ threads: [PausedThread]) -> [(name: String, threads: [PausedThread])] {
        let groups = Dictionary(grouping: threads, by: \.cwd)
        var seen = Set<String>()
        return threads.compactMap { chat in
            let key = chat.cwd
            guard seen.insert(key).inserted else { return nil }
            let name = key.isEmpty ? L("未分类", "Uncategorized") : (key as NSString).lastPathComponent
            return (name, groups[key] ?? [])
        }
    }

    private func selectionButton(_ chats: [PausedThread]) -> some View {
        let ids = Set(chats.map(\.threadId))
        let checked = ids.isSubset(of: model.selectedThreadIds)
        return Button(checked ? L("取消全选", "Deselect all") : L("全选", "Select all")) {
            model.setSelected(ids, !checked)
        }
        .font(.caption)
    }

    private func pausedSection(_ chats: [PausedThread], limited: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                if limited {
                    Label(L("用量受限的对话（\(chats.count)）", "Usage-limited chats (\(chats.count))"),
                          systemImage: "pause.circle.fill")
                        .font(.subheadline.bold())
                        .foregroundStyle(PanelStyle.highlight)
                } else {
                    Text(L("其他暂停的对话（\(chats.count)）", "Other paused chats (\(chats.count))"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !chats.isEmpty { selectionButton(chats) }
            }
            if limited && chats.isEmpty && model.interruptionsCurrent {
                Text(L("没有因用量限制中断的对话", "No chats interrupted by a usage limit"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !chats.isEmpty {
                Text(limited ? L("右侧为中断时的恢复提示", "Recovery hint at failure shown on the right")
                     : L("无法确认自动选择所需的信息", "Missing details for automatic selection"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                threadGroups(chats, showRecovery: true)
            }
        }
    }

    private func threadGroups(_ chats: [PausedThread], showRecovery: Bool) -> some View {
        ForEach(Array(groupByProject(chats).enumerated()), id: \.offset) { _, group in
            Text(group.name)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            ForEach(group.threads, id: \.threadId) { chat in
                threadRow(chat, showRecovery: showRecovery)
            }
        }
    }

    // MARK: - 全部对话（默认收起，可勾选任意对话参与自动继续）

    private var allSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                // 标题行：点击折叠/展开
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { allExpanded.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: allExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(L("全部对话（\(model.allThreads.count)）", "All chats (\(model.allThreads.count))"))
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(allExpanded
                      ? L("收起", "Collapse")
                      : L("展开全部对话", "Expand all chats"))

                Spacer()

                if allExpanded, !model.allThreads.isEmpty {
                    selectionButton(model.allThreads)
                }
            }

            if allExpanded {
                threadGroups(model.allThreads, showRecovery: false)
            }
        }
    }

    private func threadRow(_ paused: PausedThread, showRecovery: Bool) -> some View {
        Toggle(isOn: Binding(
            get: { model.isSelected(paused.threadId) },
            set: { model.setSelected([paused.threadId], $0) }
        )) {
            HStack(spacing: 6) {
                Text("–")
                    .foregroundStyle(.secondary)
                Text(paused.title)
                    .font(.subheadline)
                    .lineLimit(1)
                    .help(L("双击在 Codex 中打开该对话", "Double-click to open in Codex"))
                Spacer(minLength: 4)
                if showRecovery, let hint = paused.recoveryHint {
                    if let instant = TimePresentation().absoluteRecoveryHint(hint, failedAt: CodexTimestamp.seconds(paused.failedAt)) {
                        Text(TimePresentation().dateAndTime(instant))
                            .font(.caption)
                            .foregroundStyle(PanelStyle.highlight)
                            .help(L("系统时区：", "System time zone: ") + TimePresentation().timeZoneLabel)
                    } else {
                        Text(cleanHint(hint))
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(PanelStyle.highlight)
                            .help(L("失败时 Codex 的恢复提示：", "Codex recovery hint at failure: ") + hint)
                    }
                }
            }
            .contentShape(Rectangle())
            // 双击在 Codex 中打开该对话
            .onTapGesture(count: 2) {
                model.openInCodex(threadId: paused.threadId)
            }
        }
        .toggleStyle(.checkbox)
    }

    private func cleanHint(_ hint: String) -> String {
        hint.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    // MARK: - 控制（自动继续模块）

    /// 轻拟物卡片：自适应背景和描边
    private func softCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            )
    }

    private var controlsSection: some View {
        softCard {
            // 主开关：用量恢复后自动继续
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("用量恢复后自动继续", "Auto-continue after usage resets"))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                    Text(L("配额确认可用后，仅恢复已勾选且最新轮次因用量失败的对话",
                           "After quota is confirmed available, resume selected chats whose latest turn failed at the usage limit."))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $model.autoContinue)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            Divider()

            // 指令输入（默认收起，点标题展开）
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { commandExpanded.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: commandExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(L("指令", "Command"))
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !commandExpanded, !model.continueCommand.isEmpty {
                            Text(model.continueCommand)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: 140, alignment: .trailing)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("展开自定义指令", "Show custom command"))

                if commandExpanded {
                    TextField(L("继续", "Continue"), text: $model.continueCommand)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
            }

            // 立即继续（大按钮）
            Button {
                Task { await model.manualContinue() }
            } label: {
                HStack(spacing: 6) {
                    if model.isWorking {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        Text(L("继续中…", "Continuing…"))
                    } else {
                        Image(systemName: "paperplane.fill")
                        Text(L("立即继续", "Continue Now"))
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: PanelStyle.buttonGradient,
                                startPoint: .top, endPoint: .bottom
                            )
                        )
                )
            }
            .buttonStyle(.plain)
            .disabled(model.isWorking)
        }
    }

    // MARK: - 日志 Tab（文案按当前语言显示，切换语言后旧日志也会跟随切换）

    private var logTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("运行日志", "Activity log"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L("共 \(model.logLines.count) 条", "\(model.logLines.count) entries"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if model.logLines.isEmpty {
                Text(L("暂无日志", "No logs yet"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(model.logLines.enumerated().reversed()), id: \.offset) { _, entry in
                            Text("[\(TimePresentation().logTime(entry.time))] \(entry.display)")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxHeight: 400)
                .frame(maxWidth: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
                .cornerRadius(6)
            }
        }
    }
}
