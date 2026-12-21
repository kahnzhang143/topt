// Zero-dependency test runner for the frontend modules that do not need a DOM.
// Usage: node tests/js/run-js-tests.mjs
import path from "path";
import fs from "fs";
import { execFileSync } from "node:child_process";
import { fileURLToPath, pathToFileURL } from "url";

const here = path.dirname(fileURLToPath(import.meta.url));
const webDir = path.resolve(here, "..", "..", "src", "Web");

const markdown = await import(pathToFileURL(path.join(webDir, "markdown.js")).href);
const i18n = await import(pathToFileURL(path.join(webDir, "i18n.js")).href);
const icons = await import(pathToFileURL(path.join(webDir, "icons.js")).href);
const permission = await import(pathToFileURL(path.join(webDir, "permission.js")).href);
const turngate = await import(pathToFileURL(path.join(webDir, "turngate.js")).href);
const composer = await import(pathToFileURL(path.join(webDir, "composer.js")).href);

let tests = 0;
let failures = 0;

function test(name, body) {
  tests++;
  try {
    body();
    console.log("PASS  " + name);
  } catch (err) {
    failures++;
    console.log("FAIL  " + name);
    console.log("      " + (err && err.message ? err.message : err));
  }
}

function assert(condition, message) {
  if (!condition) { throw new Error(message || "assertion failed"); }
}

function assertEqual(expected, actual, message) {
  if (expected !== actual) {
    throw new Error((message ? message + ": " : "") + "expected <" + expected + "> but got <" + actual + ">");
  }
}

function assertMatch(pattern, text, message) {
  if (!new RegExp(pattern).test(String(text))) {
    throw new Error((message ? message + ": " : "") + "expected <" + String(text).slice(0, 200) + "> to match /" + pattern + "/");
  }
}

/* ---------------- markdown ---------------- */

test("markdown: escapes raw html", () => {
  const html = markdown.renderMarkdown("<img src=x onerror=alert(1)>");
  assert(html.indexOf("<img") < 0, "raw html must not survive");
  assertMatch("&lt;img", html);
});

test("markdown: renders headings, lists, tables and code", () => {
  const html = markdown.renderMarkdown("# Title\n\n- a\n- b\n\n| h |\n|---|\n| c |\n\n```js\nconst x = 1;\n```");
  assertMatch("<h1>Title</h1>", html);
  assertMatch("<li>a</li>", html);
  assertMatch("<table>", html);
  assertMatch("code-block", html);
  assertMatch("tok-keyword", html, "javascript should be highlighted");
});

test("markdown: ordered lists and task lists", () => {
  const ordered = markdown.renderMarkdown("1. one\n2. two");
  assertMatch("<ol>", ordered);
  const tasks = markdown.renderMarkdown("- [x] done\n- [ ] todo");
  assertMatch('type="checkbox"', tasks);
  assertMatch("checked", tasks);
});

test("markdown: link and emphasis", () => {
  const html = markdown.renderMarkdown("see [docs](https://example.com) and **bold** and `code`");
  assertMatch('<a href="https://example.com"', html);
  assertMatch("<strong>bold</strong>", html);
  assertMatch("<code>code</code>", html);
});

test("markdown: inline code is not re-parsed", () => {
  const html = markdown.renderMarkdown("`**not bold**`");
  assert(html.indexOf("<strong>") < 0, "code span content must stay literal");
});

test("markdown: highlightCode is safe on unknown languages", () => {
  const html = markdown.highlightCode("<script>alert(1)</script>", "nope");
  assert(html.indexOf("<script>") < 0, "unknown language must still escape");
});

/* ---------------- incremental rendering property ---------------- */

// The streaming renderer relies on this: cutting the text at a stable boundary and
// rendering the two halves separately must produce the same html as rendering all.
function checkSplit(text) {
  const split = markdown.stableBoundary(text);
  const result = markdown.renderMarkdownIncremental(null, text);
  assertEqual(markdown.renderMarkdown(text), result.html,
    "incremental render differs from the full render (split at " + split + ")");
  return split;
}

test("stableBoundary: never cuts a fenced code block in half", () => {
  const text = "para one\n\n```js\nconst a = 1;\n\nconst b = 2;\n```\n\nafter";
  const split = markdown.stableBoundary(text);
  const head = text.slice(0, split);
  const tail = text.slice(split);
  const inHead = head.indexOf("const a") >= 0;
  const inTail = tail.indexOf("const a") >= 0;
  assert(inHead !== inTail, "the fence body must not be split across the boundary");
  assert(tail.indexOf("```") < 0, "the tail must not carry an unbalanced fence");
  checkSplit(text);
});

test("stableBoundary: incremental rendering matches the full render", () => {
  const docs = [
    "plain paragraph",
    "first\n\nsecond",
    "### heading\n\nsome text\n\n- item 1\n- item 2\n",
    "text\n\n```ps1\n$a = 1\n```\n\nmore text\n\n| a | b |\n|---|---|\n| 1 | 2 |",
    "> quote\n\n1. one\n2. two\n\nfinal ~~struck~~ line"
  ];
  for (const doc of docs) { checkSplit(doc); }
});

test("stableBoundary: a line that only starts with a fence does not close it", () => {
  // "```js" inside a block is content: treating it as a close split the block, and
  // the head part then had an unterminated fence that rendered as plain text.
  const text = "before\n\n```\n```js\n\ncode\n```\n\nafter";
  const split = markdown.stableBoundary(text);
  assert(split === 0 || split > text.indexOf("code"), "the fenced body must stay on one side of the boundary");
  checkSplit(text);
});

test("stableBoundary: a blank line between list items is not a boundary", () => {
  // The list is one block: committing the blank line while the answer still streams
  // showed two lists (both numbered from 1) until the turn ended.
  assertEqual(0, markdown.stableBoundary("1. first\n\n"), "the blank line must wait for the next line");
  assert(markdown.stableBoundary("1. first\n\nend") > 0, "the boundary appears once the next line is known");

  const doc = "1. first\n\n2. second\n\nend";
  let state = null;
  let headLength = 0;
  for (let i = 1; i <= doc.length; i++) {
    state = markdown.renderMarkdownIncremental(state, doc.slice(0, i));
    assert(state.headLength >= headLength, "the committed head must never shrink");
    headLength = state.headLength;
    assertEqual(markdown.renderMarkdown(doc.slice(0, i)), state.html, "prefix " + i + " must match the full render");
  }
  assertEqual(markdown.renderMarkdown(doc), markdown.renderMarkdownIncremental(null, doc).html, "the final render must match");
});

test("stableBoundary: repeated blank lines keep the byte-identical guarantee", () => {
  checkSplit("a\n\n\nb");
  checkSplit("paragraph\n\n\n\n```js\nconst x = 1;\n```\n\n\n\nlast");
});

test("markdown: intraword underscores are not emphasis", () => {
  const html = markdown.renderMarkdown("call read_file_name and a_b_c");
  assert(html.indexOf("<em>") < 0, "snake_case identifiers must stay literal");
  assertMatch("<em>snake</em>", markdown.renderMarkdown("_snake_ case"));
});

test("stableBoundary: chunk by chunk growth equals the full render", () => {
  const doc = "Intro line\n\n```js\nconst value = 42;\n```\n\nClosing remark\n";
  for (let i = 1; i <= doc.length; i++) {
    assert(markdown.stableBoundary(doc.slice(0, i)) <= i, "boundary must never exceed the text length");
  }

  // Simulate the streaming path: feed one character at a time and compare the
  // incremental output with a full render at the end.
  let state = null;
  for (let i = 1; i <= doc.length; i++) {
    state = markdown.renderMarkdownIncremental(state, doc.slice(0, i));
  }
  assertEqual(markdown.renderMarkdown(doc), state.html, "chunked render must equal the full render");

  // Same when the chunks are uneven.
  let other = null;
  const chunks = ["Intro", " line\n", "\n```js\nconst ", "value = 42", ";\n```", "\n\nClosing remark\n"];
  let text = "";
  for (const chunk of chunks) {
    text += chunk;
    other = markdown.renderMarkdownIncremental(other, text);
  }
  assertEqual(markdown.renderMarkdown(doc), other.html, "uneven chunks must equal the full render");
});

