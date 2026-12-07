// Application bootstrap: wires the transcript, sidebar, composer, settings and SSE stream.
import { hydrateIcons } from "./icons.js";
import { t, setLang, getLang, applyI18n } from "./i18n.js";
import { gateEvent, beginRequest, endRequest, adoptTurn, adoptCancelAnswer } from "./turngate.js";
import { getJson, postJson, connectStream, postSessionChange, setSessionVersion, setStaleSessionHandler } from "./api.js";
import { createTranscript } from "./messages.js";
import { createSidebar } from "./sidebar.js";
import { createComposer } from "./composer.js";
import { createSettings } from "./settings.js";
import { createPalette, createDispatcher, loadCommands } from "./commands.js";
import { toast, toastError } from "./toast.js";

const $ = function (id) { return document.getElementById(id); };

const els = {
  app: $("app"),
  sidebar: $("sidebar"),
  sidebarClose: $("sidebar-close"),
  sidebarScrim: $("sidebar-scrim"),
  menuBtn: $("menu-btn"),
  newSession: $("new-session"),
  sessionSearch: $("session-search"),
  sessionList: $("session-list"),
  sessionCount: $("session-count"),
  modelName: $("model-name"),
  agentName: $("agent-name"),
  projectName: $("project-name"),
  version: $("version"),
  settingsBtn: $("settings-btn"),
  connDot: $("conn-dot"),
  connText: $("conn-text"),
  sessionTitle: $("session-title"),
  activity: $("activity"),
  activityText: $("activity-text"),
  cancel: $("cancel"),
  usageChip: $("usage-chip"),
  messages: $("messages"),
  scrollBottom: $("scroll-bottom"),
  input: $("input"),
  send: $("send"),
  attachBtn: $("attach-btn"),
  attachInput: $("attach-input"),
  attachments: $("attachments"),
  composerHint: $("composer-hint"),
  palette: $("palette"),
  dropOverlay: $("drop-overlay"),
  settingsDrawer: $("settings-drawer"),
  settingModel: $("setting-model"),
  settingAgent: $("setting-agent"),
  settingLanguage: $("setting-language"),
  settingTheme: $("setting-theme"),
  settingMode: $("setting-mode"),
  advancedForm: $("advanced-form"),
  advancedSave: $("advanced-save"),
  settingsSave: $("settings-save"),
  memorySearch: $("memory-search"),
  memorySearchBtn: $("memory-search-btn"),
  memoryList: $("memory-list"),
  memoryTitle: $("memory-title"),
  memoryContent: $("memory-content"),
  memoryAdd: $("memory-add"),
  skillList: $("skill-list"),
  skillDetail: $("skill-detail"),
  mcpList: $("mcp-list"),
  aboutVersion: $("about-version"),
  aboutWorkspace: $("about-workspace"),
  aboutTools: $("about-tools"),
  aboutSession: $("about-session"),
  exportBtn: $("export-btn"),
  shortcutsBtn: $("shortcuts-btn")
};

const state = {
  busy: false,
  connected: false,
  snapshot: null,
  lastUsage: null,
  sessionIdentity: "",
  // Turn gate (see turngate.js): the turn the view follows, whether a sent message is still
  // waiting for its accepted id, and the events held in that window.
  turnId: "",
  pending: false,
  buffered: []
};

hydrateIcons();

/* ---------------- theme ---------------- */

function applyTheme(theme) {
  const next = theme === "light" ? "light" : "dark";
  document.documentElement.setAttribute("data-theme", next);
  try { localStorage.setItem("topt-theme", next); } catch (err) { /* ignore */ }
}

function setLanguage(lang) {
  setLang(lang);
  applyI18n(document);
  // Re-render so translated labels embedded in the transcript follow the switch.
  loadCurrentSession();
}

try {
  const savedTheme = localStorage.getItem("topt-theme");
  if (savedTheme) { applyTheme(savedTheme); }
} catch (err) { /* ignore */ }

/* ---------------- transcript + services ---------------- */

const transcript = createTranscript({
  container: els.messages,
  onEdit: function (text, turnEl) { editTurn(turnEl, text); },
  onRetry: function (text, turnEl) { retryTurn(turnEl, text); }
});

const palette = createPalette(els.palette);

