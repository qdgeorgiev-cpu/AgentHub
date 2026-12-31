# AgentHub (iOS)

**AgentHub** 是一款面向 **iOS 16.0+** 的原生 SwiftUI AI 聚合与多窗对比应用，零第三方重型依赖、零付费开发者 Entitlements，专为免费 Apple ID 自签（AltStore / SideStore / Sideloadly / 轻松签）与巨魔（TrollStore）环境优化。

## 核心能力
1. **AI 助手聚合与登录保活**：预置 **Hark、Muse、Pickle、Cue**，支持 Web 嵌入式 / App URL Scheme 双模式、`ZStack` 无刷新内存常驻、一键释放后台标签、Safari UA 切换、OAuth 弹窗 Sheet 闭环与 iOS 17+ 独立 `WKWebsiteDataStore` 数据隔离。
2. **一问多答分屏广播（Compare & Broadcast）**：支持自由混搭 2~4 个 Web 助手或原生 API 模型，竖屏支持可拖拽上下双分屏 + 分组切换/横向卡片，横屏与 iPad 自动切换左右多栏/2×2 网格；内置兼容 React/Next.js 与富文本的 `BroadcastInjector.js`，支持按助手自定义 CSS 选择器及失败自动剪贴板降级。
3. **原生三协议流式 API 对话**：零 SDK 依赖，基于原生 `URLSession.AsyncBytes` 实现 OpenAI（及兼容中转站 + `/models` 模型拉取）、Anthropic Claude 原生、Google Gemini 原生 SSE 流式对话，支持多模态识图、Markdown 代码块一键复制与无 AccessGroup 自签安全 Keychain 密钥存储。
4. **隐私安全与配置迁移**：支持 Face ID / Touch ID 启动与后台遮罩锁、单个助手 Cookie/缓存清理、配置 JSON 导入/导出（默认剔除所有 API Key）。

---

## 一、无 Mac 环境：GitHub Actions 云端打包与自签安装

### 1. 触发云端构建获取 `AgentHub-unsigned.ipa`
1. 将本仓库推送到你的 GitHub（公开或私有仓库均可，GitHub 免费账号自带每月 Actions 额度）。
2. 推送至 `main` / `master` 分支会自动触发构建；也可在 GitHub 网页端打开 **Actions -> Build Unsigned IPA -> Run workflow** 手动触发。
3. 等待约 2~4 分钟构建完成，在本次运行的 **Artifacts** 区域点击下载 `AgentHub-unsigned-ipa`，解压得到 `AgentHub-unsigned.ipa`。

### 2. 安装到 iPhone / iPad
- **TrollStore（巨魔，永久免签）**：
  1. 在手机上用 Safari 下载并解压 `AgentHub-unsigned.ipa`。
  2. 点击分享菜单 -> **在 TrollStore 中打开** -> 点击 **Install** 即可永久安装。
- **SideStore / AltStore（手机端免电脑一键安装与在线更新，推荐）**：
  1. 开启手机上的 SideStore 配套本地 VPN（StosVPN / WireGuard）。
  2. 打开 SideStore → 切换到 **Sources** → 点击右上角 `+` → 粘贴订阅源地址：
     `https://raw.githubusercontent.com/qdgeorgiev-cpu/AgentHub/main/apps.json`
  3. 添加后直接在源内搜索 **AgentHub** 点 **GET / Install** 即可完成下载与自签；以后仓库每次推送新版，点 **Update** 即可手机端一键覆盖升级，不丢数据。
  4. （也支持手动导入：打开 **My Apps → `+`** 选择下载好的 `AgentHub-unsigned.ipa`。）
- **Sideloadly（Windows / macOS 电脑自签）**：
  1. 用数据线连接 iPhone 并信任电脑，打开 Sideloadly。
  2. 将 `AgentHub-unsigned.ipa` 拖入 IPA 图标框，填入 Apple ID 后点击 **Start**。
  3. 安装完成后在 iPhone 前往 **设置 -> 通用 -> VPN 与设备管理** 信任开发者证书，并开启 **开发者模式**（iOS 16+）。
- **轻松签 / ESign（个人证书或企业签）**：
  1. 将 `AgentHub-unsigned.ipa` 导入轻松签 -> 点击 **签名** -> 选择你的证书签名并安装即可（本工程不含任何付费 Entitlements，可直接签）。

---

## 二、本地 Mac 使用 XcodeGen + Xcode 编译调试

```bash
# 1. 安装 XcodeGen（如未安装）
brew install xcodegen

# 2. 进入项目目录并生成 AgentHub.xcodeproj
cd AgentHub
xcodegen generate

# 3. 用 Xcode 打开工程调试
open AgentHub.xcodeproj
```

- 在 Xcode 中选择 `AgentHub` Target -> **Signing & Capabilities** -> 勾选 **Automatically manage signing** 并选择你的 Personal Team（免费 Apple ID 即可），选择真机或模拟器按 `Cmd + R` 运行。
- 如需在本地 Mac 直接导出未签名 `.ipa`，可直接运行：
  ```bash
  chmod +x scripts/build-unsigned-ipa.sh
  ./scripts/build-unsigned-ipa.sh
  ```

---

## 三、原生 API 配置示例

在应用底部切换至 **「API 对话」** 或 **「设置 -> 原生 API 预设档案」**，点击新建或编辑预设：

### 1. OpenAI 官方及兼容中转站（DeepSeek / OpenRouter / OneAPI / 本地 Ollama）
- **接口协议**：`OpenAI 及兼容协议`
- **Base URL 示例**：
  - OpenAI 官方：`https://api.openai.com/v1`
  - DeepSeek 官方：`https://api.deepseek.com/v1`（模型如 `deepseek-chat` / `deepseek-reasoner`）
  - OpenRouter：`https://openrouter.ai/api/v1`（模型如 `anthropic/claude-3.7-sonnet`）
  - OneAPI / NewAPI 中转站：`https://你的中转域名/v1`
  - 局域网 Ollama：`http://192.168.x.x:11434/v1`（API Key 可填 `ollama`）
- **API Key**：填写对应平台颁发的 `sk-...` 密钥（支持点击「拉取列表」自动获取 `/models`）。

### 2. Anthropic Claude 原生协议
- **接口协议**：`Anthropic Claude 原生`
- **Base URL**：`https://api.anthropic.com`（若使用官方反代，填入反代根域名即可，客户端会自动拼接 `/v1/messages`）
- **Model Name**：例如 `claude-sonnet-4-20250514`、`claude-3-7-sonnet-20250219`、`claude-3-5-haiku-20241022`
- **API Key**：填写 `sk-ant-...`

### 3. Google Gemini 原生协议
- **接口协议**：`Google Gemini 原生`
- **Base URL**：`https://generativelanguage.googleapis.com`（支持反代地址，客户端会自动拼接 `/v1beta/models/{model}:streamGenerateContent?alt=sse` 并通过 `x-goog-api-key` 请求头鉴权）
- **Model Name**：例如 `gemini-2.5-flash`、`gemini-2.5-pro`、`gemini-2.0-flash`
- **API Key**：填写 Google AI Studio 生成的 `AIza...`
