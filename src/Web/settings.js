// Settings drawer: general, memory, skills, MCP and about tabs.
import { iconMarkup } from "./icons.js";
import { t, getLang, applyI18n } from "./i18n.js";
import { getJson, postJson, postSessionChange } from "./api.js";
import { trackComposition, composingNow } from "./composition.js";

export function createSettings(options) {
  const el = options.el;
  const services = options.services;
  const modelSelect = options.modelSelect;
  const modelRefresh = options.modelRefresh;
  const modelHint = options.modelHint;
  const reasoningSelect = options.reasoningSelect;
  const agentSelect = options.agentSelect;
  const languageSelect = options.languageSelect;
  const themeSelect = options.themeSelect;
  const accentSelect = options.accentSelect;
  const glassSelect = options.glassSelect;
  const modeLabel = options.modeLabel;
  const advancedForm = options.advancedForm;
  const advancedSave = options.advancedSave;
  const saveBtn = options.saveBtn;
  const memorySearch = options.memorySearch;
  const memorySearchBtn = options.memorySearchBtn;
  const memoryList = options.memoryList;
  const memoryTitle = options.memoryTitle;
  const memoryContent = options.memoryContent;
  const memoryAdd = options.memoryAdd;
  const skillList = options.skillList;
  const skillDetail = options.skillDetail;
  const mcpList = options.mcpList;
  const aboutVersion = options.aboutVersion;
  const aboutWorkspace = options.aboutWorkspace;
  const aboutTools = options.aboutTools;
  const aboutSession = options.aboutSession;
  const exportBtn = options.exportBtn;
  const shortcutsBtn = options.shortcutsBtn;

  let lastFocus = null;
  // What the server last confirmed for the general tab. Save posts only the fields that
  // actually changed: sending model and agent on a theme-only save made the server re-apply an
  // unchanged model, which bumps the session version, which can then conflict with the very
  // request that caused it.
  const savedGeneral = { model: null, agent: null, reasoningEffort: null };
  // Each panel list answers its own request, and each answers a *different* one every time the
  // user types in a filter box; the counter is what stops a slow first answer from painting
  // over a newer one.
  const listTokens = { memory: 0, skills: 0, mcp: 0 };

  // The drawer lists come from the server, so they get placeholders while the request is in
  // flight instead of an empty panel. A list needs all four states, though: the skeleton used
  // to be the *only* state on failure (the catch swallowed the error), so a server that never
  // answered left rows animating forever and read as a hung page.
  function renderListState(listEl, kind, spec) {
    if (!listEl) { return; }
    listEl.innerHTML = "";
    if (kind === "loading") {
      for (let index = 0; index < ((spec && spec.rows) || 3); index++) {
        const row = document.createElement("div");
        row.className = "skeleton-row";
        listEl.appendChild(row);
      }
      return;
    }
    if (kind === "empty") {
      const hint = document.createElement("div");
      hint.className = "hint";
      hint.textContent = (spec && spec.text) || t("list.empty");
      listEl.appendChild(hint);
      return;
    }
    if (kind === "error") {
      const box = document.createElement("div");
      box.className = "hint list-error";
      box.setAttribute("role", "alert");
      const text = document.createElement("span");
      text.textContent = t("list.error");
      const retry = document.createElement("button");
      retry.type = "button";
      retry.className = "btn ghost small";
      retry.textContent = t("action.tryAgain");
      retry.addEventListener("click", function () { if (spec && spec.retry) { spec.retry(); } });
      box.appendChild(text);
      box.appendChild(retry);
      listEl.appendChild(box);
      return;
    }
    // "data": the caller fills the list itself.
  }

  // Wraps the request so the three states are applied consistently and the newest answer wins.
  function loadInto(listEl, name, request, render, spec) {
    const token = ++listTokens[name];
    renderListState(listEl, "loading", spec);
    return request().then(function (info) {
      if (token !== listTokens[name]) { return; }
      render(info);
    }).catch(function () {
      if (token !== listTokens[name]) { return; }
      renderListState(listEl, "error", {
        retry: function () { if (spec && spec.retry) { spec.retry(); } }
      });
    });
  }

  function activateTab(name) {
    el.querySelectorAll(".tab").forEach(function (tab) {
      tab.classList.toggle("active", tab.getAttribute("data-tab") === name);
    });
    el.querySelectorAll(".panel").forEach(function (panel) {
      panel.classList.toggle("hidden", panel.getAttribute("data-panel") !== name);
    });
  }

  // Fills the model select. The current model is pinned even when it is not in the list, so a
  // failed or partial discovery can never quietly drop the model a session is already using.
  function renderModelOptions(list, current) {
    const keep = modelSelect.value || current;
    modelSelect.innerHTML = "";
    let hasCurrent = false;
    (list || []).forEach(function (item) {
      const optionEl = document.createElement("option");
      optionEl.value = item.display;
      optionEl.textContent = item.display + (item.context ? "  ctx=" + item.context : "");
      if (item.display === keep) { optionEl.selected = true; hasCurrent = true; }
      modelSelect.appendChild(optionEl);
    });
    if (!hasCurrent && keep) {
      const extra = document.createElement("option");
      extra.value = keep;
      extra.textContent = keep;
      extra.selected = true;
      modelSelect.insertBefore(extra, modelSelect.firstChild);
    }
  }

  // Discovery is one network round-trip per provider, so the panel opens on the configured
  // models and this widens the list afterwards. Each answer overwrites the last, but only the
  // newest one may paint: a slow first reply must not replace a newer list.
  let modelRefreshToken = 0;
  function refreshModels() {
    const token = ++modelRefreshToken;
    if (modelHint) { modelHint.textContent = t("setting.modelRefreshing"); }
    return postJson("/api/models/refresh", {}).then(function (info) {
      if (token !== modelRefreshToken) { return; }
      renderModelOptions(info.models, info.model);
      if (modelHint) {
        // A provider whose discovery stopped at its page cap is named here, so the count is not
        // read as "this is everything your account has".
        const partialIds = info.partialIds || [];
        modelHint.textContent = partialIds.length
          ? t("setting.modelPartial", (info.models || []).length, partialIds.join(", "))
          : t("setting.modelCount", (info.models || []).length);
      }
    }).catch(function () {
      if (token !== modelRefreshToken) { return; }
      if (modelHint) { modelHint.textContent = t("setting.modelRefreshFailed"); }
    });
  }

  function loadGeneral() {
    getJson("/api/settings").then(function (info) {
      renderModelOptions(info.models, info.model);
      if (reasoningSelect) {
        reasoningSelect.innerHTML = "";
        (info.reasoningOptions || []).forEach(function (value) {
          const optionEl = document.createElement("option");
          optionEl.value = value;
          optionEl.textContent = t("setting.reasoning." + value);
          if (value === (info.reasoningEffort || "default")) { optionEl.selected = true; }
          reasoningSelect.appendChild(optionEl);
        });
      }
      savedGeneral.reasoningEffort = info.reasoningEffort || "default";
      agentSelect.innerHTML = "";
      (info.agents || []).forEach(function (agent) {
        const optionEl = document.createElement("option");
        optionEl.value = agent;
        optionEl.textContent = agent;
        if (agent === info.agent) { optionEl.selected = true; }
        agentSelect.appendChild(optionEl);
      });
      languageSelect.value = info.hasLanguage ? (info.language || "zh") : getLang();
      themeSelect.value = themeSelect.value || document.documentElement.getAttribute("data-theme") || info.theme || "dark";
      if (accentSelect) { accentSelect.value = document.documentElement.getAttribute("data-accent") || "blue"; }
      modeLabel.textContent = info.readOnly ? t("setting.readOnly") : t("setting.readWrite");
      if (aboutVersion) { aboutVersion.textContent = info.version || "—"; }
      savedGeneral.model = info.model || null;
      savedGeneral.agent = info.agent || null;
      refreshModels();
    }).catch(function () {});
  }

  function loadAbout(state) {
    if (!state) { return; }
    if (aboutVersion) { aboutVersion.textContent = state.version || "—"; }
    if (aboutWorkspace) { aboutWorkspace.textContent = state.project || "—"; }
    if (aboutTools) { aboutTools.textContent = String(state.tools || 0); }
    if (aboutSession) { aboutSession.textContent = state.session ? (state.session.title || state.session.id) : "—"; }
  }

  async function saveGeneral() {
    const tasks = [];
    // Model and agent name their own value, so a stale-view conflict can be retried safely.
    // They are also only sent when they differ from what the server last reported, so saving a
    // theme change does not churn the session.
    const model = modelSelect.value;
    const agent = agentSelect.value;
    const reasoning = reasoningSelect ? reasoningSelect.value : "";
    const changedModel = Boolean(model) && model !== savedGeneral.model;
    const changedAgent = Boolean(agent) && agent !== savedGeneral.agent;
    const changedReasoning = Boolean(reasoning) && reasoning !== savedGeneral.reasoningEffort;
    if (changedModel) { tasks.push(postSessionChange("/api/model", { model: model }, { retryOnConflict: true })); }
    if (changedAgent) { tasks.push(postSessionChange("/api/agent", { agent: agent }, { retryOnConflict: true })); }
    // Reasoning effort is a config option, so it goes through the tunable endpoint, which
    // already validates the value against the schema and persists it atomically.
    if (changedReasoning) { tasks.push(postJson("/api/options", { values: { reasoningEffort: reasoning } })); }
    if (languageSelect.value) { tasks.push(postJson("/api/language", { language: languageSelect.value })); }
    services.applyTheme(themeSelect.value);
    if (accentSelect) { services.applyAccent(accentSelect.value); }
    if (glassSelect && services.applyGlass) { services.applyGlass(glassSelect.value); }
    // The server only knows dark/light, so "follow the system" is sent as the colour it
    // currently resolves to (that keeps the CLI in step with what is on screen), while the
    // page keeps following the OS locally.
    try { await postJson("/api/theme", { theme: services.resolveTheme(themeSelect.value) }); } catch (err) { /* best effort */ }
    try {
      await Promise.all(tasks);
      // Only recorded once the server confirmed it: remembering a value the request failed to
      // apply would silently skip it on the next save.
      if (changedModel) { savedGeneral.model = model; }
      if (changedAgent) { savedGeneral.agent = agent; }
      if (changedReasoning) { savedGeneral.reasoningEffort = reasoning; }
      services.setLanguage(languageSelect.value);
      services.refreshState();
      services.toast(t("setting.saved"), "success");
    } catch (err) {
      services.toast(err.message || t("toast.requestFailed"), "error");
    }
  }

  function renderMemory(items) {
    if (!items || !items.length) {
      renderListState(memoryList, "empty", { text: t("memory.empty") });
      return;
    }
    memoryList.innerHTML = "";
    items.forEach(function (item) {
      const row = document.createElement("div");
      row.className = "item";
      const head = document.createElement("div");
      head.className = "item-head";
      const title = document.createElement("div");
      title.className = "item-title";
      title.textContent = item.title || item.id;
      const scope = document.createElement("span");
      scope.className = "chip " + (item.scope === "global" ? "off" : "on");
      scope.textContent = item.scope || "project";
      const del = document.createElement("button");
      del.className = "mini-btn";
      del.type = "button";
      del.title = t("session.delete");
      del.innerHTML = iconMarkup("trash", 13);
      del.addEventListener("click", function () {
        postJson("/api/memory/forget", { id: item.id }).then(function () {
          services.toast(t("memory.deleted"), "success");
          loadMemory(memorySearch.value.trim());
        }).catch(function () {});
      });
      head.appendChild(title);
      head.appendChild(scope);
      head.appendChild(del);
      const body = document.createElement("div");
      body.className = "item-body";
      body.textContent = item.content || "";
      row.appendChild(head);
      row.appendChild(body);
      memoryList.appendChild(row);
    });
  }

  function loadMemory(query) {
    const url = "/api/memory" + (query ? "?query=" + encodeURIComponent(query) : "");
    return loadInto(memoryList, "memory", function () { return getJson(url); }, function (info) {
      renderMemory(info.items || []);
    }, { retry: function () { loadMemory(query); } });
  }

  function addMemory() {
    const title = memoryTitle.value.trim();
    const content = memoryContent.value.trim();
    if (!title && !content) { return; }
    postJson("/api/memory", { title: title || content, content: content || title }).then(function () {
      memoryTitle.value = "";
      memoryContent.value = "";
      services.toast(t("memory.added"), "success");
      loadMemory();
    }).catch(function () {});
  }

  function renderSkills(items) {
    skillDetail.classList.add("hidden");
    if (!items || !items.length) {
      renderListState(skillList, "empty", { text: t("skills.empty") });
      return;
    }
    skillList.innerHTML = "";
    items.forEach(function (item) {
      const row = document.createElement("div");
      row.className = "item";
      const head = document.createElement("div");
      head.className = "item-head";
      const title = document.createElement("div");
      title.className = "item-title";
      title.textContent = item.name;
      const view = document.createElement("button");
      view.className = "mini-btn";
      view.type = "button";
      view.title = t("skills.view");
      view.innerHTML = iconMarkup("chevronRight", 13);
      view.addEventListener("click", function () {
        getJson("/api/skills?name=" + encodeURIComponent(item.name)).then(function (info) {
          skillDetail.textContent = info.content || "(no content)";
          skillDetail.classList.remove("hidden");
        }).catch(function () {});
      });
      head.appendChild(title);
      head.appendChild(view);
      const body = document.createElement("div");
      body.className = "item-body";
      body.textContent = item.description || "";
      row.appendChild(head);
      row.appendChild(body);
      skillList.appendChild(row);
    });
  }

  function loadSkills() {
    return loadInto(skillList, "skills", function () { return getJson("/api/skills"); }, function (info) {
      renderSkills(info.items || []);
    }, { retry: loadSkills });
  }

  function renderMcp(items) {
    if (!items || !items.length) {
      renderListState(mcpList, "empty", { text: t("mcp.empty") });
      return;
    }
    mcpList.innerHTML = "";
    items.forEach(function (item) {
      const row = document.createElement("div");
      row.className = "item";
      const head = document.createElement("div");
      head.className = "item-head";
      const title = document.createElement("div");
      title.className = "item-title";
      title.textContent = item.name;
      const chip = document.createElement("span");
      chip.className = "chip " + (item.running ? "on" : "off");
      chip.textContent = item.running ? t("mcp.running") : t("mcp.stopped");
      const restart = document.createElement("button");
      restart.className = "mini-btn";
      restart.type = "button";
      restart.title = t("mcp.restart");
      restart.innerHTML = iconMarkup("refresh", 13);
      restart.addEventListener("click", function () {
        postJson("/api/mcp/restart", { name: item.name }).then(function () {
          services.toast(t("mcp.restarted", item.name), "success");
          loadMcp();
        }).catch(function (err) {
          services.toast(err.message || t("toast.requestFailed"), "error");
        });
      });
      head.appendChild(title);
      head.appendChild(chip);
      head.appendChild(restart);
      const body = document.createElement("div");
      body.className = "item-body";
      body.textContent = (item.transport || "stdio") + " · " + t("mcp.tools", item.tools || 0);
      row.appendChild(head);
      row.appendChild(body);
      mcpList.appendChild(row);
    });
  }

  function loadMcp() {
    return loadInto(mcpList, "mcp", function () { return getJson("/api/mcp"); }, function (info) {
      renderMcp(info.items || []);
    }, { retry: loadMcp });
  }

  const GROUP_ORDER = ["runtime", "output", "search", "interface", "memory"];
  let advancedSchema = [];
  let advancedValues = {};
  let advancedSecretSet = {};

  function advancedText(item, kind) {
    const key = "adv." + item.key + "." + kind;
    const value = t(key);
    return value === key ? "" : value;
  }

  function renderAdvancedRow(item) {
    const row = document.createElement("div");
    row.className = "adv-row";

    const main = document.createElement("div");
    main.className = "adv-main";
    const label = document.createElement("div");
    label.className = "adv-label";
    label.textContent = advancedText(item, "label") || item.key;
    main.appendChild(label);
    const desc = advancedText(item, "desc");
    if (desc) {
      const descEl = document.createElement("div");
      descEl.className = "adv-desc";
      descEl.textContent = desc;
      main.appendChild(descEl);
    }
    row.appendChild(main);

    const current = advancedValues[item.key];
    let input;
    if (item.type === "bool") {
      input = document.createElement("input");
      input.type = "checkbox";
      input.className = "adv-check";
      input.checked = current !== false;
      input.setAttribute("data-adv-type", "bool");
    }
    else if (item.type === "enum") {
      input = document.createElement("select");
      input.className = "select adv-select";
      (item.options || []).forEach(function (value) {
        const optionEl = document.createElement("option");
        optionEl.value = value;
        optionEl.textContent = value;
        if (String(current) === String(value)) { optionEl.selected = true; }
        input.appendChild(optionEl);
      });
      input.setAttribute("data-adv-type", "enum");
    }
    else if (item.type === "secret") {
      input = document.createElement("input");
      input.type = "password";
      input.className = "input adv-input adv-text";
      input.value = "";
      input.autocomplete = "new-password";
      // The stored value is never sent to the browser, so indicate its state instead.
      input.placeholder = advancedSecretSet[item.key] ? t("adv.secretSet") : t("adv.secretUnset");
      input.setAttribute("data-adv-type", "secret");
    }
    else if (item.type === "string") {
      input = document.createElement("input");
      input.type = "text";
      input.className = "input adv-input adv-text";
      input.value = current === undefined || current === null ? "" : String(current);
      input.placeholder = item.default === undefined || item.default === null ? "" : String(item.default);
      input.setAttribute("data-adv-type", "string");
    }
    else {
      input = document.createElement("input");
      input.type = "number";
      input.className = "input adv-input";
      input.value = current === undefined || current === null ? "" : String(current);
      if (item.min !== undefined && item.min !== null) { input.min = String(item.min); }
      if (item.max !== undefined && item.max !== null) { input.max = String(item.max); }
      if (item.step !== undefined && item.step !== null) { input.step = String(item.step); }
      input.setAttribute("data-adv-type", "number");
    }
    input.setAttribute("data-adv-key", item.key);
    row.appendChild(input);
    return row;
  }

  function renderAdvanced(schema, values, secretSet) {
    advancedSchema = schema || [];
    advancedValues = values || {};
    advancedSecretSet = secretSet || {};
    advancedForm.innerHTML = "";

    const groups = {};
    advancedSchema.forEach(function (item) {
      // A hidden entry (anything promoted to the general tab) still validates and persists
      // through this endpoint; it just does not get a second control here.
      if (item.hidden) { return; }
      const group = item.group || "runtime";
      if (!groups[group]) { groups[group] = []; }
      groups[group].push(item);
    });

    const order = GROUP_ORDER.filter(function (group) { return groups[group]; })
      .concat(Object.keys(groups).filter(function (group) { return GROUP_ORDER.indexOf(group) < 0; }));

    order.forEach(function (group) {
      const section = document.createElement("div");
      section.className = "adv-section";
      const title = document.createElement("div");
      title.className = "adv-title";
      title.textContent = t("adv.group." + group);
      section.appendChild(title);
      groups[group].forEach(function (item) { section.appendChild(renderAdvancedRow(item)); });
      advancedForm.appendChild(section);
    });
  }

  function loadAdvanced() {
    getJson("/api/options").then(function (info) {
      renderAdvanced(info.schema || [], info.values || {}, info.secretSet || {});
    }).catch(function () {});
  }

  async function saveAdvanced() {
    const values = {};
    advancedForm.querySelectorAll("[data-adv-key]").forEach(function (input) {
      const key = input.getAttribute("data-adv-key");
      const type = input.getAttribute("data-adv-type");
      if (type === "bool") { values[key] = input.checked; return; }
      if (type === "enum") { values[key] = input.value; return; }
      if (type === "string") { values[key] = input.value; return; }
      if (type === "secret") {
        // Blank means "keep the stored key"; only send it when the user typed one.
        if (input.value !== "") { values[key] = input.value; }
        return;
      }
      if (input.value === "") { return; }
      values[key] = Number(input.value);
    });
    try {
      const result = await postJson("/api/options", { values: values });
      renderAdvanced(advancedSchema, result.values || advancedValues, result.secretSet || advancedSecretSet);
      services.refreshState();
      services.toast(t("setting.saved"), "success");
    }
    catch (err) {
      services.toast(err.message || t("toast.requestFailed"), "error");
    }
  }

  function focusables() {
    return Array.prototype.slice.call(el.querySelectorAll('button, [href], input, select, textarea, [tabindex]:not([tabindex="-1"])'))
      .filter(function (node) { return !node.disabled && node.offsetParent !== null; });
  }

  function onKeydown(event) {
    if (event.key === "Escape") { event.preventDefault(); close(); return; }
    if (event.key !== "Tab") { return; }
    const nodes = focusables();
    if (!nodes.length) { return; }
    const first = nodes[0];
    const last = nodes[nodes.length - 1];
    if (event.shiftKey && document.activeElement === first) { event.preventDefault(); last.focus(); }
    else if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first.focus(); }
  }

  function open(tab) {
    lastFocus = document.activeElement;
    el.classList.remove("hidden");
    activateTab(tab || "general");
    applyI18n(el);
    loadGeneral();
    loadAdvanced();
    loadMemory();
    loadSkills();
    loadMcp();
    if (services.getState) { loadAbout(services.getState()); }
    const nodes = focusables();
    if (nodes.length) { nodes[0].focus(); }
  }

  function close() {
    el.classList.add("hidden");
    if (lastFocus && lastFocus.focus) { lastFocus.focus(); }
  }

  el.addEventListener("click", function (event) {
    if (event.target.closest("[data-close]")) { close(); }
  });
  document.addEventListener("keydown", function (event) {
    if (!el.classList.contains("hidden")) { onKeydown(event); }
  });

  el.querySelectorAll(".tab").forEach(function (tab) {
    tab.addEventListener("click", function () { activateTab(tab.getAttribute("data-tab")); });
  });
  saveBtn.addEventListener("click", saveGeneral);
  if (modelRefresh) { modelRefresh.addEventListener("click", refreshModels); }
  advancedSave.addEventListener("click", saveAdvanced);
  memorySearchBtn.addEventListener("click", function () { loadMemory(memorySearch.value.trim()); });
  trackComposition(memorySearch);
  memorySearch.addEventListener("keydown", function (event) {
    if (composingNow(memorySearch, event)) { return; }
    if (event.key === "Enter") { loadMemory(memorySearch.value.trim()); }
  });
  memoryAdd.addEventListener("click", addMemory);
  if (exportBtn) {
    exportBtn.addEventListener("click", function () {
      postJson("/api/command", { name: "export", args: "" }).then(function (result) {
        services.showNotice(result.markdown || "", "info");
        services.toast(t("toast.exported", result.path || ""), "success");
      }).catch(function (err) { services.toast(err.message || t("toast.requestFailed"), "error"); });
    });
  }
  if (shortcutsBtn) { shortcutsBtn.addEventListener("click", function () { services.showShortcuts(); }); }

  return {
    open: open,
    close: close,
    refreshAbout: loadAbout,
    activateTab: activateTab
  };
}
