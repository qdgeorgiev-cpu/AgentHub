import Foundation
import UIKit
import WebKit

struct BroadcastResult: Sendable {
    let success: Bool
    let method: String
    let reason: String
}

/// 防止 WKUserContentController 强引用导致的内存泄漏
@MainActor
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

@MainActor
final class BroadcastInjector: NSObject, WKScriptMessageHandler {
    static let messageHandlerName = "agentHubBroadcast"

    private var pendingContinuations: [String: CheckedContinuation<BroadcastResult, Never>] = [:]

    private lazy var injectorScriptSource: String = {
        if let url = Bundle.main.url(forResource: "BroadcastInjector", withExtension: "js"),
           let source = try? String(contentsOf: url, encoding: .utf8) {
            return source
        }
        return Self.fallbackInjectorScript
    }()

    func injectAndSend(
        text: String,
        into webView: WKWebView,
        assistant: AIAssistant
    ) async -> BroadcastResult {
        let requestId = UUID().uuidString

        do {
            _ = try await webView.evaluateJavaScript(injectorScriptSource)
        } catch {
            UIPasteboard.general.string = text
            return BroadcastResult(success: false, method: "clipboard", reason: "脚本加载失败：\(error.localizedDescription)")
        }

        let payload: [String: String] = [
            "requestId": requestId,
            "text": text,
            "inputSelector": assistant.customInputSelector,
            "submitSelector": assistant.customSubmitSelector
        ]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            UIPasteboard.general.string = text
            return BroadcastResult(success: false, method: "clipboard", reason: "参数序列化失败")
        }

        let invocation = "window.__AgentHubBroadcast && window.__AgentHubBroadcast(\(jsonString));"

        let result = await withCheckedContinuation { (continuation: CheckedContinuation<BroadcastResult, Never>) in
            pendingContinuations[requestId] = continuation

            Task { @MainActor in
                do {
                    _ = try await webView.evaluateJavaScript(invocation)
                } catch {
                    self.completePending(
                        requestId: requestId,
                        result: BroadcastResult(success: false, method: "clipboard", reason: error.localizedDescription)
                    )
                }
            }

            // 超时兜底（1.8 秒），防止页面无响应导致挂起
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                self.completePending(
                    requestId: requestId,
                    result: BroadcastResult(success: false, method: "timeout", reason: "注入超时，未检测到提交回调")
                )
            }
        }

        if !result.success {
            UIPasteboard.general.string = text
        }
        return result
    }

    private func completePending(requestId: String, result: BroadcastResult) {
        guard let continuation = pendingContinuations.removeValue(forKey: requestId) else {
            return
        }
        continuation.resume(returning: result)
    }

    nonisolated func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == Self.messageHandlerName,
              let dict = message.body as? [String: Any],
              let requestId = dict["requestId"] as? String else {
            return
        }
        let success = dict["success"] as? Bool ?? false
        let method = dict["method"] as? String ?? ""
        let reason = dict["reason"] as? String ?? ""
        let result = BroadcastResult(success: success, method: method, reason: reason)

        Task { @MainActor in
            self.completePending(requestId: requestId, result: result)
        }
    }

    private static let fallbackInjectorScript = """
    (function(){
      if(window.__AgentHubBroadcast) return;
      window.__AgentHubBroadcast = function(p){
        try {
          var el = document.querySelector(p.inputSelector || 'textarea,[contenteditable="true"],input[type="text"]');
          if(!el){ window.webkit.messageHandlers.agentHubBroadcast.postMessage({requestId:p.requestId,success:false,reason:'no input'}); return; }
          el.focus();
          if(el.tagName==='TEXTAREA'){
            var d = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype,'value');
            if(d && d.set) d.set.call(el, p.text); else el.value = p.text;
          } else if(el.tagName==='INPUT'){
            var d2 = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value');
            if(d2 && d2.set) d2.set.call(el, p.text); else el.value = p.text;
          } else {
            document.execCommand('insertText', false, p.text);
          }
          el.dispatchEvent(new Event('input',{bubbles:true}));
          el.dispatchEvent(new Event('change',{bubbles:true}));
          setTimeout(function(){
            var btn = p.submitSelector ? document.querySelector(p.submitSelector) : document.querySelector('button[type="submit"]');
            if(btn && !btn.disabled){ btn.click(); }
            else { el.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',code:'Enter',keyCode:13,bubbles:true})); }
            window.webkit.messageHandlers.agentHubBroadcast.postMessage({requestId:p.requestId,success:true,method:'fallback',reason:''});
          }, 80);
        } catch(e){
          window.webkit.messageHandlers.agentHubBroadcast.postMessage({requestId:p.requestId,success:false,reason:String(e)});
        }
      };
    })();
    """
}