function showShortcuts() {
  const rows = [
    ["Enter", t("shortcut.send")],
    ["Shift+Enter", t("shortcut.newline")],
    ["Esc", t("shortcut.stop")],
    ["Ctrl/Cmd+K", t("shortcut.palette")],
    ["Ctrl/Cmd+B", t("shortcut.sidebar")],
    ["Ctrl/Cmd+/", t("shortcut.settings")]
  ];
  transcript.showNotice("### " + t("shortcuts.title") + "\n\n" +
    rows.map(function (row) { return "- `" + row[0] + "` — " + row[1]; }).join("\n"), "info");
}

const services = {
  toast: toast,
  showNotice: function (markdown, kind) { transcript.showNotice(markdown, kind); },
  showShortcuts: showShortcuts,
  newSession: function () { newSession(); },
  clearView: function () { transcript.clear(); },
  applyTheme: applyTheme,
  setLanguage: function (lang) { setLanguage(lang); },
  refreshState: function () { return refreshState(); },
  openSettingsTab: function (tab) { settings.open(tab); },
  getState: function () { return state.snapshot; }
};

const settings = createSettings({
  el: els.settingsDrawer,
  services: services,
  modelSelect: els.settingModel,
  agentSelect: els.settingAgent,
  languageSelect: els.settingLanguage,
  themeSelect: els.settingTheme,
  modeLabel: els.settingMode,
  advancedForm: els.advancedForm,
  advancedSave: els.advancedSave,
  saveBtn: els.settingsSave,
  memorySearch: els.memorySearch,
  memorySearchBtn: els.memorySearchBtn,
  memoryList: els.memoryList,
  memoryTitle: els.memoryTitle,
  memoryContent: els.memoryContent,
  memoryAdd: els.memoryAdd,
  skillList: els.skillList,
  skillDetail: els.skillDetail,
  mcpList: els.mcpList,
  aboutVersion: els.aboutVersion,
  aboutWorkspace: els.aboutWorkspace,
  aboutTools: els.aboutTools,
  aboutSession: els.aboutSession,
  exportBtn: els.exportBtn,
  shortcutsBtn: els.shortcutsBtn
});

const dispatch = createDispatcher(services);

const sidebar = createSidebar({
  listEl: els.sessionList,
  countEl: els.sessionCount,
  onOpen: function (id) { openSession(id); },
  onRename: function (id, title) {
    postSessionChange("/api/session/rename", { id: id, title: title }).then(function () {
      toast(t("session.renamed"), "success");
      refreshState();
    }).catch(function (err) { toastError(err, t("toast.requestFailed")); });
  },
  onDelete: function (id) {
    postSessionChange("/api/session/delete", { id: id }).then(function () {
      toast(t("session.deleted"), "success");
      refreshState();
      loadCurrentSession();
    }).catch(function (err) { toastError(err, t("toast.requestFailed")); });
  }
});

const composer = createComposer({
  input: els.input,
  sendBtn: els.send,
  cancelBtn: els.cancel,
  attachBtn: els.attachBtn,
  attachInput: els.attachInput,
  attachmentsEl: els.attachments,
  hintEl: els.composerHint,
  palette: palette,
  dropOverlay: els.dropOverlay,
  toast: toast,
  onSend: function (text, images) { sendMessage(text, images); },
  onLine: function (line) {
    dispatch(line).catch(function (err) { toastError(err, t("toast.requestFailed")); });
  },
  onCancel: function () { cancelTurn(); }
});

/* ---------------- activity + connection ---------------- */

// The label carries elapsed seconds so a long wait proves it is still working
// instead of looking frozen. The counter restarts when the phase changes.
let activityLabel = "";
let activitySince = 0;
let activityTimer = null;

function renderActivity() {
  if (!activityLabel) { return; }
  const seconds = Math.floor((Date.now() - activitySince) / 1000);
  els.activityText.textContent = seconds > 0 ? (activityLabel + "  " + seconds + "s") : activityLabel;
}

function setActivity(text) {
  if (!text) {
    if (activityTimer) { clearInterval(activityTimer); activityTimer = null; }
    activityLabel = "";
    els.activity.classList.add("hidden");
    return;
  }
  if (text !== activityLabel) {
    activityLabel = text;
    activitySince = Date.now();
  }
  renderActivity();
  els.activity.classList.remove("hidden");
  if (!activityTimer) { activityTimer = setInterval(renderActivity, 1000); }
}

