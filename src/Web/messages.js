// Transcript rendering: turns, streamed text, reasoning, tool cards and usage.
import { renderMarkdown, renderMarkdownIncremental, escapeHtml } from "./markdown.js";
import { iconMarkup, toolIconMarkup } from "./icons.js";
import { t } from "./i18n.js";
import { copyText } from "./api.js";
import { createQuestionCard } from "./question.js";
import { createPermissionCard } from "./permission.js";

function formatTokens(value) {
  const n = Number(value) || 0;
  if (n < 1000) { return String(n); }
  if (n < 1000000) { return (n / 1000).toFixed(n < 10000 ? 1 : 0) + "k"; }
  return (n / 1000000).toFixed(1) + "M";
}

function formatMs(ms) {
  const value = Number(ms) || 0;
  if (value < 1000) { return Math.round(value) + " ms"; }
  return (value / 1000).toFixed(1) + " s";
}

// Cache hit rate of one response. Providers disagree on what "input" means: OpenAI-compatible
// ones count the cached prefix *inside* the prompt tokens, while Anthropic reports the uncached
// input separately from the cache read/write. The server resolves that and sends promptTokens;
// the input+cacheRead fallback only keeps sessions written before that field working.
export function cacheHitPercent(usage) {
  if (!usage) { return null; }
  const read = Number(usage.cacheRead || 0);
  if (!(read > 0)) { return null; }
  const prompt = Number(usage.promptTokens || 0);
  const total = prompt > 0 ? prompt : Number(usage.input || 0) + read;
  if (!(total > 0)) { return null; }
  return Math.min(100, Math.round((read / total) * 100));
}

export function formatDuration(seconds) {
  const value = Number(seconds) || 0;
  if (value <= 0) { return ""; }
  if (value < 60) { return value.toFixed(1) + "s"; }
  const minutes = Math.floor(value / 60);
  return minutes + "m" + Math.round(value - minutes * 60) + "s";
}

// Whether each run of tool calls should be open once the turn is over. Three calls is where the
// collapsed header starts taking less room than the cards it hides, so a shorter run is left
// alone. A run that contains a failure always stays open: a failure the reader has to expand a
// group to discover is a failure they will miss.
export function runCollapseDecisions(runs, expandDetails) {
  return (runs || []).filter(Boolean).map(function (run) {
    return Boolean(expandDetails) || Number(run.failed || 0) > 0 || Number(run.count || 0) < 3;
  });
}

// The page "show earlier turns" loads: the turns immediately before the first one rendered.
// Pure so the window arithmetic is testable without a DOM, and so the base index can never go
// negative (which would index undefined and render an empty turn).
export function earlierWindow(baseIndex, pageSize) {
  const base = Number(baseIndex) || 0;
  const size = Number(pageSize) || 0;
  const start = Math.max(0, base - size);
  return { start: start, count: base - start };
}

// Where the reader has to be after `count` turns were inserted *above* them: the content moved
// down by the height that was added, so the offset moves with it. The old code skipped this
// whenever the reader happened to be at the very top, which left the view showing the turns it
// had just scrolled past.
export function scrollAfterPrepend(previousTop, previousHeight, nextHeight) {
  return Number(previousTop) + (Number(nextHeight) - Number(previousHeight));
}

function parseArgs(raw) {
  if (raw === null || raw === undefined || raw === "") { return null; }
  if (typeof raw === "object") { return raw; }
  try { return JSON.parse(raw); } catch (err) { return null; }
}

function diffLine(kind, text) {
  return { kind: kind, text: text };
}

function buildDiffLines(name, args) {
  const lines = [];
  if (!args) { return lines; }
  if (name === "write" && typeof args.content === "string") {
    const body = args.content.replace(/\n$/, "").split("\n");
    lines.push(diffLine("meta", "@@ " + (args.path || "file") + " @@"));
    body.forEach(function (text) { lines.push(diffLine("add", "+" + text)); });
    return lines;
  }
  if (name === "edit" && (args.oldString || args.newString)) {
    lines.push(diffLine("meta", "@@ " + (args.path || "file") + " @@"));
    String(args.oldString || "").replace(/\n$/, "").split("\n").forEach(function (text) { lines.push(diffLine("del", "-" + text)); });
    String(args.newString || "").replace(/\n$/, "").split("\n").forEach(function (text) { lines.push(diffLine("add", "+" + text)); });
    return lines;
  }
  if (name === "patch" && Array.isArray(args.edits)) {
    args.edits.forEach(function (edit) {
      if (!edit) { return; }
      lines.push(diffLine("meta", "@@ " + (edit.path || "file") + " @@"));
      String(edit.oldString || "").replace(/\n$/, "").split("\n").forEach(function (text) { lines.push(diffLine("del", "-" + text)); });
      String(edit.newString || "").replace(/\n$/, "").split("\n").forEach(function (text) { lines.push(diffLine("add", "+" + text)); });
    });
    return lines;
  }
  return lines;
}

