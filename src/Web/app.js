(function () {
  "use strict";

  var messagesEl = document.getElementById("messages");
  var emptyEl = document.getElementById("empty");
  var inputEl = document.getElementById("input");
  var sendBtn = document.getElementById("send");
  var cancelBtn = document.getElementById("cancel");
  var connDot = document.getElementById("conn-dot");
  var connText = document.getElementById("conn-text");
  var sessionTitle = document.getElementById("session-title");
  var sessionList = document.getElementById("session-list");
  var modelName = document.getElementById("model-name");
  var projectName = document.getElementById("project-name");
  var toolCount = document.getElementById("tool-count");
  var modeName = document.getElementById("mode-name");
  var settingsBtn = document.getElementById("settings-btn");
  var settingsModal = document.getElementById("settings-modal");
  var settingModel = document.getElementById("setting-model");
  var settingAgent = document.getElementById("setting-agent");
  var settingLanguage = document.getElementById("setting-language");
  var settingTheme = document.getElementById("setting-theme");
  var settingMode = document.getElementById("setting-mode");
  var settingsSave = document.getElementById("settings-save");
  var newSessionBtn = document.getElementById("new-session");

  var state = {
    busy: false,
    current: null,
    currentText: "",
    reasoning: null,
    pendingTools: [],
    renderQueued: false,
    connected: false
  };

  function escapeHtml(text) {
    return String(text).replace(/[&<>"']/g, function (ch) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[ch];
    });
  }

  function renderMarkdown(text) {
    var blocks = [];
    var src = String(text);

    src = src.replace(/```([^\n`]*)\n([\s\S]*?)```/g, function (match, lang, code) {
      blocks.push(code);
      return "\u0000BLOCK" + (blocks.length - 1) + "\u0000";
    });

    src = escapeHtml(src);
    src = src.replace(/`([^`\n]+)`/g, "<code>$1</code>");
    src = src.replace(/^### (.*)$/gm, "<h3>$1</h3>");
    src = src.replace(/^## (.*)$/gm, "<h2>$1</h2>");
    src = src.replace(/^# (.*)$/gm, "<h1>$1</h1>");
    src = src.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
    src = src.replace(/(^|[^*])\*([^*\n]+)\*/g, "$1<em>$2</em>");
    src = src.replace(/\[([^\]]+)\]\((https?:[^)\s]+)\)/g, '<a href="$2" target="_blank" rel="noreferrer">$1</a>');
    src = src.replace(/^&gt; (.*)$/gm, "<blockquote>$1</blockquote>");
    src = src.replace(/^[-*] (.*)$/gm, "<li>$1</li>");
    src = src.replace(/(?:<li>[\s\S]*?<\/li>\n?)+/g, function (chunk) {
      return "<ul>" + chunk + "</ul>";
    });

    var parts = src.split(/\n{2,}/);
    parts = parts.map(function (part) {
      var trimmed = part.trim();
      if (!trimmed) { return ""; }
      if (/^<(h1|h2|h3|ul|blockquote|pre)/.test(trimmed)) { return trimmed; }
      return "<p>" + trimmed.replace(/\n/g, "<br>") + "</p>";
    });

    src = parts.join("\n");
    src = src.replace(/\u0000BLOCK(\d+)\u0000/g, function (match, index) {
      var code = blocks[Number(index)];
      var encoded = encodeURIComponent(code);
      return '<pre><button class="copy-btn" data-code="' + encoded + '">复制</button><code>' +
        escapeHtml(code) + "</code></pre>";
    });

    return src;
  }

  function scrollIfNearBottom() {
    if (!messagesEl) { return; }
    var gap = messagesEl.scrollHeight - messagesEl.scrollTop - messagesEl.clientHeight;
    if (gap < 160) { messagesEl.scrollTop = messagesEl.scrollHeight; }
  }

  function ensureEmptyHidden() {
    if (emptyEl && emptyEl.parentNode) { emptyEl.parentNode.removeChild(emptyEl); emptyEl = null; }
  }

  function appendUser(text) {
    ensureEmptyHidden();
    var wrap = document.createElement("div");
    wrap.className = "msg user";
    var bubble = document.createElement("div");
    bubble.className = "bubble";
    var role = document.createElement("div");
    role.className = "role";
    role.textContent = "你";
    var body = document.createElement("div");
    body.className = "md";
    body.innerHTML = renderMarkdown(text);
    bubble.appendChild(role);
    bubble.appendChild(body);
    wrap.appendChild(bubble);
    messagesEl.appendChild(wrap);
    scrollIfNearBottom();
  }

  function startAssistant() {
    ensureEmptyHidden();
    var wrap = document.createElement("div");
    wrap.className = "msg assistant";
    var bubble = document.createElement("div");
    bubble.className = "bubble";
    var role = document.createElement("div");
    role.className = "role";
    role.textContent = "topt";
    var body = document.createElement("div");
    body.className = "md typing";
    bubble.appendChild(role);
    bubble.appendChild(body);
    wrap.appendChild(bubble);
    messagesEl.appendChild(wrap);
    state.current = body;
    state.currentText = "";
    state.reasoning = null;
    state.pendingTools = [];
    scrollIfNearBottom();
  }

  function scheduleRender() {
    if (state.renderQueued) { return; }
    state.renderQueued = true;
    requestAnimationFrame(function () {
      state.renderQueued = false;
      if (state.current) {
        state.current.innerHTML = renderMarkdown(state.currentText);
        scrollIfNearBottom();
      }
    });
  }

  function appendAssistantText(chunk) {
    if (!state.current) { startAssistant(); }
    state.currentText += chunk;
    scheduleRender();
  }

  function appendReasoning(chunk) {
    if (!state.current) { startAssistant(); }
    if (!state.reasoning) {
      var details = document.createElement("details");
      details.className = "reasoning";
      var summary = document.createElement("summary");
      summary.textContent = "思考过程";
      var pre = document.createElement("pre");
      details.appendChild(summary);
      details.appendChild(pre);
      state.current.parentNode.parentNode.insertBefore(details, state.current.parentNode);
      state.reasoning = { pre: pre, text: "" };
    }
    state.reasoning.text += chunk;
    state.reasoning.pre.textContent = state.reasoning.text;
    scrollIfNearBottom();
  }

  function addToolCard(name, args) {
    if (!state.current) { startAssistant(); }
    var details = document.createElement("details");
    details.className = "tool running";

    var summary = document.createElement("summary");
    var icon = document.createElement("span");
    icon.className = "tool-icon";
    icon.textContent = ">";
    var label = document.createElement("span");
    label.className = "tool-name";
    label.textContent = name || "tool";
    var argsEl = document.createElement("span");
    argsEl.className = "tool-args";
    argsEl.textContent = String(args || "").replace(/\s+/g, " ").slice(0, 160);
    summary.appendChild(icon);
    summary.appendChild(label);
    summary.appendChild(argsEl);

    var body = document.createElement("div");
    body.className = "tool-body";
    var pre = document.createElement("pre");
    pre.textContent = "运行中…";
    body.appendChild(pre);

    details.appendChild(summary);
    details.appendChild(body);
    state.current.parentNode.parentNode.appendChild(details);
    state.pendingTools.push({ name: name, el: details, pre: pre });
    scrollIfNearBottom();
  }

  function finishToolCard(name, text) {
    var entry = null;
    for (var i = 0; i < state.pendingTools.length; i++) {
      if (state.pendingTools[i].name === name) { entry = state.pendingTools[i]; break; }
    }
    if (!entry && state.pendingTools.length) { entry = state.pendingTools[0]; }
    if (!entry) { return; }
    entry.el.classList.remove("running");
    entry.pre.textContent = text || "(no output)";
    state.pendingTools = state.pendingTools.filter(function (item) { return item !== entry; });
    scrollIfNearBottom();
  }

  function showError(message) {
    if (!state.current) { startAssistant(); }
    var box = document.createElement("div");
    box.className = "tool";
    box.style.borderColor = "var(--danger)";
    var summary = document.createElement("summary");
    summary.textContent = "错误：" + (message || "未知错误");
    box.appendChild(summary);
    state.current.parentNode.parentNode.appendChild(box);
    scrollIfNearBottom();
  }

  function setBusy(busy) {
    state.busy = busy;
    sendBtn.disabled = busy;
    if (busy) {
      cancelBtn.classList.remove("hidden");
    } else {
      cancelBtn.classList.add("hidden");
    }
    if (state.current) { state.current.classList.toggle("typing", busy); }
  }

  function finishTurn() {
    setBusy(false);
    state.current = null;
    state.currentText = "";
    state.reasoning = null;
    state.pendingTools = [];
    refreshState();
  }

  function handleEvent(evt) {
    if (!evt || !evt.type) { return; }
    switch (evt.type) {
      case "text":
        appendAssistantText(String(evt.text || ""));
        break;
      case "reasoning":
        appendReasoning(String(evt.text || ""));
        break;
      case "tool":
        addToolCard(evt.name, evt.arguments);
        break;
      case "tool_result":
        finishToolCard(evt.name, evt.text);
        break;
      case "error":
        showError(evt.message);
        break;
      case "cancelled":
        if (state.currentText) {
          state.currentText += "\n\n（已取消）";
          scheduleRender();
        }
        break;
      case "done":
        finishTurn();
        break;
      default:
        break;
    }
  }

  function setConnected(connected) {
    state.connected = connected;
    connDot.className = "dot " + (connected ? "online" : "offline");
    connText.textContent = connected ? "已连接" : "已断开，重连中…";
  }

  function connectStream() {
    var source = new EventSource("/api/stream");
    source.onopen = function () { setConnected(true); };
    source.onerror = function () { setConnected(false); };
    source.onmessage = function (event) {
      try {
        handleEvent(JSON.parse(event.data));
      } catch (err) {
        // Ignore malformed events.
      }
    };
  }

  function renderSessions(sessions, currentId) {
    sessionList.innerHTML = "";
    (sessions || []).forEach(function (item) {
      var row = document.createElement("div");
      row.className = "session-item" + (item.id === currentId ? " active" : "");
      row.textContent = item.title || item.id;
      row.title = item.id + " · " + (item.updatedAt || "");
      row.addEventListener("click", function () { openSession(item.id); });
      sessionList.appendChild(row);
    });
  }

  function refreshState() {
    fetch("/api/state")
      .then(function (res) { return res.json(); })
      .then(function (info) {
        modelName.textContent = info.model || "未配置";
        projectName.textContent = (info.project || "").split("\\").pop() || info.project || "-";
        projectName.title = info.project || "";
        toolCount.textContent = String(info.tools || 0);
        modeName.textContent = info.readOnly ? "只读" : "读写";
        if (info.session) {
          sessionTitle.textContent = info.session.title || info.session.id;
          renderSessions(info.sessions, info.session.id);
        } else {
          renderSessions(info.sessions, null);
        }
        if (info.busy !== state.busy) { setBusy(Boolean(info.busy)); }
      })
      .catch(function () { });
  }

  function openSession(id) {
    fetch("/api/session/open", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ id: id })
    })
      .then(function (res) { return res.json(); })
      .then(function (result) {
        if (result && result.ok) {
          messagesEl.innerHTML = "";
          (result.messages || []).forEach(function (message) {
            if (message.role === "user") { appendUser(message.content); }
            else if (message.role === "assistant" && message.content) {
              startAssistant();
              state.currentText = message.content;
              state.current.innerHTML = renderMarkdown(state.currentText);
              state.current = null;
            }
          });
          refreshState();
        }
      })
      .catch(function () { });
  }

  function autoResize() {
    inputEl.style.height = "auto";
    inputEl.style.height = Math.min(inputEl.scrollHeight, 200) + "px";
  }

  function send() {
    var text = inputEl.value.trim();
    if (!text || state.busy) { return; }
    inputEl.value = "";
    autoResize();
    appendUser(text);
    startAssistant();
    setBusy(true);
    fetch("/api/chat", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ text: text })
    })
      .then(function (res) { return res.json(); })
      .then(function (result) {
        if (result && result.error) {
          showError(result.error);
          finishTurn();
        }
      })
      .catch(function () {
        showError("发送失败");
        finishTurn();
      });
  }

  function cancel() {
    fetch("/api/cancel", { method: "POST" }).catch(function () { });
  }

  function newSession() {
    if (state.busy) { return; }
    fetch("/api/session/new", { method: "POST" })
      .then(function (res) { return res.json(); })
      .then(function () {
        messagesEl.innerHTML = "";
        refreshState();
      })
      .catch(function () { });
  }

  function postJson(url, body) {
    return fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body || {})
    }).then(function (res) { return res.json(); });
  }

  function openSettings() {
    fetch("/api/settings")
      .then(function (res) { return res.json(); })
      .then(function (info) {
        settingModel.innerHTML = "";
        var models = info.models || [];
        var hasCurrent = false;
        models.forEach(function (item) {
          var option = document.createElement("option");
          option.value = item.display;
          option.textContent = item.display + (item.context ? "  ctx=" + item.context : "");
          if (item.display === info.model) { option.selected = true; hasCurrent = true; }
          settingModel.appendChild(option);
        });
        if (!hasCurrent && info.model) {
          var extra = document.createElement("option");
          extra.value = info.model;
          extra.textContent = info.model;
          extra.selected = true;
          settingModel.insertBefore(extra, settingModel.firstChild);
        }

        settingAgent.innerHTML = "";
        (info.agents || []).forEach(function (agent) {
          var option = document.createElement("option");
          option.value = agent;
          option.textContent = agent;
          if (agent === info.agent) { option.selected = true; }
          settingAgent.appendChild(option);
        });

        settingLanguage.value = info.language || "zh";
        settingTheme.value = document.documentElement.getAttribute("data-theme") || "dark";
        settingMode.textContent = info.readOnly ? "只读" : "读写";
        settingsModal.classList.remove("hidden");
      })
      .catch(function () {
        settingsModal.classList.remove("hidden");
      });
  }

  function closeSettings() {
    settingsModal.classList.add("hidden");
  }

  function saveSettings() {
    var tasks = [];
    if (settingModel.value) { tasks.push(postJson("/api/model", { model: settingModel.value })); }
    if (settingAgent.value) { tasks.push(postJson("/api/agent", { agent: settingAgent.value })); }
    if (settingLanguage.value) { tasks.push(postJson("/api/language", { language: settingLanguage.value })); }

    applyTheme(settingTheme.value);

    Promise.all(tasks)
      .then(function () {
        closeSettings();
        refreshState();
      })
      .catch(function () {
        closeSettings();
      });
  }

  function applyTheme(theme) {
    document.documentElement.setAttribute("data-theme", theme);
    try { localStorage.setItem("topt-theme", theme); } catch (err) { }
  }

  messagesEl.addEventListener("click", function (event) {
    var button = event.target.closest(".copy-btn");
    if (!button) { return; }
    var code = decodeURIComponent(button.getAttribute("data-code") || "");
    if (navigator.clipboard) {
      navigator.clipboard.writeText(code).then(function () {
        button.textContent = "已复制";
        setTimeout(function () { button.textContent = "复制"; }, 1200);
      });
    }
  });

  inputEl.addEventListener("input", autoResize);
  inputEl.addEventListener("keydown", function (event) {
    if (event.key === "Enter" && !event.shiftKey) {
      event.preventDefault();
      send();
    }
  });

  sendBtn.addEventListener("click", send);
  cancelBtn.addEventListener("click", cancel);
  newSessionBtn.addEventListener("click", newSession);
  settingsBtn.addEventListener("click", openSettings);
  settingsSave.addEventListener("click", saveSettings);
  settingsModal.addEventListener("click", function (event) {
    if (event.target.closest("[data-close]")) { closeSettings(); }
  });

  try {
    var saved = localStorage.getItem("topt-theme");
    if (saved) { applyTheme(saved); }
  } catch (err) { }

  connectStream();
  refreshState();
  setInterval(refreshState, 15000);
  inputEl.focus();
})();
