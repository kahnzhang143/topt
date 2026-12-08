// Slash-command metadata, palette widget and client dispatcher.
import { iconMarkup } from "./icons.js";
import { t } from "./i18n.js";
import { getJson, postJson, postSessionChange } from "./api.js";
import { trackComposition, composingNow } from "./composition.js";

let commands = [
  { name: "/help", description: "Show commands and tips" },
  { name: "/new", description: "Start a new session" },
  { name: "/diff", description: "Show session edits and the git diff" },
  { name: "/undo", description: "Restore the last file change, or all with /undo all" },
  { name: "/compact", description: "Compact the conversation context" },
  { name: "/todo", description: "Show the session todo list" },
  { name: "/why", description: "Explain current permission decisions without execution" },
  { name: "/propose", description: "Import a file-change proposal JSON" },
  { name: "/proposals", description: "List local file proposals" },
  { name: "/apply", description: "Apply a reviewed proposal with conflict checks" },
  { name: "/verify", description: "Run native checks or an explicitly approved trusted recipe" },
  { name: "/deliver", description: "Create a local handoff report from recorded results" },
  { name: "/checkpoint", description: "Capture or restore the latest recorded user turn" },
  { name: "/budget", description: "Inspect or set cumulative task bounds" },
  { name: "/preset", description: "Import or export a no-secret team preset" },
  { name: "/compat", description: "Check a PowerShell file for target-version risks" },
  { name: "/index", description: "Build an explicit local text index" },
  { name: "/finddoc", description: "Find cited local text evidence" },
  { name: "/knowledge", description: "Use the native-file-only knowledge agent" },
  { name: "/doctor", description: "Inspect environment offline; online explicitly tests the API" },
  { name: "/context", description: "Show context metadata without exporting file contents" },
  { name: "/status", description: "Show configuration and session status" },
  { name: "/export", description: "Export the session to Markdown" },
  { name: "/init", description: "Create an AGENTS.md template" },
  { name: "/theme", description: "Switch dark or light theme" },
  { name: "/language", description: "Switch UI language (en or zh)" },
  { name: "/clear", description: "Clear the transcript" }
];

const CLIENT_COMMANDS = ["/help", "/new", "/clear", "/theme", "/language", "/settings", "/shortcuts"];
const SERVER_COMMANDS = ["/diff", "/undo", "/compact", "/todo", "/status", "/export", "/init", "/workspace"];

export function setCommands(list) {
  if (Array.isArray(list) && list.length) { commands = list; }
}

export function allCommands() {
  return commands.slice();
}

export function matchCommands(prefix) {
  const needle = String(prefix || "").toLowerCase();
  return commands.filter(function (command) { return command.name.toLowerCase().indexOf(needle) === 0; });
}

export async function loadCommands() {
  try {
    const payload = await getJson("/api/commands");
    if (payload && payload.commands) { setCommands(payload.commands); }
  } catch (err) { /* keep the built-in list */ }
}

// The empty state offers a few of these, so the list has to be readable from outside.
export function getCommands() { return commands; }
/* ---------------- palette ---------------- */

export function createPalette(element) {
  let items = [];
  let size = 0;
  let selected = 0;
  let open = false;
  let pick = null;

  function renderList() {
    element.innerHTML = "";
    if (!items.length) {
      const hint = document.createElement("div");
      hint.className = "palette-empty";
      hint.textContent = pick ? (pick.emptyText || "") : "";
      element.appendChild(hint);
      return;
    }
    items.forEach(function (item, index) {
      const row = document.createElement("button");
      row.type = "button";
      row.className = "palette-item" + (index === selected ? " selected" : "");
      row.setAttribute("role", "option");
      row.innerHTML = '<span class="palette-icon">' + iconMarkup(item.icon || "chevronRight", 15) + "</span>" +
        '<span class="palette-main"><span class="palette-title"></span><span class="palette-sub"></span></span>';
      row.querySelector(".palette-title").textContent = item.title;
      row.querySelector(".palette-sub").textContent = item.subtitle || "";
      row.addEventListener("mousedown", function (event) {
        event.preventDefault();
        if (pick && pick.onPick) { pick.onPick(item); }
      });
      element.appendChild(row);
    });
  }

  return {
    isOpen: function () { return open; },
    show: function (config) {
      items = config.items || [];
      size = items.length;
      selected = 0;
      pick = config;
      open = true;
      element.classList.remove("hidden");
      renderList();
    },
    update: function (nextItems) {
      items = nextItems || [];
      // size must follow the filtered list, otherwise the arrow keys and Enter walk
      // past the end (items[selected] is undefined and onPick gets nothing).
      size = items.length;
      selected = 0;
      renderList();
    },
    close: function () {
      open = false;
      element.classList.add("hidden");
      element.innerHTML = "";
    },
    keydown: function (event) {
      if (!open) { return false; }
      if (event.key === "ArrowDown") {
        event.preventDefault();
        if (size) { selected = (selected + 1) % size; renderList(); }
        return true;
      }
      if (event.key === "ArrowUp") {
        event.preventDefault();
        if (size) { selected = (selected - 1 + size) % size; renderList(); }
        return true;
      }
      if (event.key === "Enter" || event.key === "Tab") {
        if (size) {
          event.preventDefault();
          if (pick && pick.onPick) { pick.onPick(items[selected]); }
          return true;
        }
        return false;
      }
      if (event.key === "Escape") {
        event.preventDefault();
        this.close();
        return true;
      }
      return false;
    }
  };
}

