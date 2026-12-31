import Foundation
import WebKit

/// 伪原生 App 去壳注入脚本：
/// 1. 消除移动端网页点击灰框与异常弹性回弹
/// 2. 防止点击输入框触发 iOS Safari 自动放大
/// 3. 自动隐藏常见的 "Download App / Open in App" 网页下载横幅（绝不隐藏设置、额度或登录弹窗）
enum NativeAppShellScript {
    private static let enabledKey = "agenthub.ui.nativeAppShellEnabled"

    static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
        }
    }

    @MainActor
    static func makeUserScript() -> WKUserScript {
        WKUserScript(
            source: scriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
    }

    private static let scriptSource = """
    (function () {
      if (window.__AgentHubAppShellApplied) return;
      window.__AgentHubAppShellApplied = true;

      try {
        var style = document.createElement('style');
        style.id = 'agenthub-app-shell-style';
        style.textContent = [
          '* { -webkit-tap-highlight-color: transparent !important; }',
          'html, body { overscroll-behavior-y: none; -webkit-text-size-adjust: 100%; }',
          'input, textarea, [contenteditable="true"] { font-size: max(16px, 1em); }',
          '.smartbanner, #smartbanner, [data-testid*="app-banner" i], [class*="app-download-banner" i], [class*="mobile-app-banner" i], [class*="open-in-app" i] { display: none !important; }'
        ].join('\\n');
        (document.head || document.documentElement).appendChild(style);
      } catch (_) {}

      function hidePromoBanners() {
        try {
          var bannerRe = /^(open in app|get the app|download (the )?app|use the app|在\\s*app\\s*中打开|下载\\s*app)$/i;
          var candidates = document.querySelectorAll('div, section, aside, header');
          for (var i = 0; i < candidates.length; i++) {
            var el = candidates[i];
            if (el.dataset && el.dataset.agenthubChecked) continue;
            var rect = el.getBoundingClientRect();
            if (rect.height < 28 || rect.height > 110 || rect.width < 220) continue;
            var st = window.getComputedStyle(el);
            if (!st || (st.position !== 'fixed' && st.position !== 'sticky')) continue;
            var text = (el.innerText || '').replace(/\\s+/g, ' ').trim();
            if (text.length > 0 && text.length < 90 && /open in app|download the app|get the mobile app|在.*app.*打开/i.test(text)) {
              if (!/sign in|log in|login|oauth|google|apple|setting|quota|token|登录|设置|额度/i.test(text)) {
                el.style.setProperty('display', 'none', 'important');
              }
            }
            if (el.dataset) el.dataset.agenthubChecked = '1';
          }
        } catch (_) {}
      }

      hidePromoBanners();
      var timer = null;
      try {
        var obs = new MutationObserver(function () {
          if (timer) return;
          timer = setTimeout(function () {
            timer = null;
            hidePromoBanners();
          }, 450);
        });
        if (document.body) {
          obs.observe(document.body, { childList: true, subtree: true });
        }
      } catch (_) {}
    })();
    """
}