test("markdown: a forged code placeholder cannot break the render", () => {
  // NUL is the placeholder character, so it is stripped from the input: arbitrary model
  // text must not be able to point the renderer at a block that does not exist.
  const forged = markdown.renderMarkdown("\u0000CODE9\u0000");
  assert(forged.indexOf("code-block") < 0, "a forged placeholder must not become a code block");
  assertEqual(markdown.renderMarkdown("a\u0000b"), markdown.renderMarkdown("ab"), "NUL is dropped");
});

test("markdown: a longer closing fence closes the block", () => {
  // CommonMark: a closing fence may be longer than the opening one. The old regex required
  // exactly the same fence, so the extra character of the closer ended up inside the code.
  const html = markdown.renderMarkdown("```js\nconst a = 1;\n````\nafter");
  assert(html.indexOf("code-block") >= 0, "the block is rendered");
  assert(html.indexOf("````") < 0, "the closing fence must not be part of the code");
  assertMatch("after", html, "the text after the block is rendered");

  // A fence inside a block does not close it (the nested case).
  const nested = markdown.renderMarkdown("````md\n```js\ncode\n```\n````\nend");
  assert(nested.indexOf("code") >= 0, "the inner fence stays inside the block");
  assertMatch("end", nested);

  // The incremental renderer has to agree with the full render on both shapes.
  for (const doc of ["```js\nconst a = 1;\n````\nafter", "````md\n```js\ncode\n```\n````\nend"]) {
    let state = null;
    for (let i = 1; i <= doc.length; i++) { state = markdown.renderMarkdownIncremental(state, doc.slice(0, i)); }
    assertEqual(markdown.renderMarkdown(doc), state.html, "chunked render must equal the full render");
  }
});

test("markdown: every growing prefix of a tricky document renders identically", () => {
  // The acceptance criterion of the incremental work is not "this document ends up the
  // same" but "the incremental renderer equals a full render at *every* prefix length",
  // for the shapes where the two renderers used to disagree: a NUL placeholder marker in
  // the input, an info string carrying a backtick, CRLF, a longer closer, an unclosed fence
  // and a nested fence. The earlier cases only compared the final result.
  const documents = [
    "\u0000```\ncode\n\nmore\n```\n\nend",
    "a\n\n\u0000```\nx\n\ny\n```\n\nend",
    "```bad`info\nline\n```\nend",
    "```js\r\nconst a = 1;\r\n\r\nconst b = 2;\r\n```\r\nafter",
    "start\n\n````md\n```js\nnested\n```\n````\n\nend",
    "unclosed\n\n```js\nconst a = 1;\n\nmore",
    "run ```\nnot a fence\n``` end"
  ];

  for (const doc of documents) {
    const full = markdown.renderMarkdown(doc);
    let state = null;
    for (let i = 1; i <= doc.length; i++) {
      const prefix = doc.slice(0, i);
      const result = markdown.renderMarkdownIncremental(state, prefix);
      assertEqual(markdown.renderMarkdown(prefix), result.html,
        "prefix " + i + " of " + JSON.stringify(prefix) + " renders differently");
      state = result;
    }
    assertEqual(full, state.html, "the final chunked render differs for " + JSON.stringify(doc));
  }
});

test("markdown: one normalizer and one fence parser are shared by every entry point", () => {
  // These helpers are why the full renderer and the incremental one cannot drift apart.
  assertEqual("a\nb", markdown.normalizeMarkdownText("a\r\nb"), "CRLF is normalized in one place");
  assertEqual("xCODE", markdown.normalizeMarkdownText("x\u0000CODE"), "the placeholder marker is removed in one place");

  const opener = markdown.classifyFenceLine("```js");
  assert(opener && opener.fence === "```" && !opener.closing, "a fence with an info string is an opener");
  const closer = markdown.classifyFenceLine("````  ");
  assert(closer && closer.closing, "a fence followed by spaces is a closer");
  assertEqual(null, markdown.classifyFenceLine("```bad`info"), "a backtick info string is not a fence");
});

/* ---------------- composer ---------------- */

test("composer: an @file token is found, quoted or not", () => {
  const plain = composer.parseComposerToken("look @fi", 8);
  assertEqual("file", plain.kind);
  assertEqual("fi", plain.query);
  // The @ index is what a replacement has to overwrite.
  assertEqual(5, plain.start);
  assertEqual(false, plain.quoted);

  // B25: a quoted token may contain spaces, which an unquoted one cannot, so editing an existing
  // @"folder name/... kept completing instead of losing the token.
  const quoted = composer.parseComposerToken('look @"folder name/fi', 21);
  assertEqual("file", quoted.kind);
  assertEqual("folder name/fi", quoted.query);
  assertEqual(5, quoted.start);
  assertEqual(true, quoted.quoted);

  // The caret inside a terminated quoted token: the closing quote is still behind it.
  const inside = composer.parseComposerToken('@"a b"', 5);
  assertEqual("a b", inside.query);
  assertEqual(0, inside.start);
  assertEqual(true, inside.quoted);

  // A caret past the closing quote is outside the token, so there is nothing to replace.
  assertEqual(null, composer.parseComposerToken('@"a b"', 6));
});

test("composer: slash, bare @ and no-token boundaries", () => {
  const command = composer.parseComposerToken("/he", 3);
  assertEqual("command", command.kind);
  assertEqual("he", command.query);

  const bare = composer.parseComposerToken("@", 1);
  assertEqual("file", bare.kind);
  assertEqual("", bare.query);
  assertEqual(0, bare.start);

  assertEqual(null, composer.parseComposerToken("hello", 5));
  // A space ends an unquoted token, so the caret is no longer inside one.
  assertEqual(null, composer.parseComposerToken("@folder ", 8));
});

test("composer: the image budget is derived from the server's body limit", () => {
  const budget = composer.imageBudget();
  // The server reads the body with this many characters (Read-OcWebJsonBody's MaxChars default).
  assertEqual(4 * 1024 * 1024, budget.maxBodyChars);

  // B22: the old per-image constant was 5 MiB, which base64 turns into more than the whole body
  // budget, so such an image could be attached here and never sent.
  assert(composer.imageRequestChars(5 * 1024 * 1024) > budget.maxBodyChars,
    "a 5 MiB image cannot fit the body budget");
  assert(composer.imageRequestChars(budget.maxImageBytes) <= budget.maxBodyChars - budget.reserveChars,
    "the per-image limit has to fit the budget once base64 is counted");
  // The budget is shared: two images that each fit can still exceed it together.
  assert(composer.imageRequestChars(budget.maxImageBytes) * 2 > budget.maxBodyChars,
    "the total matters, not only the per-image size");
});

test("composer: base64 inflation is what the budget counts", () => {
  assertEqual(68, composer.imageRequestChars(3));
  assertEqual(72, composer.imageRequestChars(6));
  // About 4 characters per 3 bytes, which is why a 5 MiB file is far past a 4 MiB body budget.
  const ratio = composer.imageRequestChars(3 * 1024 * 1024) / (3 * 1024 * 1024);
  assert(ratio > 1.3 && ratio < 1.4, "base64 adds about a third");
});

test("composer: the measured body is the posted body", () => {
  const budget = composer.imageBudget();
  function fake(bytes) {
    return { name: "x.png", mediaType: "image/png", data: "A".repeat(composer.imageRequestChars(bytes) - 64), size: bytes };
  }
  // One image at the per-image ceiling still fits...
  assert(composer.bodyFits(composer.buildChatBody("hi", [fake(budget.maxImageBytes)])));
  // ...but two of them do not, which is the whole point of a shared budget.
  assert(!composer.bodyFits(composer.buildChatBody("hi", [fake(budget.maxImageBytes), fake(budget.maxImageBytes)])));
  // R09: a long text plus an image that each fit alone can still exceed the request budget.
  assert(!composer.bodyFits(composer.buildChatBody("x".repeat(3 * 1024 * 1024), [fake(1 * 1024 * 1024)])));
  // The measurement is the real JSON, so escaping counts: 500k quotes become 1,000,011 characters.
  const quotes = composer.buildChatBody('"'.repeat(500000), []);
  assertEqual(1000011, composer.bodyChars(quotes));
  // The posted shape is exactly what the server expects.
  const body = composer.buildChatBody("hello", [{ name: "a.png", mediaType: "image/png", data: "AAA", size: 2 }]);
  assertEqual("hello", body.text);
  assertEqual(1, body.images.length);
  assertEqual("a.png", body.images[0].name);
  assert(!("size" in body.images[0]), "the size field is local bookkeeping and is not posted");
});

