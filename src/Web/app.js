// Application bootstrap: wires the transcript, sidebar, composer, settings and SSE stream.
import { hydrateIcons } from "./icons.js";
import { t, setLang, getLang, applyI18n } from "./i18n.js";
import { gateEvent, beginRequest, endRequest, adoptTurn, adoptCancelAnswer } from "./turngate.js";
import { getJson, postJson, connectStream, postSessionChange, setSessionVersion, setStaleSessionHandler } from "./api.js";
import { createTranscript, cacheHitPercent, formatDuration } from "./messages.js";
import { createSidebar } from "./sidebar.js";
import { createFilesPanel } from "./files.js";
import { createComposer, buildChatBody } from "./composer.js";
import { createSettings } from "./settings.js";
import { createPalette, createDispatcher, loadCommands, getCommands, createCommandBar } from "./commands.js";
import { toast, toastError } from "./toast.js";
import { normalizeGlass, resolveGlass, readGlassEnvironment } from "./glass.js";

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
  crumbProject: $("crumb-project"),
  themeColor: $("theme-color"),
  settingsBtn: $("settings-btn"),
  connDot: $("conn-dot"),
  connText: $("conn-text"),
  sessionTitle: $("session-title"),
  activity: $("activity"),
  activityText: $("activity-text"),
  cancel: $("cancel"),
  usageChip: $("usage-chip"),
  usagePopover: $("usage-popover"),
  messages: $("messages"),
  srLive: $("sr-live"),
  cmdbar: $("cmdbar"),
  cmdbarInput: $("cmdbar-input"),
  cmdbarList: $("cmdbar-list"),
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
  settingModelRefresh: $("setting-model-refresh"),
  settingModelHint: $("setting-model-hint"),
  settingReasoning: $("setting-reasoning"),
  settingAgent: $("setting-agent"),
  settingLanguage: $("setting-language"),
  settingTheme: $("setting-theme"),
  settingAccent: $("setting-accent"),
  settingGlass: $("setting-glass"),
  glassEffective: $("glass-effective"),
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
  shortcutsBtn: $("shortcuts-btn"),
  filesPanel: $("files-panel"),
  filesList: $("files-list"),
  filesCrumbs: $("files-crumbs"),
  filesBtn: $("files-btn"),
  filesRefresh: $("files-refresh"),
  filesClose: $("files-close"),
  filesScrim: $("files-scrim")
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

let stateRefreshSequence = 0;

hydrateIcons();

/* ---------------- theme + accent ---------------- */

const themeMedia = window.matchMedia("(prefers-color-scheme: light)");
const ACCENTS = ["blue", "violet", "teal", "amber", "rose"];

// The preference is "system" | "dark" | "light". It stays null until the user picks one, so
// the server's theme (shared with the CLI) remains the default; once set, it is local and
// wins over the server - including "system", which the server cannot express.
let themePreference = null;

function resolveTheme(preference) {
  if (preference === "light" || preference === "dark") { return preference; }
  return themeMedia.matches ? "light" : "dark";
}

function renderTheme(resolved) {
  document.documentElement.setAttribute("data-theme", resolved);
  // Mobile browsers paint the address bar from this, so it has to follow the theme.
  if (els.themeColor) { els.themeColor.setAttribute("content", resolved === "light" ? "#eef1f7" : "#070a11"); }
  if (els.settingTheme) { els.settingTheme.value = themePreference || resolved; }
}

// An explicit choice (the settings select, or a restored preference).
function applyTheme(theme) {
  themePreference = (theme === "light" || theme === "dark") ? theme : "system";
  try { localStorage.setItem("topt-theme", themePreference); } catch (err) { /* ignore */ }
  renderTheme(resolveTheme(themePreference));
}

// A theme pushed by the server: it decides until the user has expressed a preference.
function applyServerTheme(theme) {
  if (themePreference) { return; }
  renderTheme(theme === "light" ? "light" : "dark");
}