/* ---------------- command bar (Ctrl+K) ---------------- */

// A modal palette with its own filter box: unlike the composer palette it has to search
// things that are not typed into the message box (sessions, settings tabs, commands).
export function createCommandBar(options) {
  const el = options.el;
  const input = options.input;
  const listEl = options.listEl;

  let items = [];
  let visible = [];
  let selected = 0;
  let lastFocus = null;

  function matches(item, needle) {
    if (!needle) { return true; }
    return (item.title + " " + (item.subtitle || "") + " " + (item.keywords || "")).toLowerCase().indexOf(needle) >= 0;
  }

  function rowFor(item, index) {
    const row = document.createElement("button");
    row.type = "button";
    row.className = "cmdbar-item" + (index === selected ? " selected" : "");
    row.setAttribute("role", "option");
    row.setAttribute("aria-selected", index === selected ? "true" : "false");
    // The list is not a tab stop: the input keeps focus (it is the only focusable control in
    // the dialog), and aria-activedescendant points at the highlighted row instead.
    row.tabIndex = -1;
    row.id = "cmdbar-option-" + index;
    row.innerHTML = '<span class="palette-icon">' + iconMarkup(item.icon || "chevronRight", 15) + "</span>" +
      '<span class="palette-main"><span class="palette-title"></span><span class="palette-sub"></span></span>' +
      '<span class="cmdbar-kind"></span>';
    row.querySelector(".palette-title").textContent = item.title;
    row.querySelector(".palette-sub").textContent = item.subtitle || "";
    row.querySelector(".cmdbar-kind").textContent = item.kind || "";
    // mousedown, not click: the input would lose focus and the list would re-render first.
    row.addEventListener("mousedown", function (event) {
      event.preventDefault();
      choose(item);
    });
    return row;
  }

  function render() {
    listEl.innerHTML = "";
    if (!visible.length) {
      const empty = document.createElement("div");
      empty.className = "palette-empty";
      empty.textContent = t("cmd.none");
      listEl.appendChild(empty);
      // Nothing is highlighted, so nothing should be announced as the active row.
      input.removeAttribute("aria-activedescendant");
      return;
    }
    let selectedEl = null;
    visible.forEach(function (item, index) {
      const row = rowFor(item, index);
      if (index === selected) { selectedEl = row; }
      listEl.appendChild(row);
    });
    if (selectedEl) { input.setAttribute("aria-activedescendant", selectedEl.id); }
    // Walking past the visible rows with the arrow keys has to bring the selection back into
    // view: the list scrolls once it is longer than the panel.
    if (selectedEl && selectedEl.scrollIntoView) {
      selectedEl.scrollIntoView({ block: "nearest" });
    }
  }

  function filter(query) {
    const needle = String(query || "").trim().toLowerCase();
    visible = items.filter(function (item) { return matches(item, needle); });
    selected = 0;
    render();
  }

  function choose(item) {
    close();
    if (item && item.run) { item.run(); }
  }

  function open(buildItems) {
    lastFocus = document.activeElement;
    items = (buildItems && buildItems()) || [];
    el.classList.remove("hidden");
    input.value = "";
    filter("");
    input.focus();
  }

  function close() {
    el.classList.add("hidden");
    listEl.innerHTML = "";
    if (lastFocus && lastFocus.focus) { lastFocus.focus(); }
  }

  function isOpen() { return !el.classList.contains("hidden"); }

  input.addEventListener("input", function () { filter(input.value); });
  trackComposition(input);
  input.addEventListener("keydown", function (event) {
    // Enter during an IME composition picks a candidate; it must not run the highlighted row.
    if (composingNow(input, event)) { return; }
    if (event.key === "ArrowDown") {
      event.preventDefault();
      if (visible.length) { selected = (selected + 1) % visible.length; render(); }
    }
    else if (event.key === "ArrowUp") {
      event.preventDefault();
      if (visible.length) { selected = (selected - 1 + visible.length) % visible.length; render(); }
    }
    else if (event.key === "Enter") {
      event.preventDefault();
      if (visible.length) { choose(visible[selected]); }
    }
    else if (event.key === "Tab") {
      // aria-modal="true" promises the rest of the page is inert, so Tab has to stay inside:
      // the input is the only focusable control here, hence the wrap back onto itself.
      event.preventDefault();
      input.focus();
    }
    else if (event.key === "Escape") {
      event.preventDefault();
      close();
    }
  });
  el.addEventListener("click", function (event) {
    if (event.target.closest("[data-close]")) { close(); }
  });

  return { open: open, close: close, isOpen: isOpen };
}