/* ---------------- i18n ---------------- */

test("i18n: zh and en expose the same keys", () => {
  const source = fs.readFileSync(path.join(webDir, "i18n.js"), "utf8");
  const zhBlock = source.slice(source.indexOf("zh: {"), source.indexOf("en: {"));
  const enBlock = source.slice(source.indexOf("en: {"));
  const keys = (block) => new Set(Array.from(block.matchAll(/\n\s{4}"([^"]+)":/g)).map((m) => m[1]));
  const zhKeys = keys(zhBlock);
  const enKeys = keys(enBlock);
  const missingEn = [...zhKeys].filter((k) => !enKeys.has(k));
  const missingZh = [...enKeys].filter((k) => !zhKeys.has(k));
  assertEqual(0, missingEn.length, "missing in en: " + missingEn.join(", "));
  assertEqual(0, missingZh.length, "missing in zh: " + missingZh.join(", "));
});

test("i18n: no duplicate keys in either language object", () => {
  // R13: a later definition silently wins, so a duplicated key is either dead text or a wrong one.
  // "files.empty" was defined twice with different meanings, which made the file palette say the
  // folder was empty whenever a search simply had no match. This is the CI check the review asked
  // for: the same key must not appear twice in one language.
  const source = fs.readFileSync(path.join(webDir, "i18n.js"), "utf8");
  const blocks = [
    { name: "zh", text: source.slice(source.indexOf("zh: {"), source.indexOf("en: {") ) },
    { name: "en", text: source.slice(source.indexOf("en: {")) }
  ];
  blocks.forEach(function (block) {
    const seen = new Map();
    const dupes = [];
    const pattern = /\n\s{4}"([^"]+)":/g;
    let match = pattern.exec(block.text);
    while (match) {
      if (seen.has(match[1])) { dupes.push(match[1]); } else { seen.set(match[1], true); }
      match = pattern.exec(block.text);
    }
    assertEqual(0, dupes.length, block.name + " has duplicate keys: " + dupes.join(", "));
  });
});

test("i18n: interpolation and language switching", () => {
  i18n.setLang("en");
  const filled = i18n.t("cmd.cliOnly", "/review");
  assert(filled.indexOf("/review") >= 0, "placeholder should be substituted");
  assert(filled.indexOf("{0}") < 0, "placeholder should be gone");
  assertEqual("en", i18n.getLang());
});

test("i18n: unknown language falls back to zh", () => {
  i18n.setLang("nope");
  assertEqual("zh", i18n.getLang());
  i18n.setLang("en");
});

/* ---------------- icons ---------------- */

test("icons: every tool maps to a known icon", () => {
  const tools = ["read", "write", "edit", "patch", "bash", "grep", "glob", "list",
    "webfetch", "websearch", "lint", "git", "task", "tasks", "todowrite", "todoread",
    "skill", "memory", "question", "unknown-tool"];
  for (const tool of tools) {
    const markup = icons.toolIconMarkup(tool, 15);
    assertMatch("<svg", markup, tool + " should render svg");
    assert(markup.indexOf("undefined") < 0, tool + " produced an undefined path");
  }
});

/* ---------------- permission card ---------------- */

// A tiny DOM stand-in: the card only needs to build a small element tree, so the
// runner stays dependency free.
function createStubElement(tag) {
  const el = {
    tagName: tag,
    children: [],
    attributes: {},
    classes: new Set(),
    style: {},
    textContent: "",
    innerHTML: "",
    className: "",
    disabled: false,
    value: "",
    childrenCount: 0,
    dataset: {},
    __handlers: {},
    appendChild: function (child) {
      // Mirrors the DOM: appending an existing node moves it instead of copying it.
      if (child.__parent && child.__parent !== el) {
        const at = child.__parent.children.indexOf(child);
        if (at >= 0) { child.__parent.children.splice(at, 1); }
      }
      child.__parent = el;
      el.children.push(child);
      return child;
    },
    insertBefore: function (child) { return el.appendChild(child); },
    setAttribute: function (name, value) { el.attributes[name] = value; },
    getAttribute: function (name) { return Object.prototype.hasOwnProperty.call(el.attributes, name) ? el.attributes[name] : null; },
    hasAttribute: function (name) { return Object.prototype.hasOwnProperty.call(el.attributes, name); },
    removeAttribute: function (name) { delete el.attributes[name]; },
    // Needed to import app.js at all: it wires the real index.html at module load, so a stub that only
    // builds elements is not enough. Everything it asks for is answered with "nothing here".
    querySelector: function () { return null; },
    querySelectorAll: function () { return []; },
    remove: function () { },
    focus: function () { },
    blur: function () { },
    click: function () { },
    addEventListener: function (name, handler) {
      // Every listener is recorded, not just click: a test has to be able to fire the change of a file
      // input or a keydown, and __click stays for the older cases.
      el.__handlers[name] = handler;
      if (name === "click") { el.__click = handler; }
    },
    get childNodes() { return el.children; },
    classList: {
      add: function (name) { el.classes.add(name); },
      remove: function (name) { el.classes.delete(name); },
      contains: function (name) { return el.classes.has(name); },
      toggle: function (name, on) { if (on) { el.classes.add(name); } else { el.classes.delete(name); } }
    }
  };
  return el;
}

function withStubDom(body) {
  const saved = globalThis.document;
  globalThis.document = {
    createElement: createStubElement,
    createTextNode: function (text) { return { nodeValue: text, text: String(text) }; },
    activeElement: null
  };
  let result;
  try {
    result = body();
  }
  catch (err) {
    globalThis.document = saved;
    throw err;
  }
  // An async body has to keep the stub installed until it settles, or a listener that fires in a later
  // microtask would see the real document again.
  if (result && typeof result.then === "function") {
    return Promise.resolve(result).finally(function () { globalThis.document = saved; });
  }
  globalThis.document = saved;
  return result;
}

// A deferred FileReader: the test decides when a read finishes, which is the only way to hold an
// attachment "still being read" while the user presses send.
function installDeferredFileReader() {
  const saved = globalThis.FileReader;
  const reads = [];
  globalThis.FileReader = function () {
    const reader = this;
    reader.result = "";
    reader.onload = null;
    reader.onerror = null;
    reader.readAsDataURL = function (file) {
      reads.push({ file: file, finish: function (data) { reader.result = data; reader.onload(); } });
    };
  };
  return { reads: reads, restore: function () { globalThis.FileReader = saved; } };
}

function tick() { return new Promise(function (resolve) { setTimeout(resolve, 0); }); }

// A composer with stub elements, so the attachment flows can be driven without a browser.
function makeComposerHarness(options) {
  const settings = options || {};
  const input = createStubElement("textarea");
  input.value = "";
  input.selectionStart = 0;
  input.scrollHeight = 20;
  input.focus = function () { globalThis.document.activeElement = input; };
  input.setSelectionRange = function (start) { input.selectionStart = start; };
  const attachInput = createStubElement("input");
  attachInput.files = [];
  attachInput.click = function () {};
  const toasts = [];
  const sent = [];
  const savedWindow = globalThis.window;
  globalThis.window = { addEventListener: function () {} };
  const instance = composer.createComposer({
    input: input,
    sendBtn: createStubElement("button"),
    cancelBtn: createStubElement("button"),
    attachBtn: createStubElement("button"),
    attachInput: attachInput,
    attachmentsEl: createStubElement("div"),
    dropOverlay: createStubElement("div"),
    hintEl: createStubElement("span"),
    palette: { isOpen: function () { return false; }, show: function () {}, close: function () {}, keydown: function () { return false; } },
    toast: function (message, kind) { toasts.push({ message: message, kind: kind, key: keyOf(message) }); },
    onSend: function (text, images) {
      sent.push({ text: text, images: images });
      return settings.onSend ? settings.onSend(text, images) : true;
    },
    onLine: function () {},
    onCancel: function () {}
  });
  return {
    composer: instance,
    input: input,
    attachInput: attachInput,
    toasts: toasts,
    sent: sent,
    addFiles: function (files) {
      attachInput.files = files;
      attachInput.__handlers.change();
    },
    restoreWindow: function () { globalThis.window = savedWindow; }
  };
}

