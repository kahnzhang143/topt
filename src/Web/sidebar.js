// Session list: search, switch, inline rename and delete.
import { iconMarkup } from "./icons.js";
import { t } from "./i18n.js";
import { trackComposition, composingNow } from "./composition.js";

function relativeTime(iso) {
  if (!iso) { return ""; }
  const then = new Date(iso).getTime();
  if (isNaN(then)) { return ""; }
  const diff = Date.now() - then;
  const minute = 60000;
  if (diff < minute) { return "now"; }
  if (diff < 60 * minute) { return Math.floor(diff / minute) + "m"; }
  if (diff < 24 * 60 * minute) { return Math.floor(diff / (60 * minute)) + "h"; }
  if (diff < 7 * 24 * 60 * minute) { return Math.floor(diff / (24 * 60 * minute)) + "d"; }
  const date = new Date(then);
  return (date.getMonth() + 1) + "/" + date.getDate();
}

export function createSidebar(options) {
  const listEl = options.listEl;
  const countEl = options.countEl;
  let items = [];
  let activeId = null;
  let query = "";

  function filtered() {
    if (!query) { return items; }
    const needle = query.toLowerCase();
    return items.filter(function (item) {
      return ((item.title || "") + " " + item.id).toLowerCase().indexOf(needle) >= 0;
    });
  }

  function beginRename(item, titleEl) {
    const input = document.createElement("input");
    input.className = "input rename-input";
    input.value = item.title || "";
    titleEl.replaceWith(input);
    input.focus();
    input.select();
    let settled = false;
    function commit(save) {
      if (settled) { return; }
      settled = true;
      const value = input.value.trim();
      if (save && value && value !== item.title) { options.onRename(item.id, value); }
      else { input.replaceWith(titleEl); }
    }
    input.addEventListener("blur", function () { commit(true); });
    // A title is exactly the kind of field that is typed with an IME: without this guard the
    // committing Enter would save the old title, and Escape (used to cancel a candidate) would
    // drop the rename.
    trackComposition(input);
    input.addEventListener("keydown", function (event) {
      if (composingNow(input, event)) { return; }
      if (event.key === "Enter") { event.preventDefault(); commit(true); }
      else if (event.key === "Escape") { event.preventDefault(); commit(false); }
    });
  }

  function confirmDelete(item, button) {
    if (button.dataset.armed === "1") { options.onDelete(item.id); return; }
    button.dataset.armed = "1";
    button.classList.add("danger");
    button.title = t("action.confirm");
    setTimeout(function () {
      button.dataset.armed = "";
      button.classList.remove("danger");
      button.title = t("session.delete");
    }, 3000);
  }

  // Roving focus in the session list: the rows already are buttons, so the arrow keys should
  // move between them like a listbox instead of tabbing through every session.
  listEl.addEventListener("keydown", function (event) {
    const keys = ["ArrowDown", "ArrowUp", "Home", "End"];
    if (keys.indexOf(event.key) < 0) { return; }
    const buttons = Array.prototype.slice.call(listEl.querySelectorAll(".session-open"));
    if (!buttons.length) { return; }
    const at = buttons.indexOf(document.activeElement);
    let next = at;
    if (event.key === "ArrowDown") { next = at < 0 ? 0 : Math.min(buttons.length - 1, at + 1); }
    else if (event.key === "ArrowUp") { next = at < 0 ? buttons.length - 1 : Math.max(0, at - 1); }
    else if (event.key === "Home") { next = 0; }
    else { next = buttons.length - 1; }
    event.preventDefault();
    buttons[next].focus();
  });

  function render() {
    listEl.innerHTML = "";
    const visible = filtered();
    if (countEl) { countEl.textContent = items.length ? String(visible.length) : ""; }

    if (!visible.length) {
      const hint = document.createElement("div");
      hint.className = "hint";
      hint.textContent = items.length ? t("session.noMatch") : t("session.empty");
      listEl.appendChild(hint);
      return;
    }

    visible.forEach(function (item) {
      const row = document.createElement("div");
      row.className = "session-item" + (item.id === activeId ? " active" : "");
      row.setAttribute("role", "listitem");

      const open = document.createElement("button");
      open.className = "session-open";
      open.type = "button";
      const title = document.createElement("span");
      title.className = "session-title-text";
      title.textContent = item.title || item.id;
      const meta = document.createElement("span");
      meta.className = "session-meta";
      meta.textContent = relativeTime(item.updatedAt);
      open.appendChild(title);
      open.appendChild(meta);
      open.addEventListener("click", function () { options.onOpen(item.id); });

      const actions = document.createElement("div");
      actions.className = "session-actions";
      const rename = document.createElement("button");
      rename.className = "mini-btn";
      rename.type = "button";
      rename.title = t("session.rename");
      rename.innerHTML = iconMarkup("edit", 13);
      rename.addEventListener("click", function (event) {
        event.stopPropagation();
        beginRename(item, title);
      });
      const del = document.createElement("button");
      del.className = "mini-btn";
      del.type = "button";
      del.title = t("session.delete");
      del.innerHTML = iconMarkup("trash", 13);
      del.addEventListener("click", function (event) {
        event.stopPropagation();
        confirmDelete(item, del);
      });
      actions.appendChild(rename);
      actions.appendChild(del);

      row.appendChild(open);
      row.appendChild(actions);
      listEl.appendChild(row);
    });
  }

  function extract(state) {
    // /api/state already carries the session list; /api/sessions matches the same shape.
    return (state && state.sessions) ? state.sessions : (state && state.items) ? state.items : [];
  }

  return {
    setData: function (state) {
      items = extract(state) || [];
      activeId = state && state.session ? state.session.id : null;
      render();
    },
    setActive: function (id) {
      activeId = id;
      render();
    },
    setQuery: function (value) {
      query = String(value || "");
      render();
    },
    setItems: function (next) {
      items = next || [];
      render();
    }
  };
}