function applyAccent(accent) {
  const next = ACCENTS.indexOf(accent) >= 0 ? accent : "blue";
  document.documentElement.setAttribute("data-accent", next);
  if (els.settingAccent) { els.settingAccent.value = next; }
  try { localStorage.setItem("topt-accent", next); } catch { /* ignore */ }
}

let glassPreference = 'auto';
function renderGlass() {
  const effective = resolveGlass(glassPreference, readGlassEnvironment());
  document.documentElement.setAttribute('data-glass', effective);
  if (els.settingGlass) els.settingGlass.value = glassPreference;
  if (els.glassEffective) els.glassEffective.textContent = t('glass.effective') + ' ' + t('glass.' + effective);
}
function applyGlass(value) {
  glassPreference = normalizeGlass(value);
  try { localStorage.setItem('topt-glass', glassPreference); } catch { /* local preference only */ }
  renderGlass();
}
try { glassPreference = normalizeGlass(localStorage.getItem('topt-glass')); } catch { /* default auto */ }
renderGlass();
if (navigator.connection && navigator.connection.addEventListener) navigator.connection.addEventListener('change', renderGlass);
for (const query of ['(prefers-reduced-transparency: reduce)', '(prefers-contrast: more)', '(forced-colors: active)']) {
  const media = window.matchMedia(query);
  if (media.addEventListener) media.addEventListener('change', renderGlass);
  else if (media.addListener) media.addListener(renderGlass);
}

function setLanguage(lang) {
  setLang(lang);
  applyI18n(document);
  renderGlass();
  // Re-render so translated labels embedded in the transcript follow the switch.
  loadCurrentSession();
}

// The OS can switch while the page is open; only a "system" preference follows it.
function onSystemThemeChange() {
  if (themePreference === "system") { renderTheme(resolveTheme("system")); }
}
if (themeMedia.addEventListener) { themeMedia.addEventListener("change", onSystemThemeChange); }
else if (themeMedia.addListener) { themeMedia.addListener(onSystemThemeChange); }

try {
  const savedTheme = localStorage.getItem("topt-theme");
  if (savedTheme) { applyTheme(savedTheme); }
  applyAccent(localStorage.getItem("topt-accent") || "blue");
} catch (err) { /* ignore */ }

/* ---------------- transcript + services ---------------- */

const transcript = createTranscript({
  container: els.messages,
  onEdit: function (text, turnEl) { editTurn(turnEl, text); },
  onRetry: function (text, turnEl) { retryTurn(turnEl, text); },
  emptyExtra: decorateEmptyState
});

// The empty state is built by the transcript whenever it is (re)rendered, so it has to be a
// function of the state at that moment, not a one-off decoration.
function decorateEmptyState(node) {
  const snapshot = state.snapshot || {};

  const recent = (snapshot.sessions || []).slice(0, 4);
  if (recent.length) {
    const block = document.createElement("div");
    block.className = "empty-block";
    const title = document.createElement("div");
    title.className = "empty-block-title";
    title.textContent = t("empty.recent");
    block.appendChild(title);
    const list = document.createElement("div");
    list.className = "empty-actions";
    recent.forEach(function (item) {
      const button = document.createElement("button");
      button.type = "button";
      button.className = "empty-action";
      button.textContent = item.title || item.id;
      button.title = item.id;
      button.addEventListener("click", function () { openSession(item.id); });
      list.appendChild(button);
    });
    block.appendChild(list);
    node.appendChild(block);
  }

  const wanted = ["/help", "/status", "/diff", "/compact", "/export"];
  const commands = (getCommands() || []).filter(function (item) {
    return item && wanted.indexOf(item.name) >= 0;
  }).slice(0, wanted.length);
  if (commands.length) {
    const block = document.createElement("div");
    block.className = "empty-block";
    const title = document.createElement("div");
    title.className = "empty-block-title";
    title.textContent = t("empty.commands");
    block.appendChild(title);
    const list = document.createElement("div");
    list.className = "empty-actions";
    commands.forEach(function (item) {
      const button = document.createElement("button");
      button.type = "button";
      button.className = "empty-action";
      button.textContent = item.name;
      button.title = item.description || item.name;
      // Prefill instead of running: the user still gets to add arguments.
      button.addEventListener("click", function () {
        composer.setValue(item.name + " ");
        composer.focus();
      });
      list.appendChild(button);
    });
    block.appendChild(list);
    node.appendChild(block);
  }
}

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
  applyAccent: applyAccent,
  applyGlass: applyGlass,
  resolveTheme: function (preference) { return resolveTheme(preference); },
  setLanguage: function (lang) { setLanguage(lang); },
  refreshState: function () { return refreshState(); },
  openSettingsTab: function (tab) { settings.open(tab); },
  getState: function () { return state.snapshot; }
};