function imageFile(name, bytes) { return { name: name, type: "image/png", size: bytes }; }

// The composer toasts a translated string, so a test that wants to name the message has to map it back
// to the key instead of matching prose.
function keyOf(message) {
  const keys = ["toast.imagePending", "toast.imageStale", "toast.imageBudget", "toast.imageType", "toast.imageTooLarge", "toast.attached", "toast.requestFailed"];
  for (let i = 0; i < keys.length; i++) {
    if (message === i18n.t(keys[i]) || message.indexOf(i18n.t(keys[i])) === 0) { return keys[i]; }
  }
  return message;
}

function collectNotes(node, found) {
  const out = found || [];
  (node.children || []).forEach(function (child) {
    if (String(child.className).indexOf("question-note") >= 0) { out.push(child); }
    collectNotes(child, out);
  });
  return out;
}

test("permission card: a repeated resolve adds a single note", () => {
  withStubDom(() => {
    const card = permission.createPermissionCard(
      { id: "p1", tool: "bash", action: "bash", resource: "echo hi", arguments: { command: "echo hi" } },
      {}
    );
    assert(card.isPending(), "a fresh card counts as pending");
    card.resolve({ allowed: false });
    assert(!card.isPending(), "a resolved card is no longer pending");
    assertEqual(1, collectNotes(card.el).length, "the first resolve adds one note");
    assert(card.el.classList.contains("skipped"), "a denial must be marked skipped");

    // The same event arriving twice (turn cancelled right after the answer) used to
    // stack a second note and flip a granted card back to denied.
    card.resolve({ allowed: true, always: true, cancelled: true });
    assertEqual(1, collectNotes(card.el).length, "the second resolve must not add a note");
    assert(card.el.classList.contains("skipped"), "the first decision must stick");
  });
});

test("permission card: a card the user answered is not pending", () => {
  withStubDom(() => {
    const saved = globalThis.fetch;
    globalThis.fetch = () => Promise.resolve({ ok: true, status: 204, json: () => Promise.resolve({}) });
    try {
      const card = permission.createPermissionCard({ id: "p2", tool: "bash", action: "bash", arguments: { command: "x" } }, {});
      const buttons = [];
      (function walk(node) {
        (node.children || []).forEach(function (child) {
          if (child.tagName === "button") { buttons.push(child); }
          walk(child);
        });
      })(card.el);
      assert(buttons.length >= 3, "expected the allow / always / deny buttons");
      assert(typeof buttons[0].__click === "function", "the allow button must have a click handler");

      // While the answer travels to the server the card must not look pending: the
      // turn-end cleanup would otherwise rewrite a granted card as denied.
      buttons[0].__click();
      assert(!card.isPending(), "a card with a request in flight must not look pending");
    } finally {
      globalThis.fetch = saved;
    }
  });
});

test("turngate: a stale turn event is dropped and never rewrites the identity", () => {
  // The browser tracks the turn the user is watching. A slow connection can deliver the
  // previous turn's events after the next one started; those must not clear the running
  // turn's view or change the id a Stop request names.
  const running = true;
  const idle = false;

  assertEqual(true, turngate.resolveTurnEvent("turn-B", running, { type: "text", turnId: "turn-B" }).apply,
    "the current turn's own events apply");
  assertEqual(false, turngate.resolveTurnEvent("turn-B", running, { type: "done", turnId: "turn-A" }).apply,
    "an event of the previous turn is dropped while the current turn runs");
  assertEqual("turn-B", turngate.resolveTurnEvent("turn-B", running, { type: "done", turnId: "turn-A" }).turnId,
    "a stale event cannot rewrite the identity");
  assertEqual(true, turngate.resolveTurnEvent("", idle, { type: "text", turnId: "turn-A" }).apply,
    "the first event of a turn establishes it");
  assertEqual("turn-A", turngate.resolveTurnEvent("", idle, { type: "text", turnId: "turn-A" }).turnId);
  assertEqual(true, turngate.resolveTurnEvent("turn-B", running, { type: "notice" }).apply,
    "an event without an id applies and keeps the identity");
  assertEqual("turn-B", turngate.resolveTurnEvent("turn-B", running, { type: "notice" }).turnId);
  assertEqual(true, turngate.resolveTurnEvent("turn-A", idle, { type: "user", turnId: "turn-B" }).apply,
    "a new turn is adopted when nothing is running");
  assertEqual("turn-B", turngate.resolveTurnEvent("turn-A", idle, { type: "user", turnId: "turn-B" }).turnId);
});

test("turngate: events that arrive before the accepted id are held, then replayed", () => {
  // The two channels (POST answer and SSE) have no guaranteed order. When the new turn's
  // events arrive first, they must be held until the answer names the turn - dropping them
  // loses the whole answer.
  const gate = turngate.createGate();
  gate.turnId = "turn-A";
  gate.busy = true;
  turngate.beginRequest(gate);
  // The previous turn's late done is a leftover: dropped, not applied to the new view.
  assertEqual("drop", turngate.gateEvent(gate, { type: "done", turnId: "turn-A" }).action,
    "a late event of the finished turn is dropped while the new turn starts");
  assertEqual("buffer", turngate.gateEvent(gate, { type: "text", turnId: "turn-B" }).action,
    "the new turn's text is held until its id is known");
  assertEqual("buffer", turngate.gateEvent(gate, { type: "done", turnId: "turn-B" }).action,
    "the new turn's done is held too");
  const replayed = turngate.adoptTurn(gate, "turn-B");
  assertEqual(2, replayed.length, "both held events are released");
  assertEqual("turn-B", replayed[0].turnId, "the released events keep their turn id");
  assertEqual("turn-B", gate.turnId, "the accepted id is adopted");
  assertEqual(false, gate.pending, "the request is no longer pending");
  assertEqual(0, gate.buffered.length, "the buffer is emptied");
  assertEqual("apply", turngate.gateEvent(gate, { type: "done", turnId: "turn-B" }).action,
    "the same event applies when it arrives live afterwards");
  assertEqual("turn-B", gate.turnId, "an applied event keeps the identity");
});

test("turngate: the accepted id first, then the events, applies directly", () => {
  const gate = turngate.createGate();
  gate.turnId = "turn-A";
  gate.busy = true;
  turngate.beginRequest(gate);
  assertEqual(0, turngate.adoptTurn(gate, "turn-B").length, "nothing was held before the answer");
  assertEqual("turn-B", gate.turnId);
  assertEqual("apply", turngate.gateEvent(gate, { type: "text", turnId: "turn-B" }).action,
    "a live event of the accepted turn applies");
  assertEqual("apply", turngate.gateEvent(gate, { type: "done", turnId: "turn-B" }).action);
  assertEqual("drop", turngate.gateEvent(gate, { type: "done", turnId: "turn-A" }).action,
    "a late event of the previous turn is still dropped while the new turn runs");
});

test("turngate: a failed send drops what it held", () => {
  const gate = turngate.createGate();
  gate.turnId = "turn-A";
  turngate.beginRequest(gate);
  turngate.gateEvent(gate, { type: "text", turnId: "turn-Z" });
  assertEqual(1, gate.buffered.length, "the candidate event was held");
  turngate.endRequest(gate);
  assertEqual(false, gate.pending, "the gate stops waiting");
  assertEqual(0, gate.buffered.length, "a failed send keeps nothing");
});

