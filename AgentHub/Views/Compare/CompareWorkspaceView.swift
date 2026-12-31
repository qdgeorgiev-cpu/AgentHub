import SwiftUI

struct CompareWorkspaceView: View {
    @ObservedObject var hubVM: AssistantHubViewModel
    @ObservedObject var chatVM: NativeChatViewModel
    @ObservedObject var compareVM: CompareViewModel
    @ObservedObject var webViewPool: WebViewPool
    @Binding var isImmersiveMode: Bool
    var showSidebarButton: Bool = false
    var onToggleSidebar: (() -> Void)? = nil

    @State private var verticalSplitRatio: CGFloat = 0.5
    @State private var horizontalSplitRatio: CGFloat = 0.5
    @State private var showTargetPicker: Bool = false
    @State private var activeCardIndex: Int = 0

    var body: some View {
        VStack(spacing: 0) {
            if !isImmersiveMode {
                topControlBar
                Divider()
            }

            GeometryReader { geo in
                let isWideOrLandscape = geo.size.width > geo.size.height || geo.size.width >= 680

                if let maxID = compareVM.maximizedTargetID,
                   let target = compareVM.selectedTargets.first(where: { $0.id == maxID }) {
                    makePane(for: target, isMaximized: true)
                } else if compareVM.selectedTargets.count < 2 {
                    emptyStateView
                } else if isWideOrLandscape {
                    wideLayout
                } else {
                    portraitLayout
                }
            }

            Divider()
            BroadcastInputBar(
                compareVM: compareVM,
                targetCount: compareVM.selectedTargets.count
            ) { text in
                compareVM.broadcast(
                    text: text,
                    assistants: hubVM.assistants,
                    profiles: chatVM.profiles,
                    webViewPool: webViewPool
                )
            }
        }
        .onAppear {
            compareVM.ensureValidTargets(assistants: hubVM.assistants, profiles: chatVM.profiles)
        }
        .sheet(isPresented: $showTargetPicker) {
            TargetPickerSheet(
                assistants: hubVM.assistants,
                profiles: chatVM.profiles,
                initialSelection: compareVM.selectedTargets
            ) { picked in
                compareVM.setTargets(picked, webViewPool: webViewPool)
                activeCardIndex = 0
            }
        }
        .sheet(item: $webViewPool.activePopup) { popupItem in
            OAuthPopupSheet(item: popupItem) {
                webViewPool.dismissPopup()
            }
        }
    }

    // MARK: - Top Control Bar

