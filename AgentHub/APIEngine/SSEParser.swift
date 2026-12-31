import Foundation

enum SSEParser {
    /// 从 SSE 单行文本中提取 `data:` 后的载荷，非数据行返回 nil
    static func extractDataPayload(from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return nil }
        let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        return payload.isEmpty ? nil : payload
    }

    /// 读取非 2xx 响应的错误文本（限制最大字节数避免内存膨胀）
    static func readErrorBody(from bytes: URLSession.AsyncBytes, limit: Int = 8192) async -> String {
        var buffer = Data()
        do {
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= limit { break }
            }
        } catch {
            // Ignore secondary read failure
        }
        if let raw = String(data: buffer, encoding: .utf8), !raw.isEmpty {
            return extractFriendlyErrorMessage(from: raw)
        }
        return "服务器未返回错误详情"
    }

    static func extractFriendlyErrorMessage(from rawBody: String) -> String {
        guard let data = rawBody.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return String(rawBody.prefix(300))
        }

        if let errorObj = json["error"] as? [String: Any],
           let message = errorObj["message"] as? String, !message.isEmpty {
            return message
        }
        if let message = json["message"] as? String, !message.isEmpty {
            return message
        }
        if let detail = json["detail"] as? String, !detail.isEmpty {
            return detail
        }
        return String(rawBody.prefix(300))
    }
}