test("turngate: a late cancel answer never rolls the identity back", () => {
  const gate = turngate.createGate();
  gate.turnId = "turn-B";
  gate.busy = true;
  turngate.adoptCancelAnswer(gate, "turn-A", "turn-A");
  assertEqual("turn-B", gate.turnId, "a late cancel answer of an older turn is ignored");
  gate.turnId = "turn-A";
  turngate.adoptCancelAnswer(gate, "turn-A", "turn-A");
  assertEqual("turn-A", gate.turnId, "an answer for the current turn keeps its id");
  gate.turnId = "turn-A";
  turngate.beginRequest(gate);
  turngate.adoptCancelAnswer(gate, "turn-A", "turn-A");
  assertEqual("turn-A", gate.turnId, "a pending request is left alone by a cancel answer");
});

/* ---------------- side-by-side diff ---------------- */

const messages = await import(pathToFileURL(path.join(webDir, "messages.js")).href);

test("diff: side-by-side pairs removed lines with the added ones", () => {
  const rows = messages.diffSplitRows([
    { kind: "meta", text: "@@ src/a.ps1 @@" },
    { kind: "del", text: "-old one" },
    { kind: "del", text: "-old two" },
    { kind: "add", text: "+new one" }
  ]);
  assertEqual(3, rows.length, "meta plus one row per pair");
  assertEqual(true, Boolean(rows[0].meta), "a meta line spans the full width");
  assertEqual("-old one", rows[1].left.text, "the first removed line is on the left");
  assertEqual("+new one", rows[1].right.text, "the first added line is on the right");
  assertEqual("-old two", rows[2].left.text, "the second removed line keeps its own row");
  assertEqual(null, rows[2].right, "an unpaired removed line has no right cell");
});

test("diff: the side-by-side markup marks empty cells and drops the +/- prefix", () => {
  const html = messages.diffSplitHtml([
    { kind: "del", text: "-a" },
    { kind: "add", text: "+b" },
    { kind: "add", text: "+c" }
  ]);
  assertMatch('class="d-cell d-del"', html, "the removed cell keeps its class");
  assertMatch(">a<", html, "the prefix is not repeated inside the cell");
  assertMatch("d-blank", html, "the unpaired cell is marked as blank");
  // The removed line is escaped, never injected.
  const escaped = messages.diffSplitHtml([{ kind: "add", text: "+<img src=x>" }]);
  assert(escaped.indexOf("<img") < 0, "markup in a diff line must be escaped");
});

/* ---------------- usage ---------------- */

test("usage: the cache hit rate follows the provider's prompt accounting", () => {
  // OpenAI-compatible: the cached prefix is already inside the prompt count.
  assertEqual(50, messages.cacheHitPercent({ input: 2000, cacheRead: 1000, promptTokens: 2000 }));
  // Anthropic: the uncached input is reported separately, so the prompt total is the sum.
  assertEqual(25, messages.cacheHitPercent({ input: 1000, cacheRead: 1000, promptTokens: 4000 }));
  // A session written before promptTokens existed falls back to input + cacheRead.
  assertEqual(50, messages.cacheHitPercent({ input: 1000, cacheRead: 1000 }));
});

test("usage: a cache hit rate is only reported when there is something to report", () => {
  assertEqual(null, messages.cacheHitPercent(null), "no usage, no percentage");
  assertEqual(null, messages.cacheHitPercent({ input: 500 }), "no cache read, no percentage");
  assertEqual(null, messages.cacheHitPercent({ input: 0, cacheRead: 0 }), "nothing read, nothing to divide");
  assertEqual(100, messages.cacheHitPercent({ input: 0, cacheRead: 400, promptTokens: 400 }), "a fully cached prompt is 100%");
  assertEqual(100, messages.cacheHitPercent({ input: 10, cacheRead: 990, promptTokens: 100 }), "never above 100%");
});

test("usage: a duration is only shown for a positive number of seconds", () => {
  assertEqual("", messages.formatDuration(0), "no duration, no text");
  assertEqual("", messages.formatDuration(null), "a missing duration is not 0.0s");
  assertEqual("3.5s", messages.formatDuration(3.5), "seconds keep one decimal");
  assertEqual("2m5s", messages.formatDuration(125), "a long turn reads as minutes");
});

/* ---------------- paging + tool-run folding ---------------- */

test("paging: an earlier page is the turns just before the rendered window", () => {
  assertEqual(30, messages.earlierWindow(50, 20).start, "a full page moves the base back");
  assertEqual(20, messages.earlierWindow(50, 20).count, "the page size is the count");
  // The base can never go negative: indexing below 0 renders an empty turn and a turn index
  // that retry/edit would rewind the session to.
  assertEqual(0, messages.earlierWindow(5, 20).start, "a short page stops at the start");
  assertEqual(5, messages.earlierWindow(5, 20).count, "only the turns that exist are loaded");
  assertEqual(0, messages.earlierWindow(0, 20).count, "nothing left to load");
});

test("paging: prepending keeps the reader where they were", () => {
  // The inserted turns grow the content above the viewport, so the offset has to grow by the
  // same amount. The old code skipped this at the very top, which jumped the view.
  assertEqual(400, messages.scrollAfterPrepend(0, 100, 500), "at the top the offset still follows the insert");
  assertEqual(1400, messages.scrollAfterPrepend(1000, 100, 500), "mid-history the reader stays put");
  assertEqual(1000, messages.scrollAfterPrepend(1000, 500, 500), "nothing added, nothing moves");
});

test("tool runs: a short run stays open, a long one folds, a failure never hides", () => {
  const short = messages.runCollapseDecisions([{ count: 2, failed: 0 }], false);
  assertEqual(true, short[0], "two calls read better open");
  const long = messages.runCollapseDecisions([{ count: 3, failed: 0 }], false);
  assertEqual(false, long[0], "three calls fold once the turn is over");
  const failed = messages.runCollapseDecisions([{ count: 9, failed: 1 }], false);
  assertEqual(true, failed[0], "a failure keeps the group open so it is not missed");
  const expanded = messages.runCollapseDecisions([{ count: 9, failed: 0 }], true);
  assertEqual(true, expanded[0], "the expand-all preference wins");
  // A turn with a group, a paragraph and another group: both runs are decided, not just the
  // current one (the old code only looked at the last).
  const many = messages.runCollapseDecisions([{ count: 5, failed: 0 }, null, { count: 1, failed: 0 }], false);
  assertEqual(2, many.length, "null entries are skipped");
  assertEqual(false, many[0], "the earlier group folds too");
  assertEqual(true, many[1], "the later short run stays open");
});

/* ---------------- IME composition ---------------- */

const composition = await import(pathToFileURL(path.join(webDir, "composition.js")).href);

test("composition: the committed candidate is not the user pressing Enter", () => {
  assertEqual(true, composition.isComposing({ isComposing: true }), "the standard flag");
  assertEqual(true, composition.isComposing({ keyCode: 229 }), "the legacy report older browsers send");
  assertEqual(false, composition.isComposing({ isComposing: false, keyCode: 13 }), "a real Enter");
  assertEqual(false, composition.isComposing(null), "a missing event is not composing");
});

test("composition: the element remembers an open composition", () => {
  // A minimal stand-in for the input: dataset plus the two composition listeners.
  const listeners = {};
  const input = {
    dataset: {},
    addEventListener: function (name, handler) { listeners[name] = handler; }
  };
  composition.trackComposition(input);
  assert(listeners.compositionstart && listeners.compositionend, "both edges are watched");
  assertEqual(false, composition.composingNow(input, { keyCode: 13 }), "a plain Enter is not composing");
  listeners.compositionstart();
  // Enter carries no isComposing flag here: the element state is what has to stop the handler,
  // which is the case Chrome hits when the committing keydown arrives without the flag.
  assertEqual(true, composition.composingNow(input, { keyCode: 13 }), "the open composition is what decides");
  listeners.compositionend();
  assertEqual(false, composition.composingNow(input, { keyCode: 13 }), "the composition closed");
});

/* ---------------- api (session version) ---------------- */
let testAsync = async function (name, body) {
  tests++;
  try {
    await body();
    console.log("PASS  " + name);
  } catch (err) {
    failures++;
    console.log("FAIL  " + name);
    console.log("      " + (err && err.message ? err.message : err));
  }
};

const api = await import(pathToFileURL(path.join(webDir, "api.js")).href);

