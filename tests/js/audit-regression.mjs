// Regression cases for the fifth review. The runner drives this module and counts every row, so a
// failing case is reported where the other JS cases are.
//
// The point of these cases is that they fail on the pre-fix source: the fourth review's two "DOM"
// assertions were full-file regexes that also matched the vulnerable code, and the web-module test in
// the runner was awaited by nobody (see run-js-tests.mjs). Everything below drives the real modules.
import * as icons from "../../src/Web/icons.js";
import * as question from "../../src/Web/question.js";
import * as i18n from "../../src/Web/i18n.js";

export async function runAuditTests() {
  const rows = [];
  function assert(ok, message) { if (!ok) { throw new Error(message); } }
  async function check(name, body) {
    try { await body(); rows.push({ name: name, ok: true }); }
    catch (err) { rows.push({ name: name, ok: false, error: String(err && err.message ? err.message : err) }); }
  }
  // Lets a chain of microtasks settle: the cards deliberately defer their network call by one turn.
  const tick = async function () { for (let i = 0; i < 8; i++) { await Promise.resolve(); } };

  await check("icons: an inherited name in the path map uses the fallback", function () {
    // PATHS inherits from Object.prototype, so name="constructor" used to return the Object
    // constructor and `paths.map` threw.
    const fallback = icons.iconMarkup("wrench", 16);
    ["constructor", "toString", "__proto__", "hasOwnProperty", "valueOf"].forEach(function (name) {
      assert(icons.iconMarkup(name, 16) === fallback, name + " must fall back");
    });
  });

  await check("icons: an inherited tool name never escapes the mapping", function () {
    ["constructor", "__proto__", "hasOwnProperty", "toString"].forEach(function (name) {
      assert(icons.toolIconName(name) === "wrench", name + " must map to the fallback");
      assert(String(icons.toolIconMarkup(name, 16)).indexOf("<svg") >= 0, name + " must still render");
    });
    assert(icons.toolIconName("READ") === "file", "a known tool still maps");
    assert(icons.toolIconName("") === "wrench", "an empty name maps to the fallback");
  });

  await check("icons: only a finite positive size is interpolated", function () {
    // The size lands inside width="..." unescaped.
    ['16" onload="alert(1)', "16\" onmouseover=\"x", NaN, Infinity, -1, 0, 4096, undefined, null].forEach(function (size) {
      const svg = icons.iconMarkup("file", size);
      assert(svg.indexOf('width="16"') >= 0, "an invalid size must default: " + String(size));
      assert(svg.indexOf("onload") < 0 && svg.indexOf("onmouseover") < 0, "attribute injection: " + String(size));
    });
    assert(icons.iconMarkup("file", 24).indexOf('width="24"') >= 0, "a valid size is kept");
    assert(icons.iconMarkup("file", "18").indexOf('width="18"') >= 0, "a numeric string is kept");
  });

  const savedDocument = globalThis.document;
  function node(tag) {
    const attrs = Object.create(null), listeners = Object.create(null), classes = new Set();
    return {
      tagName: tag, children: [], dataset: {}, disabled: false, value: "", textContent: "", innerHTML: "", className: "",
      get childNodes() { return this.children; },
      appendChild(child) { this.children.push(child); return child; },
      setAttribute(key, value) { attrs[key] = String(value); },
      getAttribute(key) { return Object.prototype.hasOwnProperty.call(attrs, key) ? attrs[key] : null; },
      hasAttribute(key) { return Object.prototype.hasOwnProperty.call(attrs, key); },
      addEventListener(key, fn) { listeners[key] = fn; },
      fire(key, event) { if (listeners[key]) { listeners[key](event || {}); } },
      classList: {
        add(key) { classes.add(key); },
        remove(key) { classes.delete(key); },
        contains(key) { return classes.has(key); },
        toggle(key, on) { if (on) { classes.add(key); } else { classes.delete(key); } }
      }
    };
  }
  function descendants(root, tag) {
    return root.children.reduce(function (all, child) {
      return all.concat(child.tagName === tag ? [child] : [], descendants(child, tag));
    }, []);
  }
  function notesOf(card) {
    return descendants(card.el, "div").filter(function (item) { return item.className === "question-note"; });
  }
  function harness() {
    const calls = [], errors = [];
    let succeed, fail;
    const spec = { id: "q-review", questions: [{ question: "Choose", options: [{ label: "A" }, { label: "B" }] }] };
    function post(url, body) {
      calls.push(JSON.parse(JSON.stringify(body)));
      return new Promise(function (resolve, reject) { succeed = resolve; fail = reject; });
    }
    const card = question.createQuestionCard(spec, { postJson: post, onError(err) { errors.push(err); } });
    const buttons = descendants(card.el, "button");
    const inputs = descendants(card.el, "input");
    assert(buttons.length === 4, "expected the two option buttons plus submit and skip");
    assert(inputs.length === 1, "expected the free-text input");
    return {
      card: card, calls: calls, errors: errors, buttons: buttons, inputs: inputs,
      succeed() { succeed({ ok: true }); },
      fail() { fail(new Error("network error")); }
    };
  }

  try {
    globalThis.document = { createElement: node, documentElement: { setAttribute() {} } };

    await check("question: a repeated Enter cannot submit twice", async function () {
      const h = harness();
      h.inputs[0].value = "original";
      h.inputs[0].fire("input");
      h.inputs[0].fire("keydown", { key: "Enter", preventDefault() {} });
      h.inputs[0].fire("keydown", { key: "Enter", preventDefault() {} });
      h.buttons[2].fire("click");
      await tick();
      assert(h.calls.length === 1, "exactly one request, got " + h.calls.length);
      assert(h.inputs[0].disabled && h.buttons.every(function (b) { return b.disabled; }), "every control is frozen while the answer is in flight");
      h.succeed();
      await tick();
      assert(h.card.isLocked(), "a success resolves the card");
      assert(notesOf(h.card).length === 1, "one note");
    });

    await check("question: the note describes what was submitted, not what is on screen", async function () {
      const h = harness();
      h.inputs[0].value = "original";
      h.inputs[0].fire("input");
      h.buttons[2].fire("click");
      await tick();
      assert(h.calls[0].answers[0].text === "original", "the request carries the current answer");
      // An edit that lands while the answer travels (a script, or the input being re-enabled by a
      // later fix) must not change the note: the request is what the server acted on.
      h.inputs[0].value = "later";
      h.inputs[0].fire("input");
      h.succeed();
      await tick();
      const notes = notesOf(h.card);
      assert(notes.length === 1, "one note");
      assert(String(notes[0].textContent).indexOf("original") >= 0, "the note keeps the submitted answer: " + notes[0].textContent);
      assert(String(notes[0].textContent).indexOf("later") < 0, "the note must not mention a later edit");
    });

    await check("question: a late rejection cannot reopen a resolved card", async function () {
      const h = harness();
      h.buttons[2].fire("click");
      await tick();
      h.card.resolve({ cancelled: true });
      h.fail();
      await tick();
      assert(h.card.isLocked(), "the card stays resolved");
      assert(h.inputs[0].disabled && h.buttons.every(function (b) { return b.disabled; }), "the controls stay disabled");
      assert(h.errors.length === 0, "an obsolete failure is not reported as a retryable error");
    });

    await check("question: a late success cannot resolve the card twice", async function () {
      const h = harness();
      h.buttons[2].fire("click");
      await tick();
      h.card.resolve({ timedOut: true });
      h.succeed();
      await tick();
      assert(notesOf(h.card).length === 1, "one resolution only, got " + notesOf(h.card).length);
      assert(String(notesOf(h.card)[0].textContent) === i18n.t("question.timeout"), "the first resolution is the one that sticks");
    });

    await check("question: a failed answer is retryable", async function () {
      const h = harness();
      h.buttons[3].fire("click");
      await tick();
      h.fail();
      await tick();
      assert(!h.card.isLocked(), "the card is not resolved by a failure");
      assert(!h.inputs[0].disabled, "the controls come back");
      h.buttons[3].fire("click");
      await tick();
      assert(h.calls.length === 2, "the retry is sent");
      h.succeed();
      await tick();
      assert(h.card.isLocked() && notesOf(h.card).length === 1, "the retry resolves the card once");
    });

    await check("question: a transport that throws synchronously leaves the card usable", async function () {
      // send() used to call the transport directly, so a synchronous throw escaped it and every
      // control stayed disabled with no way back.
      const errors = [];
      const card = question.createQuestionCard(
        { id: "q-throw", questions: [{ question: "C", options: [{ label: "X" }] }] },
        { postJson: function () { throw new Error("no transport"); }, onError(err) { errors.push(err); } }
      );
      const controls = descendants(card.el, "button");
      const inputs = descendants(card.el, "input");
      controls[controls.length - 1].fire("click");
      await tick();
      assert(!card.isLocked(), "a synchronous throw must not resolve the card");
      assert(!inputs[0].disabled && controls.every(function (b) { return !b.disabled; }), "the controls have to come back");
      assert(errors.length === 1, "the failure is reported once, got " + errors.length);
    });

    await check("i18n: a generated aria label follows the language", function () {
      const el = node("button");
      el.setAttribute("data-i18n-title", "action.stop");
      const root = { querySelectorAll(sel) { return sel === "[data-i18n-title]" ? [el] : []; } };
      i18n.setLang("zh");
      i18n.applyI18n(root);
      const zh = el.getAttribute("aria-label");
      i18n.setLang("en");
      i18n.applyI18n(root);
      const en = el.getAttribute("aria-label");
      assert(zh !== en, "the label has to change with the language");
      assert(en === i18n.t("action.stop"), "the label matches the translated title: " + en);
      assert(el.getAttribute("title") === i18n.t("action.stop"), "the title follows too");
    });

    await check("i18n: a label the caller set is never overwritten", function () {
      const el = node("button");
      el.setAttribute("data-i18n-title", "action.stop");
      el.setAttribute("aria-label", "custom");
      const root = { querySelectorAll(sel) { return sel === "[data-i18n-title]" ? [el] : []; } };
      i18n.setLang("en");
      i18n.applyI18n(root);
      i18n.setLang("zh");
      i18n.applyI18n(root);
      assert(el.getAttribute("aria-label") === "custom", "a custom label is kept");

      // And a label changed by someone else after we generated one is adopted as theirs.
      const second = node("button");
      second.setAttribute("data-i18n-title", "action.stop");
      const root2 = { querySelectorAll(sel) { return sel === "[data-i18n-title]" ? [second] : []; } };
      i18n.applyI18n(root2);
      second.setAttribute("aria-label", "override");
      i18n.setLang("en");
      i18n.applyI18n(root2);
      assert(second.getAttribute("aria-label") === "override", "an external override is kept");
    });
  }
  finally {
    globalThis.document = savedDocument;
    i18n.setLang("zh");
  }
  return rows;
}
