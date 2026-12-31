import Foundation

struct PromptTemplate: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var title: String
    var content: String

    init(id: UUID = UUID(), title: String, content: String) {
        self.id = id
        self.title = title
        self.content = content
    }

    static let defaults: [PromptTemplate] = [
        PromptTemplate(
            title: "核心要点总结",
            content: "请用 3~5 条要点总结以下内容，并指出最关键的结论：\n"
        ),
        PromptTemplate(
            title: "代码审查与优化",
            content: "请审查以下代码，指出潜在 Bug、性能问题并给出更优雅的写法：\n"
        ),
        PromptTemplate(
            title: "中英自然互译",
            content: "请将以下文本自然地道地翻译（中文译英文，英文译中文），保留专业术语：\n"
        ),
        PromptTemplate(
            title: "多角度方案对比",
            content: "请从成本、可行性、风险三个维度对比以下方案并给出推荐：\n"
        )
    ]
}