    private var topControlBar: some View {
        HStack(spacing: 10) {
            if showSidebarButton, let onToggleSidebar {
                Button {
                    onToggleSidebar()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.subheadline.weight(.semibold))
                }
            }

            Button {
                showTargetPicker = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.split.2x1.fill")
                        .font(.caption.weight(.bold))
                    Text("对比目标 (\(compareVM.selectedTargets.count))")
                        .font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color(.secondarySystemBackground)))
            }
            .buttonStyle(.plain)

            if compareVM.selectedTargets.count > 2 {
                Picker("布局", selection: $compareVM.portraitLayout) {
                    ForEach(ComparePortraitLayout.allCases) { layout in
                        Text(layout.displayName).tag(layout)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 156)
            }

            Spacer()

            if !compareVM.apiPaneStreaming.isEmpty {
                Button {
                    compareVM.stopAllAPIStreams()
                } label: {
                    Label("全部停止", systemImage: "stop.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                }
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isImmersiveMode.toggle()
                }
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption.weight(.semibold))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(.systemBackground))
    }

    // MARK: - Portrait Layout (iPhone)

    @ViewBuilder
    private var portraitLayout: some View {
        let targets = compareVM.selectedTargets
        if targets.count == 2 {
            ResizableSplitContainer(axis: .vertical, ratio: $verticalSplitRatio) {
                makePane(for: targets[0], isMaximized: false)
            } second: {
                makePane(for: targets[1], isMaximized: false)
            }
        } else if compareVM.portraitLayout == .cards {
            VStack(spacing: 0) {
                cardSelectorStrip(targets: targets)
                Divider()
                TabView(selection: $activeCardIndex) {
                    ForEach(Array(targets.enumerated()), id: \.element.id) { idx, target in
                        makePane(for: target, isMaximized: false)
                            .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
        } else {
            // 超过 2 个助手时提供顶部分组快速切换栏 + 上下双分屏，避免画面过窄
            VStack(spacing: 0) {
                portraitPairSwitcher(targets: targets)
                Divider()
                let firstIdx = min(compareVM.portraitVisibleSlotPair.0, targets.count - 1)
                let secondIdx = min(compareVM.portraitVisibleSlotPair.1, targets.count - 1)
                ResizableSplitContainer(axis: .vertical, ratio: $verticalSplitRatio) {
                    makePane(for: targets[firstIdx], isMaximized: false)
                } second: {
                    makePane(for: targets[secondIdx], isMaximized: false)
                }
            }
        }
    }

    // MARK: - Landscape / iPad Layout

    @ViewBuilder
    private var wideLayout: some View {
        let targets = compareVM.selectedTargets
        if targets.count == 2 {
            ResizableSplitContainer(axis: .horizontal, ratio: $horizontalSplitRatio) {
                makePane(for: targets[0], isMaximized: false)
            } second: {
                makePane(for: targets[1], isMaximized: false)
            }
        } else if targets.count == 3 {
            HStack(spacing: 0) {
                makePane(for: targets[0], isMaximized: false)
                Divider()
                makePane(for: targets[1], isMaximized: false)
                Divider()
                makePane(for: targets[2], isMaximized: false)
            }
        } else {
            // 4 个目标：2×2 网格并排展示
            ResizableSplitContainer(axis: .vertical, ratio: $verticalSplitRatio) {
                HStack(spacing: 0) {
                    makePane(for: targets[0], isMaximized: false)
                    Divider()
                    makePane(for: targets[1], isMaximized: false)
                }
            } second: {
                HStack(spacing: 0) {
                    makePane(for: targets[2], isMaximized: false)
                    Divider()
                    makePane(for: targets[3], isMaximized: false)
                }
            }
        }
    }

    // MARK: - Portrait Group & Card Switchers

    private func portraitPairSwitcher(targets: [CompareTarget]) -> some View {
        let pairs: [(Int, Int)] = {
            if targets.count == 3 {
                return [(0, 1), (0, 2), (1, 2)]
            }
            return [(0, 1), (2, 3), (0, 2), (1, 3)]
        }()

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                    let isActive = compareVM.portraitVisibleSlotPair.0 == pair.0 &&
                        compareVM.portraitVisibleSlotPair.1 == pair.1
                    Button {
                        compareVM.selectPortraitPair(first: pair.0, second: pair.1)
                        HapticFeedback.light()
                    } label: {
                        Text("\(displayName(for: targets[pair.0])) + \(displayName(for: targets[pair.1]))")
                            .font(.caption.weight(isActive ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .foregroundStyle(isActive ? .white : .primary)
                            .background(
                                Capsule()
                                    .fill(isActive ? Color.accentColor : Color(.secondarySystemBackground))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(Color(.systemBackground))
    }

    private func cardSelectorStrip(targets: [CompareTarget]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(targets.enumerated()), id: \.element.id) { idx, target in
                    let isActive = activeCardIndex == idx
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            activeCardIndex = idx
                        }
                    } label: {
                        Text("\(idx + 1). \(displayName(for: target))")
                            .font(.caption.weight(isActive ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .foregroundStyle(isActive ? .white : .primary)
                            .background(
                                Capsule()
                                    .fill(isActive ? Color.accentColor : Color(.secondarySystemBackground))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(Color(.systemBackground))
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "rectangle.split.2x1")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("请选择 2 至 4 个助手进行分屏对比")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("选择对比目标") {
                showTargetPicker = true
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func makePane(for target: CompareTarget, isMaximized: Bool) -> some View {
        ComparePaneView(
            target: target,
            hubVM: hubVM,
            chatVM: chatVM,
            compareVM: compareVM,
            webViewPool: webViewPool,
            isMaximized: isMaximized,
            onToggleMaximize: {
                if compareVM.maximizedTargetID == target.id {
                    compareVM.maximizedTargetID = nil
                } else {
                    compareVM.maximizedTargetID = target.id
                }
            }
        )
    }

    private func displayName(for target: CompareTarget) -> String {
        switch target {
        case .web(let id):
            return hubVM.assistants.first(where: { $0.id == id })?.name ?? "Web"
        case .api(let id):
            return chatVM.profiles.first(where: { $0.id == id })?.name ?? "API"
        }
    }
}
