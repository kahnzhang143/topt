// Zero-dependency test runner for the frontend modules that do not need a DOM.
// Usage: node tests/js/run-js-tests.mjs
import path from "path";
import fs from "fs";
import { fileURLToPath, pathToFileURL } from "url";

const here = path.dirname(fileURLToPath(import.meta.url));
const webDir = path.resolve(here, "..", "..", "src", "Web");

const markdown = await import(pathToFileURL(path.join(webDir, "markdown.js")).href);
const i18n = await import(pathToFileURL(path.join(webDir, "i18n.js")).href);
const icons = await import(pathToFileURL(path.join(webDir, "icons.js")).href);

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

console.log("");
console.log("JS tests: " + tests + "  Failed: " + failures);
process.exit(failures === 0 ? 0 : 1);
