import SwiftUI

enum WorkspaceSelection: Equatable, Hashable {
    case webAssistant(UUID)
    case apiProfile(UUID)
    case compare
    case settings
}

enum SidebarDisplayMode: Equatable {
    case compact
    case expanded
    case hidden
}

struct WeChatSidebarView: View {
    @ObservedObject var hubVM: AssistantHubViewModel
    @ObservedObject var chatVM: NativeChatViewModel
    @ObservedObject var webViewPool: WebViewPool

    @Binding var selection: WorkspaceSelection
    let isExpanded: Bool
    let isWideScreen: Bool
    let onToggleExpand: () -> Void
    let onCollapseToHidden: () -> Void
    let onAddWebAssistant: () -> Void
    let onAddAPIProfile: () -> Void
    let onManageAssistants: () -> Void
    let onEditWebAssistant: (AIAssistant) -> Void
    let onEditAPIProfile: (APIProfile) -> Void

    @State private var searchText: String = ""

    var body: some View {
        Group {
            if isExpanded {
                expandedSidebar
            } else {
                compactSidebar
            }
        }
        .background(Color(.secondarySystemBackground))
        .overlay(alignment: .trailing) {
            Divider()
        }
    }

    // MARK: - Expanded WeChat Desktop Sidebar (~236pt)