await testAsync("api: a named target is retried once on a conflict", async () => {
  const calls = [];
  let reloads = 0;
  globalThis.fetch = async (url, init) => {
    calls.push(JSON.parse(init.body));
    if (calls.length === 1) {
      return { ok: false, status: 409, text: async () => JSON.stringify({ error: "the session changed; reload and retry" }) };
    }
    return { ok: true, status: 200, json: async () => ({ ok: true }) };
  };
  api.setSessionVersion(7);
  api.setStaleSessionHandler(async () => { reloads++; api.setSessionVersion(9); });
  // /api/model is absolute: the retry cannot land on a different session.
  const result = await api.postSessionChange("/api/model", { model: "m" }, { retryOnConflict: true });
  assertEqual(true, result.ok, "the retry succeeds");
  assertEqual(2, calls.length, "the request is retried once");
  assertEqual(7, calls[0].version, "the version the view was built from is sent");
  assertEqual(9, calls[1].version, "the retry uses the refreshed version");
  assertEqual("m", calls[1].model, "the body is kept across the retry");
  assertEqual(1, reloads, "the view is reloaded once");
});

await testAsync("api: a session-relative change is never replayed after a conflict", async () => {
  const calls = [];
  let reloads = 0;
  globalThis.fetch = async (url, init) => {
    calls.push(JSON.parse(init.body));
    return { ok: false, status: 409, text: async () => "the session changed" };
  };
  api.setSessionVersion(4);
  api.setStaleSessionHandler(async () => { reloads++; api.setSessionVersion(11); });
  let failed = false;
  try {
    // The body is a turn count in the session the view was built from. Replaying it after the
    // reload could rewind whatever session took its place, so it must reach the caller instead.
    await api.postSessionChange("/api/session/rewind", { keepUserTurns: 0 });
  } catch (err) { failed = err.status === 409; }
  assert(failed, "the conflict is reported to the caller");
  assertEqual(1, calls.length, "no retry is issued");
  assertEqual(1, reloads, "the view is still refreshed so it is not left stale");
});

await testAsync("api: an unknown version is left out and a non-conflict is not retried", async () => {
  const calls = [];
  globalThis.fetch = async (url, init) => {
    calls.push(JSON.parse(init.body));
    return { ok: false, status: 500, text: async () => "boom" };
  };
  api.setSessionVersion(-1);
  let failed = false;
  try { await api.postSessionChange("/api/agent", { agent: "build" }, { retryOnConflict: true }); } catch (err) { failed = true; }
  assert(failed, "a 500 is reported to the caller");
  assertEqual(1, calls.length, "only a conflict is retried");
  assertEqual(undefined, calls[0].version, "an unknown version is not sent");
});

/* ---------------- theme contrast ---------------- */

const contrast = await import(pathToFileURL(path.join(here, "contrast.js")).href);

test("theme: every text token clears WCAG AA on the surface it is painted on", () => {
  const css = fs.readFileSync(path.join(webDir, "style.css"), "utf8");
  const result = contrast.auditContrast(css);
  assert(result.rows.length > 60, "the audit found the tokens and the accent variants");
  const report = result.failures.map((row) => row.label + " = " + row.ratio.toFixed(2)).join("; ");
  assertEqual(0, result.failures.length, "below 4.5:1 -> " + report);
});

test("theme: the light primary button darkens on hover instead of eating its own contrast", () => {
  const css = fs.readFileSync(path.join(webDir, "style.css"), "utf8");
  assertMatch(/\[data-theme="light"\]\s*\.btn\.primary:hover\s*\{[^}]*brightness\(0\.9\d\)/, css,
    "the light hover must darken the fill under a white label");
  assertMatch(/\.btn\.primary:hover\s*\{[^}]*brightness\(1\.0\d\)/, css,
    "the dark hover keeps brightening, because its label is dark");
});

console.log("");


async function testFirstBatch(name, body) {
  tests += 1;
  try { await body(); console.log('PASS  ' + name); }
  catch (err) { failures += 1; console.log('FAIL  ' + name); console.log('      ' + err.message); }
}

const firstBatchCommands = await import(pathToFileURL(path.join(webDir, 'commands.js')));
for (const command of ['/doctor', '/context']) {
  await testFirstBatch('readonly feature command ' + command + ' does not mutate/retry the session', async () => {
    const oldFetch = globalThis.fetch;
    const requests = [];
    const notices = [];
    globalThis.fetch = async (url, init) => {
      requests.push({ url, body: JSON.parse(init.body) });
      return { ok: true, status: 200, json: async () => ({ kind: command.slice(1), markdown: 'metadata only' }) };
    };
    try {
      const dispatch = firstBatchCommands.createDispatcher({
        showNotice(text, kind) { notices.push({ text, kind }); },
        toast() { throw new Error('Unexpected diagnostic error'); }
      });
      assertEqual(await dispatch(command), true);
      assertEqual(requests.length, 1);
      assertEqual(requests[0].url, '/api/command');
      assertEqual(requests[0].body.name, command);
      assertEqual(requests[0].body.version, undefined);
      assertEqual(notices.length, 1);
      assertEqual(notices[0].text, 'metadata only');
    } finally { globalThis.fetch = oldFetch; }
  });
}

console.log('Final tests: ' + tests + ' Failed: ' + failures);
console.log("JS tests: " + tests + "  Failed: " + failures);

const productGlass = await import(pathToFileURL(path.join(webDir, 'glass.js')));
test('glass auto uses static lightweight surfaces when browser or device is constrained', () => {
  assertEqual('lite', productGlass.resolveGlass('auto', {backdrop: false}));
  assertEqual('lite', productGlass.resolveGlass('balanced', {backdrop: true, memory: 4, cores: 8}));
  assertEqual('lite', productGlass.resolveGlass('auto', {backdrop: true, saveData: true}));
  assertEqual('off', productGlass.resolveGlass('balanced', {backdrop: true, forcedColors: true}));
  assertEqual('balanced', productGlass.resolveGlass('auto', {backdrop: true, memory: 8, cores: 8}));
});
test('glass preferences normalize and never require network or animation', () => {
  assertEqual('auto', productGlass.normalizeGlass('unknown'));
  assertEqual('lite', productGlass.resolveGlass('lite', {backdrop: true, cores: 32}));
  assertEqual('off', productGlass.resolveGlass('off', {backdrop: true}));
});

const filesModule = await import(pathToFileURL(path.join(webDir, 'files.js')));
test('files: sizes and dates format for the file panel', () => {
  assertEqual('0 B', filesModule.formatBytes(0));
  assertEqual('512 B', filesModule.formatBytes(512));
  assertEqual('1.0 KB', filesModule.formatBytes(1024));
  assertEqual('1.5 KB', filesModule.formatBytes(1536));
  assertEqual('10 KB', filesModule.formatBytes(10240));
  assertEqual('1.0 MB', filesModule.formatBytes(1048576));
  assertEqual('', filesModule.formatDate(''));
  assertEqual('', filesModule.formatDate('not-a-date'));
  assertMatch(/^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$/, filesModule.formatDate('2026-12-14T05:03:00Z'));
  assertEqual('function', typeof filesModule.createFilesPanel);
});

/* ---------------- third review: the behavioural cases the old assertions only imitated ---------------- */

test("messages: a tool event with an unknown id must not consume another card", () => {
  // R12, as behaviour: the previous assertion was a regex over the whole file, which also matched the
  // vulnerable source (Q01). What decides which card an event closes is this rule.
  const entries = [{ id: "t1", name: "read" }, { id: "t2", name: "grep" }];
  assertEqual(1, messages.pendingMatchIndex(entries, "t2", ""), "an id picks its own card");
  assertEqual(-1, messages.pendingMatchIndex(entries, "t9", ""), "an id that matches nothing matches nothing");
  assertEqual(-1, messages.pendingMatchIndex([{ id: "", name: "read" }], "t9", ""), "a card without an id is not taken by a named lookup");
  assertEqual(0, messages.pendingMatchIndex(entries, "", "read"), "without an id the name picks the card");
  assertEqual(1, messages.pendingMatchIndex(entries, "", "grep"), "the name finds the later card");
  assertEqual(0, messages.pendingMatchIndex(entries, "", "gone"), "an unknown name falls back to the oldest card");
  assertEqual(-1, messages.pendingMatchIndex([], "", ""), "an empty turn has nothing to match");
  assertEqual(-1, messages.pendingMatchIndex(null, "", ""), "a missing list matches nothing");
});

