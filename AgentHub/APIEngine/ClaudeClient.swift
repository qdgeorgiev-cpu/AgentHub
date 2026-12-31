import Foundation

enum ClaudeClient {
    private static let anthropicVersion = "2023-06-01"

    static func streamChat(context: LLMRequestContext) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let endpoint = messagesEndpointURL(from: context.profile.normalizedBaseURL)
                    guard let url = URL(string: endpoint) else {
                        throw LLMClientError.invalidURL(endpoint)
                    }

                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 120
                    request.networkServiceType = .responsiveData
                    request.setValue(context.apiKey, forHTTPHeaderField: "x-api-key")
                    request.setValue(anthropicVersion, forHTTPHeaderField: "anthropic-version")
                    request.setValue("application/json", forHTTPHeaderField: "content-type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "accept")

                    var payloadMessages: [[String: Any]] = []
                    for message in context.trimmedMessages {
                        let role = message.role == .assistant ? "assistant" : "user"
                        if message.role == .user && !message.attachments.isEmpty {
                            var blocks: [[String: Any]] = []
                            for attachment in message.attachments {
                                if let base64 = ImageAttachmentStore.shared.loadBase64(for: attachment) {
                                    blocks.append([
                                        "type": "image",
                                        "source": [
                                            "type": "base64",
                                            "media_type": attachment.mimeType,
                                            "data": base64
                                        ]
                                    ])
                                }
                            }
                            if !message.content.isEmpty {
                                blocks.append([
                                    "type": "text",
                                    "text": message.content
                                ])
                            }
                            payloadMessages.append([
                                "role": role,
                                "content": blocks
                            ])
                        } else {
                            payloadMessages.append([
                                "role": role,
                                "content": message.content
                            ])
                        }
                    }

                    var body: [String: Any] = [
                        "model": context.profile.modelName.trimmingCharacters(in: .whitespacesAndNewlines),
                        "max_tokens": 4096,
                        "temperature": min(max(context.temperature, 0.0), 1.0),
                        "stream": true,
                        "messages": payloadMessages
                    ]

                    let trimmedSystem = context.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedSystem.isEmpty {
                        body["system"] = trimmedSystem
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
                              let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                              let eventType = json["type"] as? String else {
                            continue
                        }

                        switch eventType {
                        case "content_block_delta":
                            if let delta = json["delta"] as? [String: Any],
                               let deltaType = delta["type"] as? String,
                               deltaType == "text_delta",
                               let text = delta["text"] as? String, !text.isEmpty {
                                continuation.yield(text)
                            }
                        case "error":
                            let errMsg = SSEParser.extractFriendlyErrorMessage(from: payload)
                            throw LLMClientError.httpError(statusCode: httpResponse.statusCode, message: errMsg)
                        case "message_stop":
                            break
                        default:
                            continue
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

    private static func messagesEndpointURL(from baseURL: String) -> String {
        if baseURL.hasSuffix("/v1/messages") {
            return baseURL
        }
        if baseURL.hasSuffix("/v1") {
            return "\(baseURL)/messages"
        }
        return "\(baseURL)/v1/messages"
    }
}
