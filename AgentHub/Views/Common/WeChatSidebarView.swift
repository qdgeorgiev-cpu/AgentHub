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
    @State private var cookieImportTarget: AIAssistant?
    @State private var independentLoginTarget: AIAssistant?

    private var groupedPlatformSections: [(platform: PlatformProtocolKind, accounts: [AIAssistant])] {
        let order: [PlatformProtocolKind] = [.gemini, .hark, .cue, .muse, .pickle, .custom]
        let list = filteredAssistants
        return order.compactMap { kind in
            let matches = list.filter { $0.platformKind == kind }
            return matches.isEmpty ? nil : (kind, matches)
        }
    }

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
        .sheet(item: $independentLoginTarget) { target in
            IndependentLoginSheet(
                assistant: target,
                hubVM: hubVM,
                onOpenCookieImport: {
                    cookieImportTarget = target
                }
            )
        }
        .sheet(item: $cookieImportTarget) { target in
            CookieImportSheet(assistant: target, hubVM: hubVM)
        }
    }

    // MARK: - Expanded WeChat Desktop Sidebar (~242pt, Grouped by Platform → Multi-Accounts)

    private var expandedSidebar: some View {
        VStack(spacing: 0) {
            // 顶部：搜索栏 + 刷新全部额度 + 添加按钮 + 收起按钮
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("搜索平台/账号...", text: $searchText)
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

                Button {
                    Task { await hubVM.refreshAllQuotas() }
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(.tertiarySystemBackground)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新全部账号额度")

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

            // 中部：平台 → 多账号分组列表 + 实时额度条
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(groupedPlatformSections, id: \.platform) { section in
                        platformSectionHeader(section.platform, count: section.accounts.count)
                        ForEach(section.accounts) { account in
                            expandedAccountRow(account)
                        }
                    }

                    if !filteredProfiles.isEmpty {
                        HStack {
                            Text("自定义 API Key")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                onAddAPIProfile()
                            } label: {
                                Image(systemName: "plus")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 10)
                        .padding(.bottom, 2)

                        ForEach(filteredProfiles) { profile in
                            expandedAPIRow(profile)
                        }
                    }

                    if groupedPlatformSections.isEmpty && filteredProfiles.isEmpty {
                        Text("未找到匹配的账号")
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
                        Label("后台网页进程 \(webViewPool.loadedHubAssistantIDs.count) 个", systemImage: "bolt.horizontal.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button("释放") {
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
                .accessibilityLabel("展开完整平台多账号列表")

                addAIMenuButton(compact: true)
            }
            .padding(.vertical, 8)

            Divider()

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 6) {
                    ForEach(hubVM.assistants) { assistant in
                        compactAccountRow(assistant)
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

    // MARK: - Platform Section Header (with 1-tap + New Account)

    private func platformSectionHeader(_ platform: PlatformProtocolKind, count: Int) -> some View {
        HStack(spacing: 4) {
            Text(platform.displayName)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("(\(count))")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Spacer()
            Button {
                let created = hubVM.addAccount(for: platform)
                selection = .webAssistant(created.id)
                if !isWideScreen { onToggleExpand() }
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "plus")
                    Text("加号")
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(hex: platform.defaultAccentHex))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color(hex: platform.defaultAccentHex).opacity(0.12)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    // MARK: - Expanded Account Row (with Real-Time Quota Bar)

    private func expandedAccountRow(_ assistant: AIAssistant) -> some View {
        let isSelected = selection == .webAssistant(assistant.id)
        let isLoadedWeb = webViewPool.loadedHubAssistantIDs.contains(assistant.id)
        let isOnline = (assistant.quotaSnapshot?.isLoggedIn == true) || isLoadedWeb
        let modeBadge = (assistant.platformKind.supportsNativeChat && assistant.preferredDisplayMode == .native) ? "原生" : "网页"

        return Button {
            selectWebAssistant(assistant)
            if !isWideScreen { onToggleExpand() }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 9) {
                    avatarView(
                        symbol: assistant.symbolName,
                        accentHex: assistant.accentHex,
                        isOnline: isOnline,
                        size: 36
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(assistant.name)
                                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(modeBadge)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(modeBadge == "原生" ? Color(hex: assistant.accentHex) : Color.secondary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill(
                                        modeBadge == "原生"
                                        ? Color(hex: assistant.accentHex).opacity(0.14)
                                        : Color(.tertiarySystemFill)
                                    )
                                )
                        }

                        if let snap = assistant.quotaSnapshot {
                            HStack(spacing: 4) {
                                Text(snap.summaryText)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(snap.isLoggedIn ? Color.green : Color.orange)
                                    .lineLimit(1)
                                if let reset = snap.primarySubtext, snap.isLoggedIn {
                                    Text("· \(reset)")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        } else if !assistant.quotaMemo.isEmpty {
                            Text(assistant.quotaMemo)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text(assistant.resolvedWebURL?.host ?? assistant.urlString)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                // 紧凑额度进度条
                if let used = assistant.quotaSnapshot?.primaryUsedPercent {
                    ProgressView(value: Double(used), total: 100)
                        .tint(used >= 90 ? Color.red : Color(hex: assistant.accentHex))
                        .scaleEffect(x: 1, y: 0.7, anchor: .center)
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
            accountContextMenu(for: assistant, isLoadedWeb: isLoadedWeb)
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
            HStack(spacing: 9) {
                avatarView(
                    symbol: profile.provider.symbolName,
                    accentHex: profile.accentHex,
                    isOnline: hasKey,
                    size: 36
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

    // MARK: - Compact Portrait Rows

    private func compactAccountRow(_ assistant: AIAssistant) -> some View {
        let isSelected = selection == .webAssistant(assistant.id)
        let isLoadedWeb = webViewPool.loadedHubAssistantIDs.contains(assistant.id)
        let isOnline = (assistant.quotaSnapshot?.isLoggedIn == true) || isLoadedWeb

        return Button {
            selectWebAssistant(assistant)
        } label: {
            VStack(spacing: 2) {
                avatarView(
                    symbol: assistant.symbolName,
                    accentHex: assistant.accentHex,
                    isOnline: isOnline,
                    size: 36
                )
                Text(assistant.name.replacingOccurrences(of: " · 主号", with: ""))
                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                if let rem = assistant.quotaSnapshot?.remainingPercent {
                    Text("\(rem)%")
                        .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(rem <= 10 ? Color.red : Color.green)
                } else if let badge = assistant.compactQuotaBadge, badge != "未登录" {
                    Text(badge)
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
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
            accountContextMenu(for: assistant, isLoadedWeb: isLoadedWeb)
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
                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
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

    private func addAIMenuButton(compact: Bool) -> some View {
        Menu {
            Section("一键新增独立多开账号") {
                ForEach(PlatformProtocolKind.activePlatforms) { kind in
                    Button {
                        let created = hubVM.addAccount(for: kind)
                        selection = .webAssistant(created.id)
                    } label: {
                        Label("新增 \(kind.displayName) 账号", systemImage: kind.defaultSymbol)
                    }
                }
            }

            Divider()

            Button {
                onAddWebAssistant()
            } label: {
                Label("添加自定义网页 AI", systemImage: "globe")
            }

            Button {
                onAddAPIProfile()
            } label: {
                Label("添加原生 API Key 模型", systemImage: "key.fill")
            }

            Divider()

            Button {
                Task { await hubVM.refreshAllQuotas() }
            } label: {
                Label("刷新全部账号实时额度", systemImage: "arrow.triangle.2.circlepath")
            }

            Button {
                onManageAssistants()
            } label: {
                Label("管理与排序账号", systemImage: "slider.horizontal.3")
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
            .foregroundStyle(isActive ? Color.white : Color.primary)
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
            .foregroundStyle(isActive ? Color.white : Color.secondary)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? Color.accentColor : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func accountContextMenu(for assistant: AIAssistant, isLoadedWeb: Bool) -> some View {
        if assistant.platformKind.supportsNativeQuota {
            Button {
                Task { await hubVM.syncWebViewCookiesAndRefreshQuota(for: assistant) }
            } label: {
                Label("刷新实时额度", systemImage: "arrow.triangle.2.circlepath")
            }
        }

        Button {
            independentLoginTarget = assistant
        } label: {
            Label("手机独立登录（电脑退出不掉线）", systemImage: "person.badge.key.fill")
        }

        Button {
            cookieImportTarget = assistant
        } label: {
            Label("粘贴导入 Cookie 登录", systemImage: "key.fill")
        }

        Button {
            let clone = hubVM.duplicateAssistant(assistant)
            selection = .webAssistant(clone.id)
        } label: {
            Label("同平台再多开一个新号", systemImage: "plus.square.on.square")
        }

        Button {
            onEditWebAssistant(assistant)
        } label: {
            Label("编辑账号设置", systemImage: "pencil")
        }

        if isLoadedWeb {
            Button {
                hubVM.releaseSingleTab(id: assistant.id)
            } label: {
                Label("关闭后台网页进程", systemImage: "xmark.circle")
            }
        }

        Button(role: .destructive) {
            Task { await hubVM.clearCache(for: assistant) }
        } label: {
            Label("退出登录并清缓存", systemImage: "trash")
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
            $0.name.lowercased().contains(q)
                || $0.platformKind.displayName.lowercased().contains(q)
                || ($0.quotaSnapshot?.email?.lowercased().contains(q) ?? false)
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