function setConnected(connected) {
  state.connected = connected;
  els.connDot.className = "dot " + (connected ? "online" : "offline");
  els.connText.textContent = connected ? t("conn.connected") : t("conn.disconnected");
}

function setBusy(busy) {
  state.busy = busy;
  composer.setBusy(busy);
  if (!busy) { setActivity(null); }
}

/* ---------------- usage chip ---------------- */

function renderUsageChip(contextUsed, contextLimit, usage) {
  const info = usage || {};
  let label = "";
  let title = "";
  if (contextLimit) {
    const percent = Math.min(100, Math.round(((contextUsed || info.contextUsed || 0) / contextLimit) * 100));
    label = t("usage.context") + " " + percent + "%";
    title = t("usage.context") + " " + (contextUsed || info.contextUsed || 0) + " / " + contextLimit;
  } else if (info.sessionInput !== undefined || info.sessionOutput !== undefined) {
    label = "tok " + (info.sessionInput || 0) + "/" + (info.sessionOutput || 0);
  }
  if (!label) { els.usageChip.classList.add("hidden"); return; }
  els.usageChip.textContent = label;
  els.usageChip.title = title || t("usage.title");
  els.usageChip.classList.remove("hidden");
}

els.usageChip.addEventListener("click", function () { settings.open("about"); });

/* ---------------- state ---------------- */

async function refreshState() {
  try {
    const info = await getJson("/api/state");
    state.snapshot = info;
    // The version of the session this view now shows (also bumped when a turn ends).
    // Session-changing requests send it back, so the server can refuse a change built on a
    // stale snapshot instead of silently overwriting it.
    setSessionVersion(info.sessionVersion);
    // Switching workspace (or opening another session elsewhere) changes the identity
    // of the conversation on screen; the transcript has to follow, or the new project
    // name is shown next to the old project's turns.
    const identity = String(info.project || "") + "|" + (info.session ? String(info.session.id) : "");
    if (state.sessionIdentity && identity !== state.sessionIdentity) { loadCurrentSession(); }
    state.sessionIdentity = identity;
    els.modelName.textContent = info.model || t("meta.none");
    els.modelName.title = info.model || "";
    els.agentName.textContent = info.agent || "—";
    els.projectName.textContent = (info.project || "").split(/[\\/]/).pop() || info.project || "—";
    els.projectName.title = info.project || "";
    els.version.textContent = info.version || "—";
    els.sessionTitle.textContent = info.session ? (info.session.title || info.session.id) : t("session.untitled");
    els.sessionTitle.title = info.session ? info.session.id : "";
    if (typeof info.expandDetails === "boolean") { transcript.setExpandDetails(info.expandDetails); }
    sidebar.setData(info);
    if (info.hasLanguage) { setLang(info.language || getLang()); }
    applyI18n(document);
    if (info.theme) { applyTheme(info.theme); }
    if (info.busy !== state.busy) { setBusy(Boolean(info.busy)); }
    // The server owns the identity of the running turn: a reload mid-turn, or a chat
    // response that arrived before the first event, must pin Stop to the right turn. A
    // snapshot is authoritative, so it also releases any events held while a sent message
    // was waiting for its id; they are replayed once the id is known.
    if (typeof info.turnId === "string") { replayEvents(adoptTurn(state, info.turnId)); }
    // A reload during a pending question must bring the card back, and the same
    // holds for a permission card: the turn is blocked until it is answered.
    if (info.question && info.question.id && !transcript.hasQuestion(info.question.id)) {
      transcript.addQuestion(info.question);
    }
    if (info.permission && info.permission.id && !transcript.hasPermission(info.permission.id)) {
      transcript.addPermission(info.permission);
    }
    if (info.usage) {
      renderUsageChip(info.usage.input, info.contextLimit, {
        sessionInput: info.usage.input,
        sessionOutput: info.usage.output,
        contextUsed: state.lastUsage ? state.lastUsage.contextUsed : 0
      });
    }
    settings.refreshAbout(info);
    return info;
  } catch (err) {
    return null;
  }
}

