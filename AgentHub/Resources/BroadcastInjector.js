(function () {
  if (window.__AgentHubBroadcast) {
    return;
  }

  function postResult(requestId, success, method, reason) {
    try {
      if (
        window.webkit &&
        window.webkit.messageHandlers &&
        window.webkit.messageHandlers.agentHubBroadcast
      ) {
        window.webkit.messageHandlers.agentHubBroadcast.postMessage({
          requestId: requestId,
          success: !!success,
          method: method || "",
          reason: reason || ""
        });
      }
    } catch (_) {
      // Ignore bridge errors
    }
  }

  function isVisible(el) {
    if (!el || el.nodeType !== 1) return false;
    if (el.disabled || el.readOnly || el.getAttribute("aria-disabled") === "true") {
      return false;
    }
    var style = window.getComputedStyle(el);
    if (
      !style ||
      style.display === "none" ||
      style.visibility === "hidden" ||
      parseFloat(style.opacity || "1") === 0
    ) {
      return false;
    }
    var rect = el.getBoundingClientRect();
    return rect.width > 12 && rect.height > 12;
  }

  function queryAllDeep(selector, root) {
    var results = [];
    if (!selector) return results;
    var base = root || document;
    try {
      var list = base.querySelectorAll(selector);
      for (var i = 0; i < list.length; i++) {
        results.push(list[i]);
      }
    } catch (_) {
      return results;
    }

    // Traverse open shadow roots
    try {
      var allNodes = base.querySelectorAll("*");
      for (var j = 0; j < allNodes.length; j++) {
        if (allNodes[j].shadowRoot) {
          results = results.concat(queryAllDeep(selector, allNodes[j].shadowRoot));
        }
      }
    } catch (_) {
      // Ignore shadow traversal errors
    }
    return results;
  }

  function isEditableElement(el) {
    if (!el || el.nodeType !== 1) return false;
    var tag = (el.tagName || "").toUpperCase();
    if (tag === "TEXTAREA") return true;
    if (tag === "INPUT") {
      var type = (el.type || "text").toLowerCase();
      return ["text", "search", "url", "email", ""].indexOf(type) !== -1;
    }
    if (el.isContentEditable) return true;
    if (el.getAttribute("contenteditable") === "true") return true;
    if (el.getAttribute("role") === "textbox") return true;
    return false;
  }

  function pickBestCandidate(candidates) {
    var visible = candidates.filter(function (el) {
      return isVisible(el) && isEditableElement(el);
    });
    if (visible.length === 0) return null;
    if (visible.length === 1) return visible[0];

    // Prefer chat-like composer closer to the bottom and wider on screen
    visible.sort(function (a, b) {
      var ra = a.getBoundingClientRect();
      var rb = b.getBoundingClientRect();
      var scoreA = ra.bottom * 0.6 + ra.width * 0.4 + (a.tagName === "TEXTAREA" ? 120 : 0);
      var scoreB = rb.bottom * 0.6 + rb.width * 0.4 + (b.tagName === "TEXTAREA" ? 120 : 0);
      return scoreB - scoreA;
    });
    return visible[0];
  }

  function findInputElement(customSelector) {
    if (customSelector && customSelector.trim().length > 0) {
      var customMatches = queryAllDeep(customSelector.trim());
      var picked = pickBestCandidate(customMatches);
      if (picked) return picked;
    }

    var active = document.activeElement;
    if (active && isVisible(active) && isEditableElement(active)) {
      return active;
    }

    var selectorCascade = [
      "#prompt-textarea",
      "textarea[data-id]",
      "div.ProseMirror[contenteditable='true']",
      "[contenteditable='true'][role='textbox']",
      "textarea[placeholder]",
      "textarea",
      "[contenteditable='true']",
      "[role='textbox']",
      "input[type='text']",
      "input[type='search']"
    ];

    for (var i = 0; i < selectorCascade.length; i++) {
      var matches = queryAllDeep(selectorCascade[i]);
      var best = pickBestCandidate(matches);
      if (best) return best;
    }
    return null;
  }

  function dispatchReactInputEvents(el, text) {
    try {
      var beforeEv = new InputEvent("beforeinput", {
        bubbles: true,
        cancelable: true,
        inputType: "insertText",
        data: text
      });
      el.dispatchEvent(beforeEv);
    } catch (_) {}

    try {
      var inputEv = new InputEvent("input", {
        bubbles: true,
        cancelable: true,
        inputType: "insertText",
        data: text
      });
      el.dispatchEvent(inputEv);
    } catch (_) {
      el.dispatchEvent(new Event("input", { bubbles: true }));
    }

    el.dispatchEvent(new Event("change", { bubbles: true }));
  }

  function setInputValue(el, text) {
    el.focus();
    var tag = (el.tagName || "").toUpperCase();

    if (tag === "TEXTAREA") {
      var taDescriptor = Object.getOwnPropertyDescriptor(
        window.HTMLTextAreaElement.prototype,
        "value"
      );
      if (taDescriptor && typeof taDescriptor.set === "function") {
        taDescriptor.set.call(el, text);
      } else {
        el.value = text;
      }
      dispatchReactInputEvents(el, text);
      return true;
    }

    if (tag === "INPUT") {
      var inputDescriptor = Object.getOwnPropertyDescriptor(
        window.HTMLInputElement.prototype,
        "value"
      );
      if (inputDescriptor && typeof inputDescriptor.set === "function") {
        inputDescriptor.set.call(el, text);
      } else {
        el.value = text;
      }
      dispatchReactInputEvents(el, text);
      return true;
    }

    // ContentEditable / Rich Text (ProseMirror, Lexical, Slate, Draft.js)
    try {
      var selection = window.getSelection();
      var range = document.createRange();
      range.selectNodeContents(el);
      selection.removeAllRanges();
      selection.addRange(range);
      var inserted = document.execCommand("insertText", false, text);
      if (!inserted || (el.textContent || "").indexOf(text.slice(0, 12)) === -1) {
        el.textContent = text;
      }
      dispatchReactInputEvents(el, text);
      return true;
    } catch (_) {
      try {
        el.textContent = text;
        dispatchReactInputEvents(el, text);
        return true;
      } catch (__) {
        return false;
      }
    }
  }

  function isClickableButton(el) {
    if (!el || el.nodeType !== 1) return false;
    if (el.disabled || el.getAttribute("aria-disabled") === "true") return false;
    var style = window.getComputedStyle(el);
    if (!style || style.display === "none" || style.visibility === "hidden") return false;
    if (style.pointerEvents === "none") return false;
    var rect = el.getBoundingClientRect();
    return rect.width > 10 && rect.height > 10;
  }

  function findSubmitButton(customSelector, inputEl) {
    if (customSelector && customSelector.trim().length > 0) {
      var customButtons = queryAllDeep(customSelector.trim()).filter(isClickableButton);
      if (customButtons.length > 0) return customButtons[0];
    }

    var buttonSelectors = [
      "button[data-testid*='send' i]",
      "button[data-testid*='submit' i]",
      "button[aria-label*='send' i]",
      "button[aria-label*='submit' i]",
      "button[aria-label*='发送']",
      "button[aria-label*='提交']",
      "button[title*='send' i]",
      "button[title*='发送']",
      "button[type='submit']",
      "input[type='submit']"
    ];

    // Search upward near the input element first
    var container = inputEl ? inputEl.closest("form") || inputEl.parentElement : null;
    for (var depth = 0; depth < 5 && container; depth++) {
      for (var i = 0; i < buttonSelectors.length; i++) {
        var localMatches = queryAllDeep(buttonSelectors[i], container).filter(isClickableButton);
        if (localMatches.length > 0) return localMatches[localMatches.length - 1];
      }
      container = container.parentElement;
    }

    // Fallback global search
    for (var j = 0; j < buttonSelectors.length; j++) {
      var globalMatches = queryAllDeep(buttonSelectors[j]).filter(isClickableButton);
      if (globalMatches.length > 0) return globalMatches[globalMatches.length - 1];
    }

    return null;
  }

  function dispatchEnterKey(el) {
    var init = {
      key: "Enter",
      code: "Enter",
      keyCode: 13,
      which: 13,
      bubbles: true,
      cancelable: true
    };
    el.dispatchEvent(new KeyboardEvent("keydown", init));
    el.dispatchEvent(new KeyboardEvent("keypress", init));
    el.dispatchEvent(new KeyboardEvent("keyup", init));
  }

  window.__AgentHubBroadcast = function (payload) {
    var requestId = payload && payload.requestId ? payload.requestId : "";
    var text = payload && typeof payload.text === "string" ? payload.text : "";
    var inputSelector = payload && payload.inputSelector ? payload.inputSelector : "";
    var submitSelector = payload && payload.submitSelector ? payload.submitSelector : "";

    try {
      var inputEl = findInputElement(inputSelector);
      if (!inputEl) {
        postResult(requestId, false, "none", "未找到可输入文本框");
        return;
      }

      var ok = setInputValue(inputEl, text);
      if (!ok) {
        postResult(requestId, false, "none", "写入输入框失败");
        return;
      }

      // Poll briefly to allow React/Next.js to enable the submit button after state update
      var attempts = 0;
      var maxAttempts = 7;

      function trySubmit() {
        attempts += 1;
        var submitBtn = findSubmitButton(submitSelector, inputEl);
        if (submitBtn) {
          submitBtn.click();
          postResult(requestId, true, "button_click", "");
          return;
        }
        if (attempts < maxAttempts) {
          setTimeout(trySubmit, 55);
          return;
        }
        // Fallback: dispatch Enter key on input element
        inputEl.focus();
        dispatchEnterKey(inputEl);
        postResult(requestId, true, "enter_key", "");
      }

      setTimeout(trySubmit, 60);
    } catch (err) {
      postResult(requestId, false, "error", String(err && err.message ? err.message : err));
    }
  };
})();
