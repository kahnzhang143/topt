// Workspace file panel: browse folders, see name/type/size/modified, double-click to open.
import { iconMarkup } from "./icons.js";
import { t } from "./i18n.js";
import { getJson, postJson } from "./api.js";

export function formatBytes(size) {
  const n = Number(size) || 0;
  if (n < 1024) { return n + " B"; }
  const units = ["KB", "MB", "GB", "TB"];
  let value = n / 1024;
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) { value /= 1024; unit++; }
  return (value >= 10 ? Math.round(value) : value.toFixed(1)) + " " + units[unit];
}

function two(n) { return (n < 10 ? "0" : "") + n; }

export function formatDate(iso) {
  if (!iso) { return ""; }
  const d = new Date(iso);
  if (isNaN(d.getTime())) { return ""; }
  return d.getFullYear() + "-" + two(d.getMonth() + 1) + "-" + two(d.getDate()) +
    " " + two(d.getHours()) + ":" + two(d.getMinutes());
}

export function createFilesPanel(options) {
  const listEl = options.listEl;
  const crumbsEl = options.crumbsEl;
  const toast = options.toast || function () {};
  let dir = "";
  let token = 0;

  function renderCrumbs(path) {
    if (!crumbsEl) { return; }
    crumbsEl.innerHTML = "";
    const root = document.createElement("button");
    root.type = "button";
    root.textContent = t("files.root");
    root.addEventListener("click", function () { load(""); });
    crumbsEl.appendChild(root);
    if (!path) { return; }
    const parts = path.split("/");
    let acc = "";
    parts.forEach(function (part) {
      acc = acc ? acc + "/" + part : part;
      const sep = document.createElement("span");
      sep.className = "sep";
      sep.textContent = "/";
      crumbsEl.appendChild(sep);
      const btn = document.createElement("button");
      btn.type = "button";
      btn.textContent = part;
      const target = acc;
      btn.addEventListener("click", function () { load(target); });
      crumbsEl.appendChild(btn);
    });
  }

  function openFile(item, rowEl) {
    rowEl.disabled = true;
    postJson("/api/files/open", { path: item.path }).then(function () {
      toast(t("files.opened", item.name), "success");
    }).catch(function (err) {
      toast((err && err.message) || t("toast.requestFailed"), "error");
    }).then(function () {
      rowEl.disabled = false;
    });
  }

  function renderRow(item) {
    const row = document.createElement("button");
    row.type = "button";
    row.className = "file-row";
    row.setAttribute("role", "listitem");
    row.innerHTML = '<span class="file-icon">' + iconMarkup(item.dir ? "folder" : "file", 15) + "</span>" +
      '<span class="file-name"></span><span class="file-type"></span><span class="file-sub"></span>';
    const nameEl = row.querySelector(".file-name");
    nameEl.textContent = item.name;
    nameEl.title = item.path;
    row.querySelector(".file-type").textContent = item.dir ? t("files.folder") : (item.ext || t("files.file"));
    const sub = (item.dir ? "" : formatBytes(item.size) + "  ·  ") + formatDate(item.mtime);
    row.querySelector(".file-sub").textContent = sub;
    if (item.dir) {
      row.addEventListener("click", function () { load(item.path); });
    }
    else {
      row.title = t("files.openHint");
      // Double-click opens with the system default program; Enter does the same for a keyboard.
      row.addEventListener("dblclick", function () { openFile(item, row); });
      row.addEventListener("keydown", function (event) {
        if (event.key === "Enter") { event.preventDefault(); openFile(item, row); }
      });
    }
    return row;
  }

  function showEmpty(text) {
    listEl.innerHTML = "";
    const hint = document.createElement("div");
    hint.className = "files-note";
    hint.textContent = text;
    listEl.appendChild(hint);
  }

  function render(data) {
    dir = data.path || "";
    renderCrumbs(dir);
    listEl.innerHTML = "";
    const items = data.items || [];
    if (!items.length) { showEmpty(t("files.empty")); return; }
    items.forEach(function (item) { listEl.appendChild(renderRow(item)); });
    if (data.truncated) {
      const note = document.createElement("div");
      note.className = "files-note";
      note.textContent = t("files.truncated");
      listEl.appendChild(note);
    }
  }

  function load(nextDir) {
    const target = nextDir === undefined ? dir : nextDir;
    const mine = ++token;
    const url = "/api/files/list?dir=" + encodeURIComponent(target || "");
    getJson(url).then(function (data) {
      if (mine !== token) { return; }
      render(data);
    }).catch(function () {
      if (mine !== token) { return; }
      showEmpty(t("files.error"));
    });
  }

  return {
    load: load,
    reload: function () { load(dir); },
    getDir: function () { return dir; }
  };
}
