import Foundation

enum OpenAIClient {
    static func streamChat(context: LLMRequestContext) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let endpoint = chatEndpointURL(from: context.profile.normalizedBaseURL)
                    guard let url = URL(string: endpoint) else {
                        throw LLMClientError.invalidURL(endpoint)
                    }

                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 120
                    request.networkServiceType = .responsiveData
                    request.setValue("Bearer \(context.apiKey)", forHTTPHeaderField: "Authorization")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")

                    var payloadMessages: [[String: Any]] = []
                    let trimmedSystem = context.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedSystem.isEmpty {
                        payloadMessages.append([
                            "role": "system",
                            "content": trimmedSystem
                        ])
                    }

                    for message in context.trimmedMessages {
                        let role = message.role == .assistant ? "assistant" : "user"
                        if message.role == .user && !message.attachments.isEmpty {
                            var parts: [[String: Any]] = []
                            if !message.content.isEmpty {
                                parts.append([
                                    "type": "text",
                                    "text": message.content
                                ])
                            }
                            for attachment in message.attachments {
                                if let base64 = ImageAttachmentStore.shared.loadBase64(for: attachment) {
                                    parts.append([
                                        "type": "image_url",
                                        "image_url": [
                                            "url": "data:\(attachment.mimeType);base64,\(base64)"
                                        ]
                                    ])
                                }
                            }
                            payloadMessages.append([
                                "role": role,
                                "content": parts
                            ])
                        } else {
                            payloadMessages.append([
                                "role": role,
                                "content": message.content
                            ])
                        }
                    }

                    let body: [String: Any] = [
                        "model": context.profile.modelName.trimmingCharacters(in: .whitespacesAndNewlines),
                        "messages": payloadMessages,
                        "temperature": context.temperature,
                        "stream": true
                    ]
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
                        if payload == "[DONE]" { break }

                        guard let jsonData = payload.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                            continue
                        }

                        if let choices = json["choices"] as? [[String: Any]],
                           let first = choices.first,
                           let delta = first["delta"] as? [String: Any] {
                            if let text = delta["content"] as? String, !text.isEmpty {
                                continuation.yield(text)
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

    static func fetchModels(baseURL: String, apiKey: String) async throws -> [String] {
        let endpoint = modelsEndpointURL(from: baseURL)
        guard let url = URL(string: endpoint) else {
            throw LLMClientError.invalidURL(endpoint)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw LLMClientError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            throw LLMClientError.httpError(
                statusCode: httpResponse.statusCode,
                message: SSEParser.extractFriendlyErrorMessage(from: raw)
            )
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else {
            throw LLMClientError.invalidResponse
        }

        let ids = list.compactMap { $0["id"] as? String }
            .filter { !$0.isEmpty }
            .sorted()
        return Array(NSOrderedSet(array: ids).compactMap { $0 as? String })
    }

    private static func chatEndpointURL(from baseURL: String) -> String {
        if baseURL.hasSuffix("/chat/completions") {
            return baseURL
        }
        return "\(baseURL)/chat/completions"
    }

    private static func modelsEndpointURL(from baseURL: String) -> String {
        if baseURL.hasSuffix("/chat/completions") {
            return String(baseURL.dropLast("/chat/completions".count)) + "/models"
        }
        if baseURL.hasSuffix("/models") {
            return baseURL
        }
        return "\(baseURL)/models"
    }
}