const settings = createSettings({
  el: els.settingsDrawer,
  services: services,
  modelSelect: els.settingModel,
  modelRefresh: els.settingModelRefresh,
  modelHint: els.settingModelHint,
  reasoningSelect: els.settingReasoning,
  agentSelect: els.settingAgent,
  languageSelect: els.settingLanguage,
  themeSelect: els.settingTheme,
  accentSelect: els.settingAccent,
  glassSelect: els.settingGlass,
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

// Workspace file panel (right). Created here so refreshState can reload it on a switch.
const filesPanel = createFilesPanel({
  listEl: els.filesList,
  crumbsEl: els.filesCrumbs,
  toast: toast
});

/* ---------------- command bar (Ctrl+K) ---------------- */

const commandBar = createCommandBar({ el: els.cmdbar, input: els.cmdbarInput, listEl: els.cmdbarList });

const SETTINGS_TABS = ["general", "advanced", "memory", "skills", "mcp", "about"];

// Commands, sessions and settings tabs in one search: the things a user reaches for
// mid-session but would otherwise have to remember a slash command or open a drawer for.
function commandBarItems() {
  const items = [];

  (getCommands() || []).forEach(function (command) {
    items.push({
      title: command.name,
      subtitle: command.description || "",
      kind: t("cmd.kind.command"),
      icon: "terminal",
      run: function () {
        if (['/why','/propose','/apply','/preset','/compat','/finddoc'].includes(command.name)) { composer.setValue(command.name + ' '); composer.focus(); }
        else { dispatch(command.name); }
      }
    });
  });

  const snapshot = state.snapshot || {};
  (snapshot.sessions || []).slice(0, 12).forEach(function (session) {
    items.push({
      title: session.title || session.id,
      subtitle: session.id,
      keywords: session.id,
      kind: t("cmd.kind.session"),
      icon: "file",
      run: function () { openSession(session.id); }
    });
  });

  SETTINGS_TABS.forEach(function (tab) {
    items.push({
      title: t("tab." + tab),
      subtitle: t("action.settings"),
      kind: t("cmd.kind.setting"),
      icon: "settings",
      run: function () { settings.open(tab); }
    });
  });

  return items;
}

function toggleCommandBar() {
  if (commandBar.isOpen()) { commandBar.close(); return; }
  commandBar.open(commandBarItems);
}

const sidebar = createSidebar({
  listEl: els.sessionList,
  countEl: els.sessionCount,
  onOpen: function (id) { openSession(id); },
  onRename: function (id, title) {
    // Safe to retry after a conflict: the id names the session, so the retry cannot land on a
    // different one.
    postSessionChange("/api/session/rename", { id: id, title: title }, { retryOnConflict: true }).then(function () {
      toast(t("session.renamed"), "success");
      refreshState();
    }).catch(function (err) { toastError(err, t("toast.requestFailed")); });
  },
  onDelete: function (id) {
    // Also names its target, so a stale-view conflict is repeatable.
    postSessionChange("/api/session/delete", { id: id }, { retryOnConflict: true }).then(function () {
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
  onSend: function (text, images) { return sendMessage(text, images); },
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

/* ---------------- live region ---------------- */

// Announcements are turn-level on purpose: a screen reader that followed every streamed token
// would be unintelligible, so only milestones reach it.
let lastAnnouncement = "";

function announce(text) {
  if (!els.srLive) { return; }
  // The region is already populated: re-writing the same string is a no-op for some
  // readers, so alternate a trailing space to force a fresh announcement.
  const next = text === lastAnnouncement ? text + " " : text;
  lastAnnouncement = text;
  els.srLive.textContent = next;
}

/* ---------------- usage chip + popover ---------------- */

// What the popover shows: the resolved context figure plus whatever the caller knows. Kept
// here so the chip and the popover never disagree.
let usageInfo = null;

function formatCount(value) {
  const number = Number(value || 0);
  if (!isFinite(number)) { return "0"; }
  if (number >= 1000000) { return (number / 1000000).toFixed(1) + "M"; }
  if (number >= 1000) { return (number / 1000).toFixed(1) + "k"; }
  return String(Math.round(number));
}

function readUsageField(source, soft, hard) {
  if (!source) { return null; }
  if (source[soft] !== undefined && source[soft] !== null) { return Number(source[soft]); }
  if (source[hard] !== undefined && source[hard] !== null) { return Number(source[hard]); }
  return null;
}

function renderUsageChip(contextUsed, contextLimit, usage) {
  const info = usage || {};
  const used = Number(contextUsed || info.contextUsed || 0);
  // The topbar popover is the *session* view, so the session counters win over the per-turn
  // ones the live event also carries (each turn's own numbers are in its foot).
  usageInfo = {
    contextUsed: used,
    contextLimit: Number(contextLimit || 0),
    model: info.model || (state.snapshot && state.snapshot.model) || "",
    input: readUsageField(info, "sessionInput", "input"),
    output: readUsageField(info, "sessionOutput", "output"),
    cacheRead: readUsageField(info, "sessionCacheRead", "cacheRead"),
    cacheWrite: readUsageField(info, "sessionCacheWrite", "cacheWrite"),
    promptTokens: readUsageField(info, "sessionPromptTokens", "promptTokens"),
    seconds: info.seconds || null
  };

  let label = "";
  // The context figure is only known once a turn has reported it. Before that, "0%" would be
  // a claim we cannot back, so the chip falls back to the session counters instead.
  if (usageInfo.contextLimit && used > 0) {
    const percent = Math.min(100, Math.round((used / usageInfo.contextLimit) * 100));
    label = t("usage.context") + " " + percent + "%";
  } else if (usageInfo.input !== null || usageInfo.output !== null) {
    label = t("usage.session") + " " + formatCount(usageInfo.input) + "/" + formatCount(usageInfo.output);
  }

  if (!label) {
    els.usageChip.classList.add("hidden");
    closeUsagePopover();
    return;
  }
  els.usageChip.textContent = label;
  els.usageChip.title = t("usage.title");
  els.usageChip.classList.remove("hidden");
  if (!els.usagePopover.classList.contains("hidden")) { renderUsagePopover(); }
}

function usageRow(label, value) {
  const row = document.createElement("div");
  row.className = "pv-row";
  const name = document.createElement("span");
  name.className = "pv-label";
  name.textContent = label;
  const amount = document.createElement("b");
  amount.className = "pv-value";
  amount.textContent = value;
  row.appendChild(name);
  row.appendChild(amount);
  return row;
}

function renderUsagePopover() {
  const popover = els.usagePopover;
  popover.textContent = "";
  if (!usageInfo) { return; }

  const head = document.createElement("div");
  head.className = "pv-head";
  head.textContent = t("usage.title");
  popover.appendChild(head);

  const rows = [];
  if (usageInfo.model) { rows.push(usageRow(t("meta.model"), usageInfo.model)); }
  if (usageInfo.input !== null) { rows.push(usageRow(t("usage.input"), formatCount(usageInfo.input))); }
  if (usageInfo.output !== null) { rows.push(usageRow(t("usage.output"), formatCount(usageInfo.output))); }
  const hit = cacheHitPercent(usageInfo);
  if (hit !== null) { rows.push(usageRow(t("usage.cache"), hit + "%")); }
  if (usageInfo.cacheRead) { rows.push(usageRow(t("usage.cacheRead"), formatCount(usageInfo.cacheRead))); }
  if (usageInfo.cacheWrite) { rows.push(usageRow(t("usage.cacheWrite"), formatCount(usageInfo.cacheWrite))); }
  if (usageInfo.promptTokens) { rows.push(usageRow(t("usage.prompt"), formatCount(usageInfo.promptTokens))); }
  if (usageInfo.contextLimit && usageInfo.contextUsed > 0) {
    const percent = Math.min(100, Math.round((usageInfo.contextUsed / usageInfo.contextLimit) * 100));
    rows.push(usageRow(t("usage.context"), formatCount(usageInfo.contextUsed) + " / " + formatCount(usageInfo.contextLimit) + "  (" + percent + "%)"));
  }
  if (usageInfo.seconds) { rows.push(usageRow(t("usage.elapsed"), formatDuration(usageInfo.seconds))); }
  if (!rows.length) {
    const empty = document.createElement("div");
    empty.className = "pv-empty";
    empty.textContent = t("usage.none");
    popover.appendChild(empty);
    return;
  }
  rows.forEach(function (row) { popover.appendChild(row); });
}

function openUsagePopover() {
  renderUsagePopover();
  els.usagePopover.classList.remove("hidden");
  els.usageChip.setAttribute("aria-expanded", "true");
}

function closeUsagePopover() {
  els.usagePopover.classList.add("hidden");
  els.usageChip.setAttribute("aria-expanded", "false");
}

els.usageChip.addEventListener("click", function (event) {
  event.stopPropagation();
  if (els.usagePopover.classList.contains("hidden")) { openUsagePopover(); }
  else { closeUsagePopover(); }
});
// Clicking anywhere else, or pressing Esc, dismisses it (it is a glance, not a dialog).
document.addEventListener("click", function (event) {
  if (els.usagePopover.classList.contains("hidden")) { return; }
  if (event.target === els.usageChip) { return; }
  closeUsagePopover();
});

/* ---------------- state ---------------- */

async function refreshState() {
  const sequence = ++stateRefreshSequence;
  try {
    const info = await getJson("/api/state");
    if (sequence !== stateRefreshSequence) { return null; }
    state.snapshot = info;
    // The version of the session this view now shows (also bumped when a turn ends).
    // Session-changing requests send it back, so the server can refuse a change built on a
    // stale snapshot instead of silently overwriting it.
    setSessionVersion(info.sessionVersion);
    // Switching workspace (or opening another session elsewhere) changes the identity
    // of the conversation on screen; the transcript has to follow, or the new project
    // name is shown next to the old project's turns.
    const identity = String(info.project || "") + "|" + (info.session ? String(info.session.id) : "");
    const identityChanged = state.sessionIdentity && identity !== state.sessionIdentity;
    state.sessionIdentity = identity;
    if (identityChanged) {
      loadCurrentSession();
      // The file panel shows workspace files, so a switch has to return it to the new root.
      if (!filesHidden()) { filesPanel.load(""); }
    }
    els.modelName.textContent = info.model || t("meta.none");
    els.modelName.title = info.model || "";
    els.agentName.textContent = info.agent || "—";
    els.projectName.textContent = (info.project || "").split(/[\\/]/).pop() || info.project || "—";
    els.projectName.title = info.project || "";
    // The topbar shows where the session lives: workspace / session title.
    if (els.crumbProject) {
      els.crumbProject.textContent = (info.project || "").split(/[\\/]/).filter(Boolean).pop() || t("meta.none");
      els.crumbProject.title = info.project || "";
    }
    els.version.textContent = info.version || "—";
    els.sessionTitle.textContent = info.session ? (info.session.title || info.session.id) : t("session.untitled");
    els.sessionTitle.title = info.session ? info.session.id : "";
    if (typeof info.expandDetails === "boolean") { transcript.setExpandDetails(info.expandDetails); }
    sidebar.setData(info);
    if (info.hasLanguage) { setLang(info.language || getLang()); }
    applyI18n(document);
    // The connection label and the session title are set dynamically above, so they carry
    // no data-i18n attribute; re-apply the connection text here so a language switch still
    // updates it (applyI18n only rewrites the static labels).
    setConnected(state.connected);
    if (info.theme) { applyServerTheme(info.theme); }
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
      renderUsageChip(state.lastUsage ? state.lastUsage.contextUsed : 0, info.contextLimit, Object.assign({}, info.usage, {
        model: info.model,
        contextUsed: state.lastUsage ? state.lastUsage.contextUsed : 0
      }));
    }
    settings.refreshAbout(info);
    return info;
  } catch (err) {
    if (sequence !== stateRefreshSequence) { return null; }
    // The session list still shows its placeholder rows, so the page reads as "loading"
    // forever. Only replace them if nothing arrived: a failed background refresh must not wipe
    // a list that is already on screen.
    if (els.sessionList && els.sessionList.querySelector(".skeleton-row")) { showSessionListError(); }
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
    transcript.renderTurns(payload.turns || [], payload.usage, {
      model: payload.model,
      contextLimit: payload.contextLimit
    });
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
  // The transcript stores the absolute index: with a long history rendered a page at a time,
  // the position in the DOM is not the turn number retry/edit must rewind to.
  const stored = turnEl && turnEl.dataset ? Number(turnEl.dataset.turnIndex) : NaN;
  if (!isNaN(stored)) { return stored; }
  const turns = Array.prototype.slice.call(els.messages.querySelectorAll(".turn:not(.notice-turn)"));
  return turns.indexOf(turnEl);
}

async function rewindTo(keepTurns) {
  // Deliberately not retried on a conflict: `keepUserTurns` is a count in *this* conversation,
  // so replaying it after the view reloaded into another session would rewind the wrong one.
  // A conflict is surfaced instead, and the transcript has been reloaded by then.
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
  // Resolves with whether the turn was accepted, so the composer can put the text and attachments
  // back when it was not (B23).
  if (state.busy) { return Promise.resolve(false); }
  transcript.beginTurn(text, images ? images.length : 0);
  setBusy(true);
  setActivity(t("activity.waiting"));
  // The accepted id is not known yet: the new turn's events may already be arriving, so they
  // are held instead of being read as stale (see turngate.js).
  beginRequest(state);
  // Built by the same helper the composer measured, so the checked body is the posted body (R09).
  const body = buildChatBody(text, images);
  // The chain has to be returned: the composer awaits it to learn whether the turn was accepted,
  // and without the return its `.then(accepted)` receives undefined (wrapped into a completed
  // promise), so a failed send never put the text and attachments back (B23/R01).
  return postJson("/api/chat", body).then(function (result) {
    if (result && result.error) {
      transcript.showError(result.error);
      endRequest(state);
      setBusy(false);
      return false;
    }
    // The server hands the id of the accepted turn back with the response, so a Stop
    // clicked during setup pins *this* turn instead of the previous one. Adopting it also
    // releases the events that arrived before this answer; they are replayed in order.
    replayEvents(adoptTurn(state, result && result.turnId));
    return true;
  }).catch(function (err) {
    transcript.showError(err.message || t("toast.requestFailed"));
    endRequest(state);
    setBusy(false);
    return false;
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
      transcript.finishTool({ id: event.id, name: event.name, text: event.text, ok: event.ok, ms: event.ms, images: event.images });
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
      announce(t("sr.turnFailed") + ": " + String(event.message || ""));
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
      announce(t("sr.turnDone"));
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

/* ---------------- sidebar (desktop collapse + mobile drawer) ---------------- */

const narrowQuery = window.matchMedia("(max-width: 900px)");

function openSidebar() { els.app.classList.add("sidebar-open"); syncSidebarInert(); }
function closeSidebar() { els.app.classList.remove("sidebar-open"); syncSidebarInert(); }

// A hidden sidebar is hidden visually, but it was still reachable by Tab: the desktop version
// is only clipped (and the mobile one only slid off screen), so its search box, close button and
// every session row stayed in the tab order and a keyboard user landed in a panel they cannot
// see. `inert` removes the whole subtree from focus and from the accessibility tree; the CSS
// also switches it to `visibility: hidden` for browsers without inert.
function syncSidebarInert() {
  if (!els.sidebar) { return; }
  const hidden = narrowQuery.matches
    ? !els.app.classList.contains("sidebar-open")
    : els.app.classList.contains("sidebar-collapsed");
  if (hidden) {
    els.sidebar.setAttribute("inert", "");
    els.sidebar.setAttribute("aria-hidden", "true");
  }
  else {
    els.sidebar.removeAttribute("inert");
    els.sidebar.removeAttribute("aria-hidden");
  }
}

// One shortcut, two behaviours: on a narrow viewport the sidebar is an overlay that slides
// in, on a wide one it is a column that collapses. Keeping them separate is what made the
// old Ctrl+B look broken on desktop (it toggled a class only the overlay styles used).
function toggleSidebar() {
  if (narrowQuery.matches) { els.app.classList.toggle("sidebar-open"); syncSidebarInert(); return; }
  const collapsed = els.app.classList.toggle("sidebar-collapsed");
  els.menuBtn.setAttribute("aria-expanded", collapsed ? "false" : "true");
  try { localStorage.setItem("topt-sidebar", collapsed ? "collapsed" : "open"); } catch (err) { /* ignore */ }
  syncSidebarInert();
}

function restoreSidebar() {
  if (narrowQuery.matches) { syncSidebarInert(); return; }
  try {
    if (localStorage.getItem("topt-sidebar") === "collapsed") {
      els.app.classList.add("sidebar-collapsed");
      els.menuBtn.setAttribute("aria-expanded", "false");
    }
  } catch (err) { /* ignore */ }
  syncSidebarInert();
}

els.menuBtn.addEventListener("click", toggleSidebar);
els.sidebarClose.addEventListener("click", closeSidebar);
els.sidebarScrim.addEventListener("click", closeSidebar);
narrowQuery.addEventListener("change", function () {
  // Crossing the breakpoint invalidates the collapse state of the other layout.
  if (narrowQuery.matches) { els.app.classList.remove("sidebar-collapsed"); closeSidebar(); }
  else { closeSidebar(); }
  els.app.classList.remove("files-open");
  syncSidebarInert();
  syncFilesInert();
});
els.settingsBtn.addEventListener("click", function () { settings.open("general"); });
els.newSession.addEventListener("click", newSession);
els.sessionSearch.addEventListener("input", function () { sidebar.setQuery(els.sessionSearch.value); });

/* ---------------- files panel (desktop collapse + mobile drawer) ---------------- */

function filesHidden() {
  return narrowQuery.matches
    ? !els.app.classList.contains("files-open")
    : els.app.classList.contains("files-collapsed");
}

// Same reasoning as the sidebar: a clipped or slid-away panel must not keep its rows in the
// tab order, so the panel is marked inert (and aria-hidden) while it is hidden.
function syncFilesInert() {
  if (!els.filesPanel) { return; }
  if (filesHidden()) {
    els.filesPanel.setAttribute("inert", "");
    els.filesPanel.setAttribute("aria-hidden", "true");
  }
  else {
    els.filesPanel.removeAttribute("inert");
    els.filesPanel.removeAttribute("aria-hidden");
  }
}

function toggleFiles() {
  if (narrowQuery.matches) {
    const open = els.app.classList.toggle("files-open");
    if (open) { filesPanel.load(filesPanel.getDir()); }
    syncFilesInert();
    return;
  }
  const collapsed = els.app.classList.toggle("files-collapsed");
  els.filesBtn.setAttribute("aria-expanded", collapsed ? "false" : "true");
  try { localStorage.setItem("topt-files", collapsed ? "collapsed" : "open"); } catch (err) { /* ignore */ }
  if (!collapsed) { filesPanel.load(filesPanel.getDir()); }
  syncFilesInert();
}

function restoreFiles() {
  if (narrowQuery.matches) { syncFilesInert(); return; }
  let collapsed = false;
  try {
    const saved = localStorage.getItem("topt-files");
    if (saved === "collapsed") { collapsed = true; }
    else if (saved !== "open" && window.innerWidth < 1100) { collapsed = true; }
  } catch (err) { /* ignore */ }
  els.app.classList.toggle("files-collapsed", collapsed);
  els.filesBtn.setAttribute("aria-expanded", collapsed ? "false" : "true");
  syncFilesInert();
  if (!collapsed) { filesPanel.load(""); }
}

els.filesBtn.addEventListener("click", toggleFiles);
els.filesRefresh.addEventListener("click", function () { filesPanel.reload(); });
els.filesClose.addEventListener("click", function () { els.app.classList.remove("files-open"); syncFilesInert(); });
els.filesScrim.addEventListener("click", function () { els.app.classList.remove("files-open"); syncFilesInert(); });

els.scrollBottom.addEventListener("click", function () { transcript.scrollToBottom(true); });
els.messages.addEventListener("scroll", function () {
  els.scrollBottom.classList.toggle("hidden", transcript.isNearBottom());
});

/* ---------------- keyboard shortcuts ---------------- */

document.addEventListener("keydown", function (event) {
  const meta = event.ctrlKey || event.metaKey;
  if (!meta) { return; }
  if (event.key === "k" || event.key === "K") {
    event.preventDefault();
    toggleCommandBar();
  } else if (event.key === "b" || event.key === "B") {
    event.preventDefault();
    toggleSidebar();
  } else if (event.key === "/") {
    event.preventDefault();
    showShortcuts();
  }
});

// Esc closes the transient layers, innermost first. The palette and the drawer already
// handle their own Esc, so this only covers the usage popover.
document.addEventListener("keydown", function (event) {
  if (event.key !== "Escape") { return; }
  if (!els.usagePopover.classList.contains("hidden")) { closeUsagePopover(); }
});

/* ---------------- boot ---------------- */

// The first /api/state can take a moment; placeholder rows make the wait read as loading
// instead of "there are no sessions".
function showSessionSkeleton() {
  if (!els.sessionList) { return; }
  els.sessionList.innerHTML = "";
  for (let index = 0; index < 3; index++) {
    const row = document.createElement("div");
    row.className = "skeleton-row";
    els.sessionList.appendChild(row);
  }
}

// ...but a placeholder that never resolves is worse than an error: it never says the request
// failed and never offers a way out.
function showSessionListError() {
  if (!els.sessionList) { return; }
  els.sessionList.innerHTML = "";
  const box = document.createElement("div");
  box.className = "hint list-error";
  box.setAttribute("role", "alert");
  const text = document.createElement("span");
  text.textContent = t("list.error");
  const retry = document.createElement("button");
  retry.type = "button";
  retry.className = "btn ghost small";
  retry.textContent = t("action.tryAgain");
  retry.addEventListener("click", function () {
    showSessionSkeleton();
    refreshState();
  });
  box.appendChild(text);
  box.appendChild(retry);
  els.sessionList.appendChild(box);
}

restoreSidebar();
restoreFiles();
showSessionSkeleton();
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