function toolSummary(name, args) {
  if (!args) { return ""; }
  switch (name) {
    case "bash":
    case "shell":
    case "terminal":
    case "git":
      return args.command || args.cmd || "";
    case "grep":
      return [args.pattern, args.path].filter(Boolean).join("  ");
    case "glob":
      return [args.pattern, args.path].filter(Boolean).join("  ");
    case "websearch":
      return args.query || "";
    case "webfetch":
      return args.url || "";
    case "todo":
    case "todowrite":
    case "todoread":
      return args.action || args.id || "";
    default:
      return args.path || args.file || args.query || "";
  }
}

function diffHtml(lines) {
  const parts = ['<div class="diff">'];
  lines.forEach(function (line) {
    const cls = line.kind === "add" ? "d-add" : line.kind === "del" ? "d-del" : line.kind === "meta" ? "d-meta" : "d-ctx";
    parts.push('<div class="d-line ' + cls + '"><span class="d-sign"></span><span class="d-text">' + escapeHtml(line.text) + "</span></div>");
  });
  parts.push("</div>");
  return parts.join("");
}

// Pair each run of removed lines with the added ones next to it, which is what you want when
// a small edit is buried in a long file. Meta lines span the full width.
export function diffSplitRows(lines) {
  const rows = [];
  let dels = [];
  let adds = [];
  const flush = function () {
    const count = Math.max(dels.length, adds.length);
    for (let index = 0; index < count; index++) {
      rows.push({ left: dels[index] || null, right: adds[index] || null });
    }
    dels = [];
    adds = [];
  };
  lines.forEach(function (line) {
    if (line.kind === "del") { dels.push(line); return; }
    if (line.kind === "add") { adds.push(line); return; }
    flush();
    rows.push({ meta: line });
  });
  flush();
  return rows;
}

export function diffSplitHtml(lines) {
  const parts = ['<div class="diff split">'];
  diffSplitRows(lines).forEach(function (row) {
    if (row.meta) {
      parts.push('<div class="d-line d-meta"><span class="d-text">' + escapeHtml(row.meta.text) + "</span></div>");
      return;
    }
    // The +/- already says which side a line is on, so it is not repeated inside the cell.
    const cell = function (line, cls) {
      const text = line ? String(line.text).replace(/^[+-]/, "") : "";
      return '<span class="d-cell ' + cls + (line ? "" : " d-blank") + '"><span class="d-text">' + escapeHtml(text) + "</span></span>";
    };
    parts.push('<div class="d-line d-pair">' + cell(row.left, "d-del") + cell(row.right, "d-add") + "</div>");
  });
  parts.push("</div>");
  return parts.join("");
}

// Which pending card a tool_result finishes. A pure function of the pending ids and names, so the rule
// can be tested without a DOM, and exported for exactly that. An explicit id that matches nothing
// returns -1 instead of falling through to a different card (R12): a duplicate or a late event for one
// tool would otherwise close another, and every later event would be matched to the wrong card. The
// name/FIFO fallback only applies when the protocol sent no id at all.
export function pendingMatchIndex(entries, id, name) {
  const list = entries || [];
  if (id) {
    for (let i = 0; i < list.length; i++) {
      if (list[i] && list[i].id === id) { return i; }
    }
    return -1;
  }
  for (let i = 0; i < list.length; i++) {
    if (!name || (list[i] && list[i].name === name)) { return i; }
  }
  return list.length ? 0 : -1;
}