    private var expandedSidebar: some View {
        VStack(spacing: 0) {
            // 顶部：搜索栏 + 添加按钮 + 收起按钮（微信桌面端风格）
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("搜索 AI...", text: $searchText)
                        .font(.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(.tertiarySystemBackground)))

                addAIMenuButton(compact: false)

                Button {
                    if isWideScreen {
                        onCollapseToHidden()
                    } else {
                        onToggleExpand()
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(.tertiarySystemBackground)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)

            Divider()

            // 中部：全部 AI 会话列表（支持同时多开）
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !filteredAssistants.isEmpty {
                        sectionHeader(
                            title: "网页 AI",
                            badge: "在线 \(webViewPool.loadedHubAssistantIDs.count)"
                        )

                        ForEach(filteredAssistants) { assistant in
                            expandedWebRow(assistant)
                        }
                    }

                    if !filteredProfiles.isEmpty {
                        sectionHeader(
                            title: "原生 API",
                            badge: "\(filteredProfiles.count) 个"
                        )
                        .padding(.top, 6)

                        ForEach(filteredProfiles) { profile in
                            expandedAPIRow(profile)
                        }
                    }

                    if filteredAssistants.isEmpty && filteredProfiles.isEmpty {
                        Text("未找到匹配的 AI")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }

            Divider()

            // 底部：多开内存释放 + 分屏对比 + 设置
            VStack(spacing: 6) {
                if webViewPool.loadedHubAssistantIDs.count > 1 {
                    HStack {
                        Label("已多开 \(webViewPool.loadedHubAssistantIDs.count) 个网页 AI", systemImage: "bolt.horizontal.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button("释放后台") {
                            hubVM.releaseBackgroundTabs()
                        }
                        .font(.caption2.weight(.semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                }

                HStack(spacing: 6) {
                    footerModeButton(
                        title: "分屏对比",
                        symbol: "rectangle.split.2x1.fill",
                        isActive: selection == .compare
                    ) {
                        selection = .compare
                        if !isWideScreen { onToggleExpand() }
                    }

                    footerModeButton(
                        title: "设置",
                        symbol: "gearshape.fill",
                        isActive: selection == .settings
                    ) {
                        selection = .settings
                        if !isWideScreen { onToggleExpand() }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
            .background(Color(.secondarySystemBackground))
        }
    }

    // MARK: - Compact Slim Sidebar (~74pt, iPhone Portrait Default)

    private var compactSidebar: some View {
        VStack(spacing: 0) {
            // 顶部：展开完整微信侧栏 + 添加 AI
            VStack(spacing: 8) {
                Button {
                    onToggleExpand()
                    HapticFeedback.light()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 30)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(.tertiarySystemBackground)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("展开完整 AI 列表")

                addAIMenuButton(compact: true)
            }
            .padding(.vertical, 8)

            Divider()

            // 中部：精简版微信头像 + AI 名称列（左侧点哪款，右侧秒切聊天）
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 6) {
                    ForEach(hubVM.assistants) { assistant in
                        compactWebRow(assistant)
                    }

                    if !chatVM.profiles.isEmpty {
                        Divider()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 2)

                        ForEach(chatVM.profiles) { profile in
                            compactAPIRow(profile)
                        }
                    }
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 8)
            }

            Divider()

            // 底部：分屏对比 + 设置
            VStack(spacing: 6) {
                compactFooterButton(
                    title: "分屏",
                    symbol: "rectangle.split.2x1.fill",
                    isActive: selection == .compare
                ) {
                    selection = .compare
                    HapticFeedback.light()
                }

                compactFooterButton(
                    title: "设置",
                    symbol: "gearshape.fill",
                    isActive: selection == .settings
                ) {
                    selection = .settings
                    HapticFeedback.light()
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Expanded Rows

    private func expandedWebRow(_ assistant: AIAssistant) -> some View {
        let isSelected = selection == .webAssistant(assistant.id)
        let isLoaded = webViewPool.loadedHubAssistantIDs.contains(assistant.id)
        let pageState = webViewPool.state(for: assistant.id, scope: .hub)
        let subtitle: String = {
            if !assistant.quotaMemo.isEmpty {
                return assistant.quotaMemo
            }
            if assistant.mode == .urlScheme {
                return assistant.needsSetup ? "点击配置 App Scheme" : assistant.urlSchemeString
            }
            if assistant.needsSetup {
                return "点击配置入口网址"
            }
            if !pageState.pageTitle.isEmpty {
                return pageState.pageTitle
            }
            return assistant.resolvedWebURL?.host ?? assistant.urlString
        }()

        return Button {
            selectWebAssistant(assistant)
            if !isWideScreen { onToggleExpand() }
        } label: {
            HStack(spacing: 10) {
                avatarView(
                    symbol: assistant.symbolName,
                    accentHex: assistant.accentHex,
                    isOnline: isLoaded && assistant.mode == .web,
                    size: 38
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(assistant.name)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Text(assistant.mode == .web ? "Web" : "App")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color(.tertiarySystemFill)))
                    }

                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            webContextMenu(for: assistant, isLoaded: isLoaded)
        }
    }

    private func expandedAPIRow(_ profile: APIProfile) -> some View {
        let isSelected = selection == .apiProfile(profile.id)
        let hasKey = chatVM.hasAPIKey(for: profile.id)
        let preview = chatVM.latestPreview(for: profile.id) ?? profile.modelName

        return Button {
            selectAPIProfile(profile)
            if !isWideScreen { onToggleExpand() }
        } label: {
            HStack(spacing: 10) {
                avatarView(
                    symbol: profile.provider.symbolName,
                    accentHex: profile.accentHex,
                    isOnline: hasKey,
                    size: 38
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(profile.name)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Text("API")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color(hex: profile.accentHex))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color(hex: profile.accentHex).opacity(0.14)))
                    }

                    Text(preview)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            apiContextMenu(for: profile)
        }
    }

    // MARK: - Compact Rows

    private func compactWebRow(_ assistant: AIAssistant) -> some View {
        let isSelected = selection == .webAssistant(assistant.id)
        let isLoaded = webViewPool.loadedHubAssistantIDs.contains(assistant.id)

        return Button {
            selectWebAssistant(assistant)
        } label: {
            VStack(spacing: 3) {
                avatarView(
                    symbol: assistant.symbolName,
                    accentHex: assistant.accentHex,
                    isOnline: isLoaded && assistant.mode == .web,
                    size: 36
                )
                Text(assistant.name)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .padding(.horizontal, 3)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
            )
            .overlay(alignment: .leading) {
                if isSelected {
                    Capsule()
                        .fill(Color(hex: assistant.accentHex))
                        .frame(width: 3, height: 24)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            webContextMenu(for: assistant, isLoaded: isLoaded)
        }
    }

    private func compactAPIRow(_ profile: APIProfile) -> some View {
        let isSelected = selection == .apiProfile(profile.id)
        let hasKey = chatVM.hasAPIKey(for: profile.id)

        return Button {
            selectAPIProfile(profile)
        } label: {
            VStack(spacing: 3) {
                avatarView(
                    symbol: profile.provider.symbolName,
                    accentHex: profile.accentHex,
                    isOnline: hasKey,
                    size: 36
                )
                Text(profile.name)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .padding(.horizontal, 3)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
            )
            .overlay(alignment: .leading) {
                if isSelected {
                    Capsule()
                        .fill(Color(hex: profile.accentHex))
                        .frame(width: 3, height: 24)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            apiContextMenu(for: profile)
        }
    }

    // MARK: - Shared Subcomponents

    private func avatarView(symbol: String, accentHex: String, isOnline: Bool, size: CGFloat) -> some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(hex: accentHex).gradient)
                .frame(width: size, height: size)
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.46, weight: .semibold))
                        .foregroundStyle(.white)
                }

            if isOnline {
                Circle()
                    .fill(Color.green)
                    .frame(width: 9, height: 9)
                    .overlay(
                        Circle().stroke(Color(.secondarySystemBackground), lineWidth: 1.5)
                    )
                    .offset(x: 3, y: -3)
            }
        }
    }

    private func sectionHeader(title: String, badge: String) -> some View {
        HStack {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Text(badge)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .padding(.bottom, 2)
    }

    private func addAIMenuButton(compact: Bool) -> some View {
        Menu {
            Button {
                onAddWebAssistant()
            } label: {
                Label("添加网页 AI 助手", systemImage: "globe")
            }

            Button {
                onAddAPIProfile()
            } label: {
                Label("添加原生 API 模型", systemImage: "key.fill")
            }

            Divider()

            Button {
                onManageAssistants()
            } label: {
                Label("管理与排序助手", systemImage: "slider.horizontal.3")
            }

            if webViewPool.loadedHubAssistantIDs.count > 1 {
                Button {
                    hubVM.releaseBackgroundTabs()
                } label: {
                    Label("释放后台多开内存", systemImage: "memorychip")
                }
            }
        } label: {
            if compact {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 44, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.14)))
            } else {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.14)))
            }
        }
    }

    private func footerModeButton(
        title: String,
        symbol: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .foregroundStyle(isActive ? .white : .primary)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? Color.accentColor : Color(.tertiarySystemBackground))
            )
        }
        .buttonStyle(.plain)
    }

    private func compactFooterButton(
        title: String,
        symbol: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                Text(title)
                    .font(.system(size: 10, weight: isActive ? .semibold : .regular))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .foregroundStyle(isActive ? .white : .secondary)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? Color.accentColor : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func webContextMenu(for assistant: AIAssistant, isLoaded: Bool) -> some View {
        Button {
            let clone = hubVM.duplicateAssistant(assistant)
            selection = .webAssistant(clone.id)
        } label: {
            Label("复制多开一个窗口", systemImage: "plus.square.on.square")
        }

        Button {
            onEditWebAssistant(assistant)
        } label: {
            Label("编辑助手设置", systemImage: "pencil")
        }

        if assistant.mode == .web {
            Button {
                hubVM.toggleUserAgent(for: assistant)
            } label: {
                Label(
                    assistant.userAgentMode == .mobileSafari ? "切换桌面版 UA" : "切换移动版 UA",
                    systemImage: "desktopcomputer"
                )
            }

            if isLoaded {
                Button {
                    hubVM.releaseSingleTab(id: assistant.id)
                } label: {
                    Label("关闭此后台多开进程", systemImage: "xmark.circle")
                }
            }

            Button(role: .destructive) {
                Task { await hubVM.clearCache(for: assistant) }
            } label: {
                Label("清除 Cookie 与缓存", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func apiContextMenu(for profile: APIProfile) -> some View {
        Button {
            onEditAPIProfile(profile)
        } label: {
            Label("编辑预设与 API Key", systemImage: "key.fill")
        }

        Button {
            selectAPIProfile(profile)
            chatVM.createNewSession()
        } label: {
            Label("开启新对话", systemImage: "square.and.pencil")
        }
    }

    // MARK: - Selection & Filtering

    private func selectWebAssistant(_ assistant: AIAssistant) {
        hubVM.selectAssistant(assistant)
        selection = .webAssistant(assistant.id)
        HapticFeedback.light()
    }

    private func selectAPIProfile(_ profile: APIProfile) {
        chatVM.openProfileChat(id: profile.id)
        selection = .apiProfile(profile.id)
        HapticFeedback.light()
    }

    private var filteredAssistants: [AIAssistant] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return hubVM.assistants }
        return hubVM.assistants.filter {
            $0.name.lowercased().contains(q) || $0.urlString.lowercased().contains(q)
        }
    }

    private var filteredProfiles: [APIProfile] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return chatVM.profiles }
        return chatVM.profiles.filter {
            $0.name.lowercased().contains(q) || $0.modelName.lowercased().contains(q)
        }
    }
}