async function loadCurrentSession() {
  const identity = state.sessionIdentity;
  try {
    const payload = await getJson("/api/session/current");
    // A history load that resolves after the user switched session or workspace must not
    // paint the new session with the old one's turns (the identity changed meanwhile).
    if (state.sessionIdentity && state.sessionIdentity !== identity) { return; }
    transcript.renderTurns(payload.turns || [], payload.usage);
    // renderTurns wipes the container, so a pending question *and* a pending permission
    // card have to be re-added here: the turn is blocked on one of them and the card used
    // to stay gone until another event (or the timeout) rebuilt it.
    const pendingQuestion = state.snapshot && state.snapshot.question;
    if (pendingQuestion && pendingQuestion.id) { transcript.addQuestion(pendingQuestion); }
    const pendingPermission = state.snapshot && state.snapshot.permission;
    if (pendingPermission && pendingPermission.id) { transcript.addPermission(pendingPermission); }
  } catch (err) { /* ignore */ }
}

/* ---------------- actions ---------------- */

function currentTurnIndex(turnEl) {
  const turns = Array.prototype.slice.call(els.messages.querySelectorAll(".turn:not(.notice-turn)"));
  return turns.indexOf(turnEl);
}

async function rewindTo(keepTurns) {
  await postSessionChange("/api/session/rewind", { keepUserTurns: keepTurns });
  await loadCurrentSession();
}

function retryTurn(turnEl, text) {
  const index = currentTurnIndex(turnEl);
  if (index < 0) { return; }
  rewindTo(index).then(function () { sendMessage(text, []); }).catch(function (err) {
    toastError(err, t("toast.requestFailed"));
  });
}

function editTurn(turnEl, text) {
  const index = currentTurnIndex(turnEl);
  if (index < 0) { return; }
  rewindTo(index).then(function () { composer.setValue(text); }).catch(function (err) {
    toastError(err, t("toast.requestFailed"));
  });
}

function sendMessage(text, images) {
  if (state.busy) { return; }
  transcript.beginTurn(text, images ? images.length : 0);
  setBusy(true);
  setActivity(t("activity.waiting"));
  // The accepted id is not known yet: the new turn's events may already be arriving, so they
  // are held instead of being read as stale (see turngate.js).
  beginRequest(state);
  const body = { text: text };
  if (images && images.length) {
    body.images = images.map(function (image) {
      return { name: image.name, mediaType: image.mediaType, data: image.data };
    });
  }
  postJson("/api/chat", body).then(function (result) {
    if (result && result.error) {
      transcript.showError(result.error);
      endRequest(state);
      setBusy(false);
      return;
    }
    // The server hands the id of the accepted turn back with the response, so a Stop
    // clicked during setup pins *this* turn instead of the previous one. Adopting it also
    // releases the events that arrived before this answer; they are replayed in order.
    replayEvents(adoptTurn(state, result && result.turnId));
  }).catch(function (err) {
    transcript.showError(err.message || t("toast.requestFailed"));
    endRequest(state);
    setBusy(false);
  });
}

function cancelTurn() {
  // The turn id pins the request to the turn the user is looking at: cancelling a turn
  // that already finished must not unlock the next one. A failure is surfaced (the server
  // answers 409 when the turn it names is no longer running). The answer only rebinds the
  // view when the turn it named is still the current one - a late answer must not roll the
  // identity back while a newer turn runs.
  const requested = state.turnId || "";
  postJson("/api/cancel", { turnId: requested }).then(function (result) {
    adoptCancelAnswer(state, requested, result && result.turnId);
  }).catch(function (err) {
    toastError(err, t("toast.requestFailed"));
    refreshState();
  });
}

function newSession() {
  if (state.busy) { return; }
  postSessionChange("/api/session/new", {}).then(function () {
    transcript.clear();
    refreshState();
    composer.focus();
  }).catch(function (err) { toastError(err, t("toast.requestFailed")); });
}

function openSession(id) {
  if (state.busy) { return; }
  postSessionChange("/api/session/open", { id: id }).then(function (result) {
    transcript.renderTurns(result.turns || [], result.usage);
    refreshState();
    closeSidebar();
    composer.focus();
  }).catch(function (err) { toastError(err, t("toast.requestFailed")); });
}

/* ---------------- SSE ---------------- */

function replayEvents(events) {
  // A held event goes through the same path as a live one: by now the accepted id is known,
  // so it is applied (or dropped if it belongs to another turn).
  for (let index = 0; index < events.length; index++) { handleEvent(events[index]); }
}