await testAsync("permission card: a failure after the card was resolved must not re-enable it", async () => {
  // R21, driven instead of read: the answer travels to the server, the server can answer the question
  // first (a timeout in another tab, a cancelled turn), and only then can the post fail. The old
  // assertion was a regex that the vulnerable source matched too (Q01).
  await withStubDom(async () => {
    const posts = [];
    const deferred = [];
    const errors = [];
    const card = permission.createPermissionCard(
      { id: "p3", tool: "bash", action: "bash", arguments: { command: "echo hi" } },
      {
        postJson: function (url, payload) {
          posts.push(payload);
          return new Promise(function (resolve, reject) { deferred.push({ resolve: resolve, reject: reject }); });
        },
        onError: function (err) { errors.push(err); }
      }
    );
    const buttons = [];
    (function walk(node) {
      (node.children || []).forEach(function (child) {
        if (child.tagName === "button") { buttons.push(child); }
        walk(child);
      });
    })(card.el);
    assert(buttons.length >= 3, "expected the three decision buttons");

    buttons[0].__click();
    assertEqual(1, posts.length, "the answer is posted once");
    assertEqual("allow", posts[0].decision, "the clicked decision is what is posted");
    assert(buttons.every(function (button) { return button.disabled; }), "the buttons lock while the answer travels");

    card.resolve({ allowed: true });
    assert(!card.isPending(), "the card is resolved");
    assert(buttons.every(function (button) { return button.disabled; }), "a resolved card stays disabled");

    deferred[0].reject(new Error("the server is gone"));
    await tick();
    assert(buttons.every(function (button) { return button.disabled; }), "a late failure must not re-enable a resolved card");
    assertEqual(0, errors.length, "a resolved card must not report a retryable failure");

    buttons[1].__click();
    assertEqual(1, posts.length, "a locked card must not post twice");

    // The contrast, so the guard is not simply "never re-enable": an *unresolved* card whose post fails
    // has to stay retryable.
    let retryReject = null;
    const retry = permission.createPermissionCard(
      { id: "p4", tool: "bash", action: "bash" },
      { postJson: function () { return new Promise(function (resolve, reject) { retryReject = reject; }); } }
    );
    const retryButtons = [];
    (function walk(node) {
      (node.children || []).forEach(function (child) {
        if (child.tagName === "button") { retryButtons.push(child); }
        walk(child);
      });
    })(retry.el);
    retryButtons[0].__click();
    assert(retryButtons.every(function (button) { return button.disabled; }), "locked while the answer travels");
    retryReject(new Error("no server"));
    await tick();
    assert(retryButtons.every(function (button) { return !button.disabled; }), "an unanswered card the server refused has to be retryable");
    assert(retry.isPending(), "and it is still pending");
  });
});

await testAsync("composer: a send while an attachment is still being read is refused, not silently emptied (T12)", async () => {
  // T12: addFiles reserves the budget before the read and pushes the image only afterwards, while submit
  // looked at busy and the already-attached images only - so sending during a read posted the message
  // without the image and left it behind for the next one.
  await withStubDom(async () => {
    const reader = installDeferredFileReader();
    const harness = makeComposerHarness();
    try {
      harness.addFiles([imageFile("b.png", 2048)]);
      assertEqual(1, reader.reads.length, "the read started");
      harness.input.value = "look at this";

      assertEqual(false, harness.composer.submit(), "send has to refuse while an attachment is still being read");
      assertEqual(0, harness.sent.length, "nothing may be sent without the attachment");
      assertEqual("toast.imagePending", harness.toasts[harness.toasts.length - 1].key, "the user has to be told why");
      assertEqual("look at this", harness.input.value, "and the text has to stay in the composer");

      // The read finishes: the image belongs to *this* message, and sending now carries it.
      reader.reads[0].finish("data:image/png;base64,AAAA");
      await tick();
      assert(harness.composer.hasImages(), "the image attaches once its read finishes");
      assertEqual(true, harness.composer.submit(), "send works once the attachment is ready");
      assertEqual(1, harness.sent.length, "the message goes out");
      assertEqual(1, harness.sent[0].images.length, "with the image it was waiting for");
    } finally {
      reader.restore();
      harness.restoreWindow();
    }
  });
});

await testAsync("composer: a failed send does not restore over an attachment still being read (T13)", async () => {
  // T13: the failure path restored the previous payload whenever no image was attached yet, and an
  // in-flight read has an empty image list - so the restored payload and the image that finished later
  // could both be attached, past the request budget the reservation was supposed to protect.
  await withStubDom(async () => {
    const reader = installDeferredFileReader();
    let fail = null;
    const harness = makeComposerHarness({
      onSend: function () { return new Promise(function (resolve, reject) { fail = { resolve: resolve, reject: reject }; }); }
    });
    try {
      // Each image has to fit the per-message budget on its own (4 MiB of characters minus a reserve),
      // while the two together do not: that is the overflow the reservation exists to prevent.
      harness.addFiles([imageFile("a.png", 2500 * 1024)]);
      reader.reads[0].finish("data:image/png;base64,AAAA");
      await tick();
      assert(harness.composer.hasImages(), "A is attached");

      harness.input.value = "A text";
      assertEqual(true, harness.composer.submit(), "A is sent");
      assertEqual(1, harness.sent.length);
      assert(!harness.composer.hasImages(), "the composer is emptied optimistically");

      // While the send is failing, the user attaches B; its read is still in flight. Both fit the budget
      // on their own - together they do not, which is what the reservation exists to prevent.
      harness.addFiles([imageFile("b.png", 2 * 1024 * 1024)]);
      assertEqual(2, reader.reads.length, "B is being read");

      fail.reject(new Error("the server is gone"));
      await tick();
      assert(!harness.composer.hasImages(), "the failed payload must not be restored while B is being read");

      reader.reads[1].finish("data:image/png;base64,BBBB");
      await tick();
      assertEqual("A text", harness.input.value, "the text of the failed send is restored");
      assert(harness.composer.hasImages(), "the image that finished belongs to the composer");
      assertEqual(true, harness.composer.submit(), "the recovered draft can be sent");
      assertEqual(2, harness.sent.length, "and it goes out");
      assertEqual(1, harness.sent[1].images.length, "exactly the attachment that finished travels, not the failed one on top of it");
      assertEqual("b.png", harness.sent[1].images[0].name, "the image is the one that was still being read");
      assert(composer.bodyFits(composer.buildChatBody("A text", harness.sent[1].images)), "the recovered draft fits the request budget");
    } finally {
      reader.restore();
      harness.restoreWindow();
    }
  });
});

test("i18n: every key the web code asks for exists in the dictionary", () => {
  // T10: a de-duplication pass dropped files.title while index.html still referenced it, and nothing
  // noticed. Q02: this test used to read only the .js files, so it could not have noticed either -
  // files.title is referenced *only* from index.html (52 of the 61 keys used by the page are), which
  // means the original regression was outside the scan. The keys now come from the HTML attributes and
  // from the JS literals alike.
  const missing = [];
  let checked = 0;
  function check(key, where) {
    checked++;
    // t() returns the key itself when it is missing, which is exactly the failure being looked for.
    if (i18n.t(key) === key) { missing.push(where + ": " + key); }
  }

  const htmlFiles = fs.readdirSync(webDir).filter(function (name) { return name.endsWith(".html"); });
  htmlFiles.forEach(function (name) {
    const source = fs.readFileSync(path.join(webDir, name), "utf8");
    ["data-i18n", "data-i18n-title", "data-i18n-ph"].forEach(function (attribute) {
      const pattern = new RegExp(attribute + '="([^"]+)"', "g");
      let match = pattern.exec(source);
      while (match) { check(match[1], name + " " + attribute); match = pattern.exec(source); }
    });
  });
  assert(htmlFiles.length >= 1 && checked >= 40, "the scan has to cover the page markup, found " + checked);

  const jsFiles = fs.readdirSync(webDir).filter(function (name) { return name.endsWith(".js"); });
  jsFiles.forEach(function (name) {
    const source = fs.readFileSync(path.join(webDir, name), "utf8");
    // A key that is immediately concatenated ("tab." + name) is a prefix, not a key; everything else
    // is a literal and has to resolve, arguments or not.
    const pattern = /(?:^|[^A-Za-z0-9_.])t\(\s*"([^"]+)"\s*(\)|,)/g;
    let match = pattern.exec(source);
    while (match) {
      check(match[1], name);
      match = pattern.exec(source);
    }
  });

  assert(checked >= 140, "the scan has to find the call sites, found " + checked);
  assertEqual(0, missing.length, "missing keys: " + missing.join(", "));
});

