import SwiftUI
import UIKit

private enum MarkdownBlock: Identifiable {
    case code(id: Int, language: String, code: String)
    case heading(id: Int, level: Int, text: String)
    case listItem(id: Int, marker: String, text: String)
    case paragraph(id: Int, text: String)

    var id: Int {
        switch self {
        case .code(let id, _, _),
             .heading(let id, _, _),
             .listItem(let id, _, _),
             .paragraph(let id, _):
            return id
        }
    }
}

struct MarkdownContentView: View {
    let text: String
    var fontSize: CGFloat = 15
    var isStreaming: Bool = false

    var body: some View {
        if isStreaming {
            // 流式输出阶段使用纯文本直出，避免高频重建 ForEach + AttributedString(markdown:) + textSelection 在 iOS 26 上触发渲染崩溃
            Text(text)
                .font(.system(size: fontSize))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(parseBlocks(text)) { block in
                    switch block {
                    case .code(_, let language, let code):
                        CodeBlockCardView(language: language, code: code)

                    case .heading(_, let level, let headingText):
                        inlineText(headingText)
                            .font(.system(size: headingFontSize(level), weight: .bold))
                            .padding(.top, level == 1 ? 4 : 2)

                    case .listItem(_, let marker, let itemText):
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(marker)
                                .font(.system(size: fontSize, weight: .semibold))
                                .foregroundStyle(.secondary)
                            inlineText(itemText)
                                .font(.system(size: fontSize))
                        }
                        .padding(.leading, 4)

                    case .paragraph(_, let paraText):
                        inlineText(paraText)
                            .font(.system(size: fontSize))
                    }
                }
            }
            .textSelection(.enabled)
        }
    }

    private func headingFontSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return fontSize + 5
        case 2: return fontSize + 3
        default: return fontSize + 1.5
        }
    }

    private func inlineText(_ raw: String) -> Text {
        // 超长单段跳过 cmark 行内解析，避免极端 Markdown 嵌套引发性能卡顿或崩溃
        guard raw.count <= 2_500 else {
            return Text(raw)
        }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let attributed = try? AttributedString(markdown: raw, options: options) {
            return Text(attributed)
        }
        return Text(raw)
    }

    private func parseBlocks(_ input: String) -> [MarkdownBlock] {
        let lines = input.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")

        var blocks: [MarkdownBlock] = []
        var nextID = 0
        var inCodeBlock = false
        var codeLang = ""
        var codeLines: [String] = []
        var paragraphLines: [String] = []

        func flushParagraph() {
            let joined = paragraphLines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.paragraph(id: nextID, text: joined))
                nextID += 1
            }
            paragraphLines.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    blocks.append(.code(id: nextID, language: codeLang, code: codeLines.joined(separator: "\n")))
                    nextID += 1
                    inCodeBlock = false
                    codeLang = ""
                    codeLines.removeAll()
                } else {
                    flushParagraph()
                    inCodeBlock = true
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
                continue
            }

            if inCodeBlock {
                codeLines.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if let heading = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(.heading(id: nextID, level: heading.level, text: heading.text))
                nextID += 1
                continue
            }

            if let listItem = parseListItem(trimmed) {
                flushParagraph()
                blocks.append(.listItem(id: nextID, marker: listItem.marker, text: listItem.text))
                nextID += 1
                continue
            }

            paragraphLines.append(line)
        }

        if inCodeBlock {
            blocks.append(.code(id: nextID, language: codeLang, code: codeLines.joined(separator: "\n")))
        } else {
            flushParagraph()
        }

        return blocks
    }

    private func parseHeading(_ line: String) -> (level: Int, text: String)? {
        if line.hasPrefix("### ") { return (3, String(line.dropFirst(4))) }
        if line.hasPrefix("## ") { return (2, String(line.dropFirst(3))) }
        if line.hasPrefix("# ") { return (1, String(line.dropFirst(2))) }
        return nil
    }

    private func parseListItem(_ line: String) -> (marker: String, text: String)? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
            return ("•", String(line.dropFirst(2)))
        }
        // 匹配数字有序列表（如 "1. 内容"）
        if let dotIdx = line.firstIndex(of: "."),
           dotIdx > line.startIndex,
           line[line.startIndex..<dotIdx].allSatisfy(\.isNumber) {
            let afterDot = line.index(after: dotIdx)
            if afterDot < line.endIndex && line[afterDot] == " " {
                let marker = String(line[line.startIndex...dotIdx])
                let body = String(line[line.index(after: afterDot)...])
                return (marker, body)
            }
        }
        return nil
    }
}

private struct CodeBlockCardView: View {
    let language: String
    let code: String

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    UIPasteboard.general.string = code
                    HapticFeedback.light()
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copied = false
                    }
                } label: {
                    Label(copied ? "已复制" : "复制代码", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(copied ? .green : .accentColor)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(.tertiarySystemBackground))

            Divider()

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.primary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(.secondarySystemBackground))
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(.separator).opacity(0.45), lineWidth: 0.7)
        )
    }
}
