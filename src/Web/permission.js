// Permission cards. The server keeps the tool blocked until the card is answered, so
// a turn can never run a tool without the user seeing it first (the auto-approve
// behaviour is still available; see ui.webPermissionPrompt).
import { postJson } from "./api.js";
import { t } from "./i18n.js";
import { toolIconMarkup } from "./icons.js";

export function createPermissionCard(spec, hooks) {
  const events = hooks || {};
  // The network call is injectable so the resolve/answer interaction can be tested with a deferred
  // fake instead of only asserted from the source: a failure arriving after the card was resolved must
  // not re-enable its buttons (R21).
  const post = events.postJson || postJson;
  const id = String(spec.id || "");
  const tool = String(spec.tool || "");
  const canEdit = tool === "bash";
  let locked = false;
  let resolved = false;

  const el = document.createElement("div");
  el.className = "question-card permission-card";
  if (id) { el.setAttribute("data-id", id); }

  const head = document.createElement("div");
  head.className = "question-head";
  const icon = document.createElement("span");
  icon.className = "question-icon";
  icon.innerHTML = toolIconMarkup(tool || "question", 15);
  const title = document.createElement("span");
  title.className = "question-title";
  title.textContent = t("permission.title");
  const chip = document.createElement("span");
  chip.className = "chip";
  chip.textContent = tool || t("permission.tool");
  head.appendChild(icon);
  head.appendChild(title);
  head.appendChild(chip);
  el.appendChild(head);

  const body = document.createElement("div");
  body.className = "question-body";
  el.appendChild(body);

  const item = document.createElement("div");
  item.className = "question-item";
  const meta = document.createElement("div");
  meta.className = "question-meta";
  const actionChip = document.createElement("span");
  actionChip.className = "chip";
  actionChip.textContent = t("permission.action") + ": " + String(spec.action || "");
  meta.appendChild(actionChip);
  if (spec.resource) {
    const resourceChip = document.createElement("span");
    resourceChip.className = "chip";
    resourceChip.textContent = t("permission.resource") + ": " + String(spec.resource);
    meta.appendChild(resourceChip);
  }
  if (spec.sensitive) {
    const sensitiveChip = document.createElement("span");
    sensitiveChip.className = "chip";
    sensitiveChip.textContent = t("permission.sensitive");
    meta.appendChild(sensitiveChip);
  }
  item.appendChild(meta);

  const preview = Array.isArray(spec.preview) ? spec.preview : [];
  if (preview.length) {
    const text = document.createElement("div");
    text.className = "question-text permission-preview";
    preview.forEach(function (line, index) {
      if (index) { text.appendChild(document.createElement("br")); }
      text.appendChild(document.createTextNode(String(line)));
    });
    item.appendChild(text);
  }
  body.appendChild(item);

  let input = null;
  if (canEdit) {
    input = document.createElement("input");
    input.className = "input question-input";
    input.type = "text";
    input.placeholder = t("permission.commandHint");
    input.value = String((spec.arguments && spec.arguments.command) || "");
    body.appendChild(input);
  }

  const actions = document.createElement("div");
  actions.className = "question-actions";
  const buttons = [];

  function addButton(label, decision, extraClass) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "mini-btn" + (extraClass ? " " + extraClass : "");
    button.textContent = label;
    button.addEventListener("click", function () { submit(decision); });
    actions.appendChild(button);
    buttons.push(button);
    return button;
  }

  function setEnabled(enabled) {
    buttons.forEach(function (button) { button.disabled = !enabled; });
    if (input) { input.disabled = !enabled; }
  }

  function submit(decision) {
    if (locked) { return; }
    locked = true;
    setEnabled(false);
    const payload = { id: id, decision: decision };
    if (canEdit && input && input.value.trim()) { payload.command = input.value.trim(); }
    post("/api/permission", payload).catch(function (err) {
      // A card that was already resolved (timeout, cancel, another tab) stays resolved: re-enabling
      // its buttons would offer to submit an answer for a question the server no longer has, and the
      // displayed state would disagree with it (R21).
      if (resolved) { return; }
      locked = false;
      setEnabled(true);
      if (events.onError) { events.onError(err); }
    });
  }

  addButton(t("permission.allow"), "allow");
  addButton(t("permission.always"), "always");
  addButton(t("permission.deny"), "deny", "danger");
  body.appendChild(actions);

  function resolve(info) {
    // Idempotent: a late permission_done (turn cancelled right after the user
    // answered) must not stack a second note on an already resolved card.
    if (resolved) { return; }
    resolved = true;
    locked = true;
    setEnabled(false);
    const note = document.createElement("div");
    note.className = "question-note";
    const settings = info || {};
    if (settings.cancelled || settings.allowed === false) {
      // A cancelled turn denies the tool just like a refusal does.
      note.textContent = settings.timedOut ? t("permission.timedOut") : t("permission.denied");
      el.classList.add("skipped");
    }
    else {
      note.textContent = settings.always ? t("permission.grantedAlways") : t("permission.granted");
      el.classList.add("resolved");
    }
    body.appendChild(note);
  }

  return { id: id, el: el, resolve: resolve, isPending: function () { return !resolved && !locked; } };
}