export function createTranscript(options) {
  const container = options.container;
  const onRetry = options.onRetry || function () {};
  const onEdit = options.onEdit || function () {};
  let cardTicker = null;
  let emptyEl = document.getElementById("empty");
  let current = null;
  let lastUsage = null;
  let expandDetails = false;
  // Long sessions are rendered a page at a time: a few hundred turns built in one go make
  // the view (and every scroll) heavy, and nothing above the fold is visible anyway.
  const PAGE_SIZE = 20;
  let pageSize = PAGE_SIZE;
  let historyTurns = [];
  let historyUsage = null;
  let historyMeta = {};
  // Absolute index of the first rendered turn, so a turn element can still say which turn it
  // is when only a window of the history is in the DOM (retry/edit rewind by that index).
  let renderedBaseIndex = 0;
  // Set while older turns are being prepended: the scroll position is restored by hand at the
  // end of that, and the per-turn autoScroll would fight it (and jump to the bottom).
  let batchRendering = false;

  function nearBottom() {
    if (!container) { return true; }
    return container.scrollHeight - container.scrollTop - container.clientHeight < 200;
  }

  function scrollToBottom(smooth) {
    if (!container) { return; }
    // Only the explicit "back to bottom" is smooth: during streaming an animated scroll
    // cannot keep up and would leave the view trailing the text.
    if (smooth && container.scrollTo) {
      container.scrollTo({ top: container.scrollHeight, behavior: "smooth" });
      return;
    }
    container.scrollTop = container.scrollHeight;
  }

  // The caret marks the block the provider is still writing into; it is dropped as soon as
  // the block is finished (a tool call, a reasoning block or the end of the turn).
  function endStreamingText(block) {
    if (block && block.el) { block.el.classList.remove("streaming"); }
  }

  function autoScroll(force) {
    if (batchRendering) { return; }
    if (force || nearBottom()) { scrollToBottom(); }
  }

  function clearEmpty() {
    if (emptyEl && emptyEl.parentNode) { emptyEl.parentNode.removeChild(emptyEl); }
    emptyEl = null;
  }

  function clear() {
    container.innerHTML = "";
    historyTurns = [];
    historyUsage = null;
    renderedBaseIndex = 0;
    current = null;
    container.appendChild(emptyClone());
  }

  function emptyClone() {
    const node = document.createElement("div");
    node.className = "empty";
    node.id = "empty";
    node.innerHTML = '<div class="empty-logo">topt</div><p>' + escapeHtml(t("empty.title")) + "</p>" +
      '<ul class="empty-hints"><li><code>/</code> ' + escapeHtml(t("empty.slash")) + "</li>" +
      "<li><code>@</code> " + escapeHtml(t("empty.file")) + "</li>" +
      "<li><code>Shift+Enter</code> " + escapeHtml(t("empty.newline")) + "</li></ul>";
    // Recent sessions / commands come from the host (it owns the state and the composer),
    // so the placeholder stays a pure shell here.
    if (options.emptyExtra) {
      try { options.emptyExtra(node); } catch (err) { /* a decoration must never break the view */ }
    }
    emptyEl = node;
    return node;
  }

  function actionButton(iconName, label, handler) {
    const button = document.createElement("button");
    button.className = "mini-btn";
    button.type = "button";
    button.title = label;
    button.setAttribute("aria-label", label);
    button.innerHTML = iconMarkup(iconName, 14);
    button.addEventListener("click", function (event) {
      event.stopPropagation();
      handler(button);
    });
    return button;
  }

  function copyButton(getText) {
    return actionButton("copy", t("action.copy"), function (button) {
      copyText(getText()).then(function (ok) {
        if (!ok) { return; }
        button.classList.add("done");
        button.innerHTML = iconMarkup("check", 14);
        setTimeout(function () {
          button.classList.remove("done");
          button.innerHTML = iconMarkup("copy", 14);
        }, 1200);
      });
    });
  }

  function beginTurn(userText, imageCount, absoluteIndex) {
    clearEmpty();
    const turn = document.createElement("article");
    turn.className = "turn";
    // Absolute index: retry/edit rewind by turn number, and when only a window of a long
    // history is rendered the DOM position is not that number. Prepending a page has to pass
    // the index in, because at that moment the DOM already holds the turns *after* it.
    const index = (absoluteIndex === undefined || absoluteIndex === null)
      ? renderedBaseIndex + container.querySelectorAll(".turn:not(.notice-turn)").length
      : absoluteIndex;
    turn.dataset.turnIndex = String(index);

    const userRow = document.createElement("div");
    userRow.className = "user-row";
    const userAvatar = document.createElement("div");
    userAvatar.className = "avatar user";
    userAvatar.innerHTML = iconMarkup("user", 15);
    const userBody = document.createElement("div");
    userBody.className = "user-body";
    const userMd = document.createElement("div");
    userMd.className = "md";
    userMd.innerHTML = renderMarkdown(userText);
    const userActions = document.createElement("div");
    userActions.className = "msg-actions";
    userActions.appendChild(copyButton(function () { return userText; }));
    userActions.appendChild(actionButton("edit", t("action.editResend"), function () { onEdit(userText, turn); }));
    userBody.appendChild(userMd);
    if (imageCount) {
      const badge = document.createElement("div");
      badge.className = "attach-badge";
      badge.innerHTML = iconMarkup("image", 13) + "<span>" + imageCount + "</span>";
      userBody.appendChild(badge);
    }
    userBody.appendChild(userActions);
    userRow.appendChild(userAvatar);
    userRow.appendChild(userBody);
    turn.appendChild(userRow);

    const assistantRow = document.createElement("div");
    assistantRow.className = "assistant-row";
    const botAvatar = document.createElement("div");
    botAvatar.className = "avatar bot";
    botAvatar.innerHTML = iconMarkup("bot", 15);
    const assistantBody = document.createElement("div");
    assistantBody.className = "assistant-body";
    // The foot and the per-message actions share one row. Appending the actions straight to
    // the body left a lone copy button floating under every finished turn.
    const meta = document.createElement("div");
    meta.className = "turn-meta";
    const foot = document.createElement("div");
    foot.className = "turn-foot hidden";
    meta.appendChild(foot);
    assistantBody.appendChild(meta);
    assistantRow.appendChild(botAvatar);
    assistantRow.appendChild(assistantBody);
    turn.appendChild(assistantRow);

    container.appendChild(turn);
    autoScroll(true);

    current = { el: turn, body: assistantBody, meta: meta, foot: foot, textBlock: null, reason: null, toolRun: null, allToolRuns: [], lastToolCard: null, pending: [], questions: [], permissions: [], usage: null };
    return current;
  }

  function ensureTurn() {
    if (!current) { beginTurn("", 0); }
    return current;
  }

  function startTextBlock() {
    const turn = ensureTurn();
    turn.reason = null;
    // A paragraph ends the tool run: the next call starts a fresh group.
    turn.toolRun = null;
    turn.lastToolCard = null;
    const block = document.createElement("div");
    block.className = "block text";
    const md = document.createElement("div");
    md.className = "md";
    const head = document.createElement("div");
    head.className = "md-head";
    const tail = document.createElement("div");
    tail.className = "md-tail";
    md.classList.add("streaming");
    md.appendChild(head);
    md.appendChild(tail);
    block.appendChild(md);
    turn.body.insertBefore(block, turn.meta);
    turn.textBlock = { el: md, headEl: head, tailEl: tail, head: { headHtml: "", headLength: 0 }, text: "", queued: false };
    return turn.textBlock;
  }

  function applyTextBlock(block) {
    const previous = block.head;
    const result = renderMarkdownIncremental(previous, block.text);
    if (result.headHtml && result.headHtml !== previous.headHtml) {
      // The head only ever grows, so append just the new part instead of rebuilding
      // the whole subtree: a full innerHTML write on every frame would break text
      // selection and reset the copy buttons of the already rendered code blocks.
      if (previous.headHtml && result.headHtml.startsWith(previous.headHtml)) {
        block.headEl.insertAdjacentHTML("beforeend", result.headHtml.slice(previous.headHtml.length));
      }
      else {
        block.headEl.innerHTML = result.headHtml;
      }
    }
    block.head = { headHtml: result.headHtml, headLength: result.headLength };
    block.tailEl.innerHTML = result.tailHtml;
  }

  function scheduleTextRender(block) {
    if (block.queued) { return; }
    block.queued = true;
    requestAnimationFrame(function () {
      block.queued = false;
      applyTextBlock(block);
      autoScroll();
    });
  }

  function appendText(chunk) {
    const turn = ensureTurn();
    if (!turn.textBlock) { startTextBlock(); }
    turn.textBlock.text += chunk;
    scheduleTextRender(turn.textBlock);
  }

  function appendReasoning(chunk) {
    const turn = ensureTurn();
    turn.toolRun = null;
    turn.lastToolCard = null;
    endStreamingText(turn.textBlock);
    turn.textBlock = null;
    if (!turn.reason) {
      const details = document.createElement("details");
      details.className = "reasoning";
      details.open = expandDetails;
      const summary = document.createElement("summary");
      summary.innerHTML = iconMarkup("brain", 14) + "<span>" + escapeHtml(t("reasoning.title")) + "</span>";
      const pre = document.createElement("pre");
      details.appendChild(summary);
      details.appendChild(pre);
      turn.body.insertBefore(details, turn.meta);
      turn.reason = { el: details, pre: pre, text: "" };
    }
    turn.reason.text += chunk;
    turn.reason.pre.textContent = turn.reason.text;
    autoScroll();
  }

  function buildToolCard(name, argsRaw) {
    const args = parseArgs(argsRaw);
    const details = document.createElement("details");
    details.className = "tool running";
    details.open = expandDetails;

    const summary = document.createElement("summary");
    const icon = document.createElement("span");
    icon.className = "tool-icon";
    icon.innerHTML = toolIconMarkup(name, 15);
    const label = document.createElement("span");
    label.className = "tool-name";
    label.textContent = name || "tool";
    const argsEl = document.createElement("span");
    argsEl.className = "tool-args";
    argsEl.textContent = toolSummary(name, args) || String(argsRaw || "").replace(/\s+/g, " ").slice(0, 120);
    const status = document.createElement("span");
    status.className = "tool-status";
    status.innerHTML = '<span class="spinner tiny"></span>';

    summary.appendChild(icon);
    summary.appendChild(label);
    summary.appendChild(argsEl);
    summary.appendChild(status);
    details.appendChild(summary);

    const body = document.createElement("div");
    body.className = "tool-body";
    details.appendChild(body);

    return { el: details, summary: summary, argsEl: argsEl, status: status, body: body, args: args, name: name, startedAt: Date.now() };
  }

  function addTool(name, argsRaw, id) {
    const turn = ensureTurn();
    endStreamingText(turn.textBlock);
    turn.textBlock = null;
    const card = buildToolCard(name, argsRaw);
    if (id) { card.el.setAttribute("data-id", id); }
    card.el.dataset.startedAt = String(card.startedAt);

    // The first call stays standalone; the second consecutive one starts a run and adopts the
    // first card, so a long burst of tool calls reads as one collapsible row instead of
    // burying the answer. A text or reasoning block ends the run (the callers reset it).
    const previous = turn.lastToolCard;
    if (!turn.toolRun && previous && previous.el.parentNode === turn.body) {
      turn.toolRun = newToolRun(turn);
      turn.toolRun.body.appendChild(previous.el);
      turn.toolRun.count = 1;
      // The adopted card already belongs to the run, and it may already be finished: without
      // this the failure it carries is invisible to the run's own counter, and the folded group
      // hides a failed call behind a header that says nothing went wrong.
      previous.run = turn.toolRun;
      if (previous.ok === false) { turn.toolRun.failed += 1; }
      updateToolRun(turn.toolRun);
    }
    if (turn.toolRun) {
      turn.toolRun.body.appendChild(card.el);
      turn.toolRun.count += 1;
      card.run = turn.toolRun;
      updateToolRun(turn.toolRun);
    }
    else {
      turn.body.insertBefore(card.el, turn.meta);
    }
    turn.lastToolCard = card;
    turn.pending.push(card);
    ensureCardTicker();
    autoScroll();
    return card;
  }

  function updateToolRun(run) {
    if (!run) { return; }
    run.text.textContent = t("tool.groupCount", run.count);
    run.el.classList.toggle("has-failure", run.failed > 0);
  }

  function newToolRun(turn) {
    const el = document.createElement("details");
    el.className = "tool-group";
    el.open = true;
    const summary = document.createElement("summary");
    const icon = document.createElement("span");
    icon.className = "tool-group-icon";
    icon.innerHTML = iconMarkup("wrench", 13);
    const text = document.createElement("span");
    text.className = "tool-group-text";
    const chevron = document.createElement("span");
    chevron.className = "tool-group-chevron";
    chevron.textContent = "›";
    summary.appendChild(icon);
    summary.appendChild(text);
    summary.appendChild(chevron);
    const body = document.createElement("div");
    body.className = "tool-group-body";
    el.appendChild(summary);
    el.appendChild(body);
    turn.body.insertBefore(el, turn.meta);
    const run = { el: el, body: body, text: text, count: 0, failed: 0 };
    turn.allToolRuns.push(run);
    updateToolRun(run);
    return run;
  }

  // A running tool card keeps counting, so a slow command never looks frozen.
  function tickRunningCards() {
    const running = container.querySelectorAll(".tool.running[data-started-at]");
    if (!running.length) {
      if (cardTicker) { clearInterval(cardTicker); cardTicker = null; }
      return;
    }
    running.forEach(function (el) {
      const started = Number(el.getAttribute("data-started-at")) || 0;
      const status = el.querySelector(".tool-status");
      if (!started || !status) { return; }
      status.innerHTML = '<span class="spinner tiny"></span>' + escapeHtml(formatMs(Date.now() - started));
    });
  }

  function ensureCardTicker() {
    if (cardTicker) { return; }
    cardTicker = setInterval(tickRunningCards, 1000);
  }

  function addQuestion(spec) {
    const turn = ensureTurn();
    turn.textBlock = null;
    // A repeated id means the same round came back (reconnect or retry); keep the newest card.
    resolveQuestion(spec.id, { cancelled: true });
    const card = createQuestionCard(spec, {
      onError: function (err) { showError(err && err.message ? err.message : String(err)); }
    });
    turn.questions.push(card);
    turn.body.insertBefore(card.el, turn.meta);
    autoScroll(true);
    return card;
  }

  function resolveQuestion(id, info) {
    if (!current || !current.questions) { return; }
    current.questions.slice().forEach(function (card) {
      if (id && card.id !== String(id)) { return; }
      card.resolve(info);
    });
  }

  function clearQuestions(info) {
    if (!current || !current.questions) { return; }
    current.questions.forEach(function (card) { card.resolve(info); });
  }

  function hasQuestion(id) {
    if (!current || !current.questions) { return false; }
    const target = String(id);
    return current.questions.some(function (card) { return card.id === target; });
  }

  function addPermission(spec) {
    const turn = ensureTurn();
    turn.textBlock = null;
    // A repeated id means the same round came back (reconnect or retry); keep the newest card.
    resolvePermission(spec.id, { allowed: false });
    const card = createPermissionCard(spec, {
      onError: function (err) { showError(err && err.message ? err.message : String(err)); }
    });
    turn.permissions.push(card);
    turn.body.insertBefore(card.el, turn.meta);
    autoScroll(true);
    return card;
  }

  function resolvePermission(id, info) {
    if (!current || !current.permissions) { return; }
    current.permissions.slice().forEach(function (card) {
      if (id && card.id !== String(id)) { return; }
      card.resolve(info);
    });
  }

  function hasPermission(id) {
    if (!current || !current.permissions) { return false; }
    const target = String(id);
    return current.permissions.some(function (card) { return card.id === target; });
  }

  function clearPermissions(info) {
    // Only cards nobody touched: a card the user already answered (or the server
    // already resolved) keeps its own note.
    if (!current || !current.permissions) { return; }
    current.permissions.forEach(function (card) {
      if (card.isPending && !card.isPending()) { return; }
      card.resolve(info);
    });
  }

  // Which pending card a tool_result finishes (see pendingMatchIndex above, the pure rule).

  function takePending(id, name) {
    const turn = current;
    if (!turn) { return null; }
    const entries = turn.pending.map(function (card) { return { id: card.el.getAttribute("data-id"), name: card.name }; });
    const at = pendingMatchIndex(entries, id, name);
    // An id that matches nothing must not consume a different card: a duplicate or late event for one
    // tool would otherwise close another, and every later event would be off by one (R12).
    if (at < 0) { return null; }
    return turn.pending.splice(at, 1)[0];
  }

  function finishTool(spec) {
    const card = takePending(spec.id, spec.name);
    if (!card) { return; }
    const ok = spec.ok !== false;
    const hasMs = spec.ms !== undefined && spec.ms !== null;
    const elapsed = hasMs ? Number(spec.ms) : Date.now() - card.startedAt;
    card.ok = ok;
    card.el.classList.remove("running");
    card.el.classList.add(ok ? "done" : "failed");
    card.status.innerHTML = '<span class="dot-mini"></span>' + (hasMs ? escapeHtml(formatMs(elapsed)) : "");
    if (!ok && card.run) {
      card.run.failed += 1;
      updateToolRun(card.run);
    }

    const output = spec.text === undefined || spec.text === null ? "" : String(spec.text);
    const diffLines = buildDiffLines(card.name, card.args);
    card.body.innerHTML = "";

    if (diffLines.length) {
      const sec = document.createElement("div");
      sec.className = "tool-sec";
      const head = document.createElement("div");
      head.className = "tool-sec-head";
      const title = document.createElement("span");
      title.textContent = t("tool.diff");
      head.appendChild(title);
      // Unified by default, side by side on demand: a two-line change inside a long edit is
      // much easier to read paired than as two far-apart hunks.
      const diffHost = document.createElement("div");
      let splitMode = false;
      const renderDiff = function () { diffHost.innerHTML = splitMode ? diffSplitHtml(diffLines) : diffHtml(diffLines); };
      const toggle = actionButton("split", t("tool.diffSplit"), function (button) {
        splitMode = !splitMode;
        const label = splitMode ? t("tool.diffUnified") : t("tool.diffSplit");
        button.title = label;
        button.setAttribute("aria-label", label);
        button.classList.toggle("on", splitMode);
        renderDiff();
      });
      head.appendChild(toggle);
      toggle.classList.add("diff-toggle");
      head.appendChild(copyButton(function () { return diffLines.map(function (line) { return line.text; }).join("\n"); }));
      sec.appendChild(head);
      renderDiff();
      sec.appendChild(diffHost);
      card.body.appendChild(sec);
    }

    const outSec = document.createElement("div");
    outSec.className = "tool-sec";
    const outHead = document.createElement("div");
    outHead.className = "tool-sec-head";
    const outTitle = document.createElement("span");
    outTitle.textContent = t("tool.output");
    outHead.appendChild(outTitle);
    outHead.appendChild(copyButton(function () { return output; }));
    outSec.appendChild(outHead);
    const pre = document.createElement("pre");
    pre.className = "tool-output";
    pre.textContent = output || t("tool.noOutput");
    outSec.appendChild(pre);
    card.body.appendChild(outSec);

    if (!ok) { card.el.open = true; }
    autoScroll();
  }

  function showError(message) {
    const turn = ensureTurn();
    turn.textBlock = null;
    const box = document.createElement("div");
    box.className = "notice error";
    box.innerHTML = iconMarkup("alert", 15) + "<div class=\"notice-body\"><b>" + escapeHtml(t("msg.error")) +
      "</b><p>" + escapeHtml(String(message || "")) + "</p></div>";
    turn.body.insertBefore(box, turn.meta);
    autoScroll();
  }

  function showNotice(markdown, kind) {
    clearEmpty();
    const card = document.createElement("article");
    card.className = "turn notice-turn";
    const box = document.createElement("div");
    box.className = "notice " + (kind || "info");
    const body = document.createElement("div");
    body.className = "notice-body md";
    body.innerHTML = renderMarkdown(markdown);
    box.appendChild(body);
    card.appendChild(box);
    container.appendChild(card);
    autoScroll(true);
    return card;
  }

  function renderTurnFoot(turn, usage) {
    if (!usage) { turn.foot.classList.add("hidden"); return; }
    const parts = [];
    // The visible line stays short; everything else is in the tooltip, so the foot does not
    // become a wall of numbers.
    const detail = [];

    if (usage.model) { parts.push(escapeHtml(usage.model)); }
    if (usage.contextLimit) {
      const used = Number(usage.contextUsed || 0);
      const percent = Math.min(100, Math.round((used / usage.contextLimit) * 100));
      parts.push(escapeHtml(t("usage.context") + " " + percent + "%"));
      detail.push(t("usage.context") + ": " + formatTokens(used) + " / " + formatTokens(usage.contextLimit));
    }
    const seconds = formatDuration(usage.seconds);
    if (seconds) { parts.push(escapeHtml(seconds)); }
    if (usage.input !== undefined || usage.output !== undefined) {
      parts.push(escapeHtml(t("usage.input") + " " + formatTokens(usage.input) + " " + t("usage.output") + " " + formatTokens(usage.output)));
    }
    const hit = cacheHitPercent(usage);
    if (hit !== null) { parts.push(escapeHtml(t("usage.cache") + " " + hit + "%")); }
    if (usage.cacheRead) { detail.push(t("usage.cacheRead") + ": " + formatTokens(usage.cacheRead)); }
    if (usage.cacheWrite) { detail.push(t("usage.cacheWrite") + ": " + formatTokens(usage.cacheWrite)); }
    if (usage.promptTokens) { detail.push(t("usage.prompt") + ": " + formatTokens(usage.promptTokens)); }
    if (usage.steps > 1) { detail.push(t("usage.steps") + ": " + usage.steps); }

    if (!parts.length) { turn.foot.classList.add("hidden"); return; }
    turn.foot.innerHTML = parts.join('<span class="sep">·</span>');
    turn.foot.title = detail.join("  ·  ");
    turn.foot.classList.remove("hidden");
  }

  // A turn saved before per-turn usage existed has none of its own; the session totals are
  // then labelled as such instead of being presented as this turn's numbers.
  function sessionUsageLine(turn, usage) {
    if (!usage) { turn.foot.classList.add("hidden"); return; }
    const parts = [];
    const detail = [];
    if (usage.model) { parts.push(escapeHtml(usage.model)); }
    parts.push(escapeHtml(t("usage.session")));
    parts.push(escapeHtml(formatTokens(usage.input) + " / " + formatTokens(usage.output)));
    const hit = cacheHitPercent(usage);
    if (hit !== null) { parts.push(escapeHtml(t("usage.cache") + " " + hit + "%")); }
    if (usage.cacheRead) { detail.push(t("usage.cacheRead") + ": " + formatTokens(usage.cacheRead)); }
    if (usage.cacheWrite) { detail.push(t("usage.cacheWrite") + ": " + formatTokens(usage.cacheWrite)); }
    turn.foot.innerHTML = parts.join('<span class="sep">·</span>');
    turn.foot.title = detail.join("  ·  ");
    turn.foot.classList.remove("hidden");
  }

  function setUsage(usage) {
    lastUsage = usage;
    if (!current) { return; }
    current.usage = usage;
    renderTurnFoot(current, usage);
  }

  function getUsage() { return lastUsage; }

  function endTurn(usage) {
    if (current) {
      const turn = current;
      if (usage) { turn.usage = usage; }
      endStreamingText(turn.textBlock);
      if (turn.sessionTotals) { sessionUsageLine(turn, turn.usage); }
      else if (turn.usage) { renderTurnFoot(turn, turn.usage); }
      if (turn.textBlock && !turn.textBlock.text.trim()) {
        turn.textBlock.el.innerHTML = '<span class="muted-note">' + escapeHtml(t("msg.emptyReply")) + "</span>";
      }
      else if (turn.textBlock) {
        // One canonical render at the end, in case a chunk landed mid-stream.
        turn.textBlock.el.innerHTML = renderMarkdown(turn.textBlock.text);
      }
      const actions = document.createElement("div");
      actions.className = "msg-actions assistant-actions";
      actions.appendChild(copyButton(function () {
        const parts = [];
        turn.el.querySelectorAll(".block.text .md").forEach(function (node) { parts.push(node.innerText); });
        return parts.join("\n\n");
      }));
      turn.meta.appendChild(actions);
      // Every run of the turn is folded at the end, not just the last one: a turn that ran a
      // group, wrote a paragraph and then ran another left the first group open forever.
      const runs = (turn.allToolRuns || []).filter(Boolean);
      const decisions = runCollapseDecisions(runs, expandDetails);
      runs.forEach(function (run, index) { run.el.open = decisions[index]; });
      turn.pending = [];
      current = null;
    }
    autoScroll();
  }

  function renderTurns(turns, usage, meta) {
    const all = turns || [];
    historyMeta = meta || {};
    if (!all.length) {
      container.innerHTML = "";
      emptyEl = null;
      current = null;
      historyTurns = [];
      historyUsage = usage || null;
      // The window state belongs to the history that was just replaced: leaving it behind made
      // the first live turn of a new session inherit the old session's page offset and render
      // with a turn index that did not exist.
      renderedBaseIndex = 0;
      pageSize = PAGE_SIZE;
      container.appendChild(emptyClone());
      lastUsage = usage || lastUsage;
      return;
    }
    historyTurns = all;
    historyUsage = usage || null;
    renderWindow(Math.max(0, all.length - pageSize));
    lastUsage = usage || lastUsage;
    scrollToBottom();
  }

  function earlierButton() {
    const wrap = document.createElement("div");
    wrap.className = "earlier";
    const button = document.createElement("button");
    button.type = "button";
    button.className = "btn ghost block";
    button.textContent = t("session.earlier", renderedBaseIndex);
    button.addEventListener("click", function () { prependEarlier(); });
    wrap.appendChild(button);
    return wrap;
  }

  // First paint of a freshly loaded session: the tail window of the history.
  function renderWindow(start) {
    container.innerHTML = "";
    emptyEl = null;
    current = null;
    renderedBaseIndex = start;
    if (start > 0) { container.appendChild(earlierButton()); }
    for (let index = start; index < historyTurns.length; index++) {
      renderHistoryTurn(historyTurns[index], index === historyTurns.length - 1, index);
    }
  }

  // "Show earlier turns" prepends the next page above what is already on screen instead of
  // rebuilding the window. Rebuilding threw away everything that was not part of the saved
  // history: a turn still streaming, the question or permission card the turn was blocked on,
  // and any notice, so asking for older turns mid-turn silently dropped the live turn.
  //
  // The reader's place is kept by growing the scroll offset by however much was inserted above
  // them, which is also why autoScroll is suppressed for the duration.
  function prependEarlier() {
    const window = earlierWindow(renderedBaseIndex, PAGE_SIZE);
    if (!window.count) { return; }
    const previousTop = container.scrollTop;
    const previousHeight = container.scrollHeight;
    const anchor = container.querySelector(".earlier");
    // Rendering a historical turn runs beginTurn/endTurn, which would take `current` over and
    // leave the live turn unreachable: the next streamed chunk, tool result or question answer
    // would land in the turn the reader just scrolled to. The live turn is put back afterwards.
    const liveTurn = current;
    // New turns go *after* the button (so the affordance stays at the top) and before the
    // turns that were already there.
    let before = anchor ? anchor.nextSibling : container.firstChild;
    batchRendering = true;
    try {
      for (let index = renderedBaseIndex - 1; index >= window.start; index--) {
        const node = renderHistoryTurn(historyTurns[index], false, index);
        container.insertBefore(node, before);
        before = node;
      }
      renderedBaseIndex = window.start;
      if (window.start === 0 && anchor && anchor.parentNode === container) {
        container.removeChild(anchor);
      }
      else if (anchor) {
        const label = anchor.querySelector("button");
        if (label) { label.textContent = t("session.earlier", renderedBaseIndex); }
      }
      pageSize += PAGE_SIZE;
      container.scrollTop = scrollAfterPrepend(previousTop, previousHeight, container.scrollHeight);
    } finally {
      current = liveTurn;
      batchRendering = false;
    }
  }

  function renderHistoryTurn(turn, isLast, absoluteIndex) {
    beginTurn(turn.user, turn.images, absoluteIndex);
    const live = current;
    (turn.blocks || []).forEach(function (block) {
      if (block.type === "text") {
        if (!live.textBlock) { startTextBlock(); }
        live.textBlock.text = block.text;
        applyTextBlock(live.textBlock);
      } else if (block.type === "tool") {
        live.textBlock = null;
        const card = addTool(block.name, block.args, block.id);
        if (block.result !== null && block.result !== undefined) {
          finishTool({ id: block.id, name: block.name, text: block.result, ok: block.ok, ms: null });
        }
      } else if (block.type === "reasoning") {
        appendReasoning(block.text);
      }
    });
    if (turn.cancelled) {
      const note = document.createElement("div");
      note.className = "cancelled-note";
      note.textContent = t("msg.stopped");
      live.body.insertBefore(note, live.meta);
    }
    if (turn.usage) {
      endTurn(turn.usage);
      return live.el;
    }
    // No per-turn usage (a session written before it was recorded): only the last turn shows
    // the session totals, labelled as session totals, instead of every turn repeating them.
    if (isLast && historyUsage) {
      live.sessionTotals = true;
      endTurn(sessionUsageForFoot());
      return live.el;
    }
    endTurn(null);
    return live.el;
  }

  // The session counters plus the model/window the server reported, so an older session can
  // still show the cache hit rate and which model was in use.
  function sessionUsageForFoot() {
    const base = historyUsage || {};
    return {
      model: base.model || historyMeta.model || '',
      input: base.input,
      output: base.output,
      cacheRead: base.cacheRead,
      cacheWrite: base.cacheWrite,
      promptTokens: base.promptTokens,
      contextLimit: base.contextLimit || historyMeta.contextLimit || 0,
      contextUsed: base.contextUsed || 0
    };
  }

  return {
    container: container,
    clear: clear,
    beginTurn: beginTurn,
    appendText: appendText,
    appendReasoning: appendReasoning,
    addTool: addTool,
    finishTool: finishTool,
    addQuestion: addQuestion,
    resolveQuestion: resolveQuestion,
    clearQuestions: clearQuestions,
    hasQuestion: hasQuestion,
    addPermission: addPermission,
    resolvePermission: resolvePermission,
    clearPermissions: clearPermissions,
    hasPermission: hasPermission,
    showError: showError,
    showNotice: showNotice,
    setUsage: setUsage,
    getUsage: getUsage,
    endTurn: endTurn,
    renderTurns: renderTurns,
    startTextBlock: startTextBlock,
    scrollToBottom: scrollToBottom,
    isNearBottom: nearBottom,
    setExpandDetails: function (value) { expandDetails = Boolean(value); },
    getExpandDetails: function () { return expandDetails; }
  };
}