/* ---------------- dispatcher ---------------- */

export function createDispatcher(services) {
  return async function dispatch(line) {
    const trimmed = String(line || "").trim();
    if (!trimmed.startsWith("/")) { return false; }
    const space = trimmed.indexOf(" ");
    const name = (space < 0 ? trimmed : trimmed.slice(0, space)).toLowerCase();
    const args = space < 0 ? "" : trimmed.slice(space + 1).trim();

    switch (name) {
      case "/help":
        services.showNotice(commands.map(function (command) {
          return "- `" + command.name + "` — " + command.description;
        }).join("\n"), "info");
        return true;
      case "/new":
        services.newSession();
        return true;
      case "/clear":
        services.clearView();
        return true;
      case "/settings":
        services.openSettingsTab("general");
        return true;
      case "/shortcuts":
        services.showShortcuts();
        return true;
      case "/theme":
        if (args !== "dark" && args !== "light") {
          services.toast(t("setting.theme") + ": dark | light", "info");
          return true;
        }
        services.applyTheme(args);
        try { await postJson("/api/theme", { theme: args }); } catch (err) { /* best effort */ }
        services.toast(t("setting.theme") + ": " + args, "success");
        return true;
      case "/language": {
        if (args !== "en" && args !== "zh") {
          services.toast(t("setting.language") + ": en | zh", "info");
          return true;
        }
        await postJson("/api/language", { language: args });
        services.setLanguage(args);
        services.toast(t("setting.language") + ": " + args, "success");
        return true;
      }
      case "/why":
      case "/propose":
      case "/proposals":
      case "/apply":
      case "/verify":
      case "/deliver":
      case "/checkpoint":
      case "/budget":
      case "/preset":
      case "/compat":
      case "/index":
      case "/finddoc":
      case "/knowledge":
      case "/doctor":
      case "/context": {
        try {
          const result = await postJson("/api/command", { name: name, args: args });
          services.showNotice(result.markdown || "", result.kind || "info");
        } catch (err) {
          services.toast(err.message || t("toast.requestFailed"), "error");
        }
        return true;
      }
      case "/model":
        if (!args) { services.openSettingsTab("general"); return true; }
        // Absolute change, so a stale-view conflict is repeatable.
        await postSessionChange("/api/model", { model: args }, { retryOnConflict: true });
        services.refreshState();
        services.toast(t("meta.model") + ": " + args, "success");
        return true;
      case "/models": {
        const info = await getJson("/api/settings");
        const models = info.models || [];
        const body = models.length
          ? models.map(function (item) {
              const mark = String(item.display) === String(info.model) ? "*" : " ";
              return "- " + mark + " `" + item.display + "`" + (item.context ? "  ctx=" + item.context : "");
            }).join("\n")
          : "_" + t("meta.none") + "_";
        services.showNotice("### " + t("meta.model") + "\n\n" + body, "info");
        return true;
      }
      case "/mcp": {
        // No arguments opens the settings panel; "restart <name>" goes through the API,
        // which now returns the real outcome instead of a queued acknowledgement.
        if (!args) { services.openSettingsTab("mcp"); return true; }
        if (args.toLowerCase().indexOf("restart") === 0) {
          const target = args.slice(7).trim();
          if (!target) {
            services.openSettingsTab("mcp");
            services.toast(t("mcp.restartUsage"), "info");
            return true;
          }
          try {
            await postJson("/api/mcp/restart", { name: target });
            services.toast(t("mcp.restarted", target), "success");
            services.refreshState();
          } catch (err) {
            services.toast(err.message || t("toast.requestFailed"), "error");
          }
          return true;
        }
        services.openSettingsTab("mcp");
        return true;
      }
      case "/agent":
        if (!args) { services.openSettingsTab("general"); return true; }
        await postSessionChange("/api/agent", { agent: args }, { retryOnConflict: true });
        services.refreshState();
        services.toast(t("meta.agent") + ": " + args, "success");
        return true;
      case "/memory":
      case "/remember":
        services.openSettingsTab("memory");
        return true;
      case "/skills":
      case "/skill":
        services.openSettingsTab("skills");
        return true;
      case "/review":
      case "/commit":
        services.toast(t("cmd.cliOnly", name), "info");
        return true;
      default:
        break;
    }

    if (SERVER_COMMANDS.indexOf(name) >= 0) {
      try {
        const result = await postSessionChange("/api/command", { name: name, args: args });
        services.showNotice(result.markdown || "", result.kind || "info");
        if (name === "/export" && result.path) {
          // The file is written into the workspace; tell the user where.
          services.toast(t("toast.exported", result.path), "success");
        }
        services.refreshState();
      } catch (err) {
        services.toast(err.message || t("toast.requestFailed"), "error");
      }
      return true;
    }

    // Unknown command: keep it in the composer so the user can fix the spelling.
    services.toast(name + " — " + t("commands.empty"), "error");
    return true;
  };
}