function handleEvent(event) {
  // A turn owns its events: a stale event from a finished turn is dropped instead of
  // clearing the running turn's view or rewriting the id that Stop names. While a sent
  // message waits for its accepted id, events of an unknown turn are held, not dropped (see
  // turngate.js).
  const decision = gateEvent(state, event);
  if (decision.action !== "apply") { return; }
  state.turnId = decision.turnId;
  switch (event.type) {
    case "ready":
      setConnected(true);
      refreshState();
      break;
    case "state":
      refreshState();
      break;
    case "text":
      transcript.appendText(String(event.text || ""));
      setActivity(t("activity.generating"));
      break;
    case "reasoning":
      transcript.appendReasoning(String(event.text || ""));
      setActivity(t("activity.thinking"));
      break;
    case "tool":
      transcript.addTool(event.name, event.arguments, event.id);
      setActivity(t("activity.tool", event.name || "tool"));
      break;
    case "tool_result":
      transcript.finishTool({ id: event.id, name: event.name, text: event.text, ok: event.ok, ms: event.ms });
      setActivity(t("activity.thinking"));
      break;
    case "question":
      transcript.addQuestion(event);
      setActivity(t("question.waiting"));
      break;
    case "question_done":
      transcript.resolveQuestion(event.id, event);
      setActivity(t("activity.thinking"));
      break;
    case "permission":
      transcript.addPermission(event);
      setActivity(t("permission.waiting"));
      break;
    case "permission_done":
      transcript.resolvePermission(event.id, event);
      setActivity(t("activity.thinking"));
      break;
    case "usage":
      state.lastUsage = event;
      transcript.setUsage(event);
      renderUsageChip(event.contextUsed, event.contextLimit, event);
      break;
    case "error":
      transcript.showError(event.message);
      break;
    case "notice":
      transcript.showNotice(String(event.markdown || ""), String(event.kind || "info"));
      break;
    case "cancelled":
      break;
    case "done":
      transcript.clearQuestions({ cancelled: true });
      // A prompt killed together with the turn never got its own done event.
      transcript.clearPermissions({ cancelled: true });
      transcript.endTurn(state.lastUsage);
      setBusy(false);
      state.lastUsage = null;
      refreshState();
      break;
    default:
      break;
  }
}

connectStream({
  onOpen: function () { setConnected(true); },
  onError: function () { setConnected(false); },
  onEvent: handleEvent
});

/* ---------------- sidebar (mobile) ---------------- */

function openSidebar() { els.app.classList.add("sidebar-open"); }
function closeSidebar() { els.app.classList.remove("sidebar-open"); }

els.menuBtn.addEventListener("click", function () {
  els.app.classList.toggle("sidebar-open");
});
els.sidebarClose.addEventListener("click", closeSidebar);
els.sidebarScrim.addEventListener("click", closeSidebar);
els.settingsBtn.addEventListener("click", function () { settings.open("general"); });
els.newSession.addEventListener("click", newSession);
els.sessionSearch.addEventListener("input", function () { sidebar.setQuery(els.sessionSearch.value); });

els.scrollBottom.addEventListener("click", function () { transcript.scrollToBottom(); });
els.messages.addEventListener("scroll", function () {
  els.scrollBottom.classList.toggle("hidden", transcript.isNearBottom());
});

/* ---------------- keyboard shortcuts ---------------- */

document.addEventListener("keydown", function (event) {
  const meta = event.ctrlKey || event.metaKey;
  if (!meta) { return; }
  if (event.key === "k" || event.key === "K") {
    event.preventDefault();
    composer.focus();
  } else if (event.key === "b" || event.key === "B") {
    event.preventDefault();
    els.app.classList.toggle("sidebar-open");
  } else if (event.key === "/") {
    event.preventDefault();
    showShortcuts();
  }
});

/* ---------------- boot ---------------- */

applyI18n(document);
loadCommands().then(function () { /* palette reads the refreshed list */ });
// postSessionChange retries a rejected session change (409) once, after reloading the view
// it was built from; the transcript has to come along, or the retry would rewrite turns the
// view no longer matches.
setStaleSessionHandler(function () {
  return refreshState().then(function () { return loadCurrentSession(); });
});

refreshState().then(function () {
  loadCurrentSession();
});
composer.focus();