function collectModuleImportIssues(source, namespaces, name) {
  const exportsByTarget = Object.create(null);
  namespaces.forEach(function (ns, target) { exportsByTarget[target] = Object.keys(ns); });
  const input = JSON.stringify({ source: source, name: name, exportsByTarget: exportsByTarget });
  // CI explicitly pins Node 22. VM linking validates named/default, side-effect,
  // and re-export dependencies without executing app.js; comments and string literals are not imports.
  const program = "import fs from \"node:fs\";\nimport { SourceTextModule, SyntheticModule } from \"node:vm\";\nconst input = JSON.parse(fs.readFileSync(0, \"utf8\"));\nconst errors = [];\ntry {\n  const root = new SourceTextModule(input.source, { identifier: input.name });\n  const cache = new Map();\n  await root.link(function (specifier) {\n    let target = specifier;\n    if (specifier.startsWith(\".\")) {\n      const resolved = new URL(specifier, \"file:///topt/web/\");\n      const prefix = \"/topt/web/\";\n      if (resolved.pathname.startsWith(prefix)) { target = decodeURIComponent(resolved.pathname.slice(prefix.length)); }\n    }\n    if (!Object.prototype.hasOwnProperty.call(input.exportsByTarget, target)) {\n      throw new Error(\"imports a missing or unloadable module \" + target);\n    }\n    if (!cache.has(target)) {\n      // Link names only: do not evaluate app.js or run code from the source being checked.\n      cache.set(target, new SyntheticModule(input.exportsByTarget[target], function () {}));\n    }\n    return cache.get(target);\n  });\n} catch (err) { errors.push(String(err.message || err)); }\nprocess.stdout.write(JSON.stringify(errors));";
  try {
    const output = execFileSync(process.execPath,
      ["--experimental-vm-modules", "--input-type=module", "--eval", program],
      { input: input, encoding: "utf8", stdio: ["pipe", "pipe", "pipe"], timeout: 10000 });
    return JSON.parse(output).map(function (message) { return name + " " + message; });
  } catch (err) {
    return [name + " module-link check failed: " + String(err.message || err).split("\n")[0]];
  }
}

test("module guard: app bootstrap cannot import a missing target", () => {
  const ns = new Map([["known.js", {known: function () {}}]]);
  assertEqual(1, collectModuleImportIssues('import { absent } from "./missing.js";', ns, "app.js").length);
  assertEqual(1, collectModuleImportIssues("import { absent } from './missing.js';", ns, "app.js").length);
  assertEqual(1, collectModuleImportIssues('import * as missing from "./missing.js";', ns, "app.js").length);
});

test("module guard: exports, aliases and default imports are checked", () => {
  const ns = new Map([["known.js", {known: function () {}}]]);
  assertEqual(0, collectModuleImportIssues('import { known as local } from "./known.js";', ns, "app.js").length);
  assertEqual(0, collectModuleImportIssues('import { known } from "./known.js?version=1";', ns, "app.js").length);
  assertEqual(1, collectModuleImportIssues('import { absent } from "./known.js";', ns, "app.js").length);
  assertEqual(1, collectModuleImportIssues('import missingDefault from "./known.js";', ns, "app.js").length);
});

test("module guard: side-effect and re-export dependencies must exist", () => {
  const ns = new Map([["known.js", {known: function () {}}]]);
  assertEqual(1, collectModuleImportIssues('import "./missing.js";', ns, "app.js").length);
  assertEqual(1, collectModuleImportIssues("import './missing.js';", ns, "app.js").length);
  assertEqual(0, collectModuleImportIssues('import "./known.js";', ns, "app.js").length);
  assertEqual(1, collectModuleImportIssues('export { ghost } from "./missing.js";', ns, "app.js").length);
});

test("module guard: comments and strings are not static imports", () => {
  const ns = new Map([["known.js", {known: function () {}}]]);
  const source = '/* import { ghost } from "./missing.js"; */\n' +
    'const example = \'import { ghost } from "./missing.js";\';\n' +
    'const lazy = () => import("./missing.js");\n' +
    'import { known } from "./known.js";';
  assertEqual(0, collectModuleImportIssues(source, ns, "app.js").length);
});

await testAsync("web modules: every source file parses, and every import resolves", async () => {
  // A nested export (or any other syntax error) breaks the whole UI: the browser refuses the module and
  // nothing renders. messages.js was shipped like that in one round and this test is what caught it.
  //
  // It has to be testAsync, not test: the synchronous helper calls the body and prints PASS without
  // waiting, so the promise below settled only after the run had already been declared green - the case
  // could not fail, only crash the process with an unhandled rejection.
  const saved = { window: globalThis.window, document: globalThis.document };
  globalThis.window = { addEventListener: function () {}, matchMedia: function () { return { matches: false, addEventListener: function () {} }; } };
  globalThis.document = { createElement: createStubElement, addEventListener: function () {}, getElementById: function () { return createStubElement("div"); }, querySelector: function () { return null; }, querySelectorAll: function () { return []; }, documentElement: { setAttribute: function () {} } };
  const broken = [];
  const names = fs.readdirSync(webDir).filter(function (name) { return name.endsWith(".js"); });
  try {
    // A parse check first, so a syntax error is reported as one instead of as whatever the import of a
    // module that needs a real DOM happens to say.
    names.forEach(function (name) {
      try { execFileSync(process.execPath, ["--check", path.join(webDir, name)], { stdio: "pipe" }); }
      catch (err) { broken.push(name + ": syntax check failed"); }
    });

    // app.js is the UI bootstrap: importing it connects the SSE stream, so it needs a browser and is
    // not imported here - its imports are resolved below instead, which is the part that actually
    // breaks when a module's exports are renamed.
    const namespaces = new Map();
    await Promise.all(names.map(function (name) {
      if (name === "app.js") { return Promise.resolve(); }
      const url = pathToFileURL(path.join(webDir, name)).href + "?import-check=" + Date.now();
      return import(url).then(function (ns) { namespaces.set(name, ns); },
        function (err) { broken.push(name + ": " + String(err.message).split("\n")[0]); });
    }));

    names.forEach(function (name) {
      const source = fs.readFileSync(path.join(webDir, name), "utf8");
      broken.push(...collectModuleImportIssues(source, namespaces, name));
    });

    assertEqual(0, broken.length, "modules that do not parse, import or resolve: " + broken.join("; "));
    assert(names.length >= 14, "the scan has to cover the web sources");
    assert(namespaces.size >= 14, "every module but app.js has to be imported, got " + namespaces.size);
  }
  finally {
    globalThis.window = saved.window;
    globalThis.document = saved.document;
  }
});

const auditRegression = await import(pathToFileURL(path.join(here, "audit-regression.mjs")).href);
const auditRows = await auditRegression.runAuditTests();
auditRows.forEach(function (row) {
  tests++;
  if (!row.ok) { failures++; }
  console.log((row.ok ? "PASS  " : "FAIL  ") + row.name + (row.error ? ": " + row.error : ""));
});

const review4Regression = await import("./review4-regression.mjs");
const review4Rows = await review4Regression.runReview4Tests();
review4Rows.forEach(function (row) {
  tests++;
  if (!row.ok) { failures++; }
  console.log((row.ok ? "PASS  " : "FAIL  ") + row.name + (row.error ? ": " + row.error : ""));
});
console.log('Final JS tests: '+tests+' Failed: '+failures);
process.exit(failures === 0 ? 0 : 1);
