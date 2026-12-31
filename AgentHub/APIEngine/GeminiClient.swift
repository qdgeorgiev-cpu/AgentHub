import Foundation

enum GeminiClient {
    static func streamChat(context: LLMRequestContext) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let endpoint = streamEndpointURL(
                        baseURL: context.profile.normalizedBaseURL,
                        modelName: context.profile.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    guard let url = URL(string: endpoint) else {
                        throw LLMClientError.invalidURL(endpoint)
                    }

                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 120
                    request.networkServiceType = .responsiveData
                    request.setValue(context.apiKey, forHTTPHeaderField: "x-goog-api-key")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")

                    var contents: [[String: Any]] = []
                    for message in context.trimmedMessages {
                        let role = message.role == .assistant ? "model" : "user"
                        var parts: [[String: Any]] = []

                        if message.role == .user {
                            for attachment in message.attachments {
                                if let base64 = ImageAttachmentStore.shared.loadBase64(for: attachment) {
                                    parts.append([
                                        "inline_data": [
                                            "mime_type": attachment.mimeType,
                                            "data": base64
                                        ]
                                    ])
                                }
                            }
                        }

                        if !message.content.isEmpty {
                            parts.append(["text": message.content])
                        }

                        if !parts.isEmpty {
                            contents.append([
                                "role": role,
                                "parts": parts
                            ])
                        }
                    }

                    var body: [String: Any] = [
                        "contents": contents,
                        "generationConfig": [
                            "temperature": context.temperature
                        ]
                    ]

                    let trimmedSystem = context.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedSystem.isEmpty {
                        body["system_instruction"] = [
                            "parts": [
                                ["text": trimmedSystem]
                            ]
                        ]
                    }

                    request.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, response) = try await APINetworkSession.streaming.bytes(for: request)
                    guard let httpResponse = response as? HTTPURLResponse else {
                        throw LLMClientError.invalidResponse
                    }
                    guard (200...299).contains(httpResponse.statusCode) else {
                        let errorMessage = await SSEParser.readErrorBody(from: bytes)
                        throw LLMClientError.httpError(statusCode: httpResponse.statusCode, message: errorMessage)
                    }

                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard let payload = SSEParser.extractDataPayload(from: line) else { continue }
                        guard let jsonData = payload.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                            continue
                        }

                        if let candidates = json["candidates"] as? [[String: Any]],
                           let first = candidates.first,
                           let content = first["content"] as? [String: Any],
                           let parts = content["parts"] as? [[String: Any]] {
                            for part in parts {
                                if let text = part["text"] as? String, !text.isEmpty {
                                    continuation.yield(text)
                                }
                            }
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private static func streamEndpointURL(baseURL: String, modelName: String) -> String {
        let modelPath = modelName.hasPrefix("models/") ? modelName : "models/\(modelName)"
        if baseURL.contains(":streamGenerateContent") {
            return baseURL.contains("alt=sse") ? baseURL : "\(baseURL)?alt=sse"
        }
        if baseURL.hasSuffix("/v1beta") || baseURL.hasSuffix("/v1") {
            return "\(baseURL)/\(modelPath):streamGenerateContent?alt=sse"
        }
        return "\(baseURL)/v1beta/\(modelPath):streamGenerateContent?alt=sse"
    }
}
