// Ask-user cards. The server keeps the question tool blocked until an answer is
// posted, so a card stays interactive until it is answered, skipped or cancelled.
import { postJson } from "./api.js";
import { t } from "./i18n.js";
import { toolIconMarkup } from "./icons.js";
import { trackComposition, composingNow } from "./composition.js";

export function createQuestionCard(spec, hooks) {
  const events = hooks || {};
  // The network call is injectable so the pending/answered interaction can be driven with a deferred
  // fake instead of only asserted from the source.
  const post = events.postJson || postJson;
  const id = String(spec.id || "");
  const questions = Array.isArray(spec.questions) ? spec.questions : [];
  const answers = questions.map(function () { return { selected: [], text: "" }; });
  const sections = [];
  let locked = false;
  // An answer is in flight. Without this, `locked` only became true once the server answered, so
  // Enter (or the submit button) pressed again during the round trip sent the answer twice.
  let pending = false;

  const el = document.createElement("div");
  el.className = "question-card";
  if (id) { el.setAttribute("data-id", id); }

  const head = document.createElement("div");
  head.className = "question-head";
  const icon = document.createElement("span");
  icon.className = "question-icon";
  icon.innerHTML = toolIconMarkup("question", 15);
  const title = document.createElement("span");
  title.className = "question-title";
  title.textContent = t("question.title");
  head.appendChild(icon);
  head.appendChild(title);
  el.appendChild(head);

  const body = document.createElement("div");
  body.className = "question-body";
  el.appendChild(body);

  const items = document.createElement("div");
  items.className = "question-items";
  body.appendChild(items);

  questions.forEach(function (question, index) {
    const item = document.createElement("div");
    item.className = "question-item";

    const meta = document.createElement("div");
    meta.className = "question-meta";
    if (question.header) {
      const badge = document.createElement("span");
      badge.className = "chip";
      badge.textContent = String(question.header);
      meta.appendChild(badge);
    }
    if (question.multiple) {
      const hint = document.createElement("span");
      hint.className = "chip";
      hint.textContent = t("question.multiple");
      meta.appendChild(hint);
    }
    if (meta.childNodes.length) { item.appendChild(meta); }

    const text = document.createElement("p");
    text.className = "question-text";
    text.textContent = String(question.question || "");
    item.appendChild(text);

    const options = Array.isArray(question.options) ? question.options : [];
    const buttons = [];
    if (options.length) {
      const list = document.createElement("div");
      list.className = "question-options";
      options.forEach(function (option, optionIndex) {
        const button = document.createElement("button");
        button.type = "button";
        button.className = "question-option";
        button.setAttribute("aria-pressed", "false");

        const mark = document.createElement("span");
        mark.className = "question-mark";
        const label = document.createElement("span");
        label.className = "question-option-label";
        label.textContent = String(option.label || "");
        button.appendChild(mark);
        button.appendChild(label);

        if (option.description) {
          const description = document.createElement("span");
          description.className = "question-option-desc";
          description.textContent = String(option.description);
          button.appendChild(description);
        }

        button.addEventListener("click", function () {
          if (locked || pending) { return; }
          toggle(index, optionIndex);
        });
        list.appendChild(button);
        buttons.push(button);
      });
      item.appendChild(list);
    }

    let input = null;
    if (question.allowCustom !== false) {
      input = document.createElement("input");
      input.type = "text";
      input.className = "input question-input";
      input.placeholder = t("question.custom");
      input.addEventListener("input", function () { answers[index].text = input.value; });
      trackComposition(input);
      input.addEventListener("keydown", function (event) {
        // Enter during an IME composition commits the candidate, it does not submit the answer.
        if (composingNow(input, event)) { return; }
        if (event.key === "Enter" && !event.shiftKey) {
          event.preventDefault();
          send();
        }
      });
      item.appendChild(input);
    }

    items.appendChild(item);
    sections.push({ buttons: buttons, input: input });
  });

  const actions = document.createElement("div");
  actions.className = "question-actions";

  const submit = document.createElement("button");
  submit.type = "button";
  submit.className = "btn primary small";
  submit.textContent = t("question.submit");
  submit.addEventListener("click", send);

  const skip = document.createElement("button");
  skip.type = "button";
  skip.className = "btn ghost small";
  skip.textContent = t("question.skip");
  skip.addEventListener("click", cancel);

  actions.appendChild(submit);
  actions.appendChild(skip);
  body.appendChild(actions);

  function paint() {
    sections.forEach(function (section, index) {
      section.buttons.forEach(function (button, optionIndex) {
        const on = answers[index].selected.indexOf(optionIndex) >= 0;
        button.classList.toggle("selected", on);
        button.setAttribute("aria-pressed", on ? "true" : "false");
      });
    });
  }

  function toggle(questionIndex, optionIndex) {
    const question = questions[questionIndex] || {};
    const answer = answers[questionIndex];
    const at = answer.selected.indexOf(optionIndex);
    if (question.multiple) {
      if (at >= 0) { answer.selected.splice(at, 1); } else { answer.selected.push(optionIndex); }
    }
    else {
      answer.selected = at >= 0 ? [] : [optionIndex];
    }
    paint();
  }

  function freeze(text, state) {
    locked = true;
    pending = false;
    el.classList.add("resolved");
    if (state) { el.classList.add(state); }
    sections.forEach(function (section) {
      section.buttons.forEach(function (button) { button.disabled = true; });
      if (section.input) { section.input.disabled = true; }
    });
    submit.disabled = true;
    skip.disabled = true;
    if (text) {
      const note = document.createElement("div");
      note.className = "question-note";
      note.textContent = text;
      actions.innerHTML = "";
      actions.appendChild(note);
    }
  }

  // The summary is built from the answers that were actually *submitted*, not from the live editing
  // state: the card stays mounted while the answer travels, so a later edit (or a programmatic one)
  // used to change the note after the fact and the transcript disagreed with what the server got.
  function summaryText(snapshot) {
    const parts = questions.map(function (question, index) {
      const chosen = snapshot[index].selected.map(function (optionIndex) {
        const option = (question.options || [])[optionIndex];
        return option && option.label ? String(option.label) : "";
      }).filter(function (value) { return value; });
      if (snapshot[index].text) { chosen.push(snapshot[index].text); }
      return chosen.length ? chosen.join(" / ") : t("question.skipped");
    });
    return t("question.answered") + "  " + parts.join(" · ");
  }

  function setPending(value) {
    pending = value;
    sections.forEach(function (section) {
      section.buttons.forEach(function (button) { button.disabled = value; });
      if (section.input) { section.input.disabled = value; }
    });
    submit.disabled = value;
    skip.disabled = value;
  }

  function send() {
    if (locked || pending) { return; }
    const payload = {
      id: id,
      answers: answers.map(function (answer) {
        return { selected: answer.selected.slice(), text: answer.text };
      })
    };
    const summary = summaryText(payload.answers);
    setPending(true);
    // The call itself is deferred into a promise: if the transport threw synchronously the exception
    // used to escape send() and left every control disabled with no way back.
    Promise.resolve().then(function () { return post("/api/question", payload); }).then(function () {
      // A card the server already resolved (turn stopped or timed out) keeps its own note.
      if (locked) { return; }
      freeze(summary, "answered");
    }).catch(function (err) {
      if (locked) { return; }
      setPending(false);
      if (events.onError) { events.onError(err); }
    });
  }

  function cancel() {
    if (locked || pending) { return; }
    setPending(true);
    Promise.resolve().then(function () { return post("/api/question", { id: id, cancelled: true }); }).then(function () {
      if (locked) { return; }
      freeze(t("question.skipped"), "skipped");
    }).catch(function (err) {
      if (locked) { return; }
      setPending(false);
      if (events.onError) { events.onError(err); }
    });
  }

  // Called when the server closes the round on its own: turn stopped or timed out.
  function resolve(info) {
    if (locked) { return; }
    const detail = info || {};
    if (detail.timedOut) { freeze(t("question.timeout"), "skipped"); }
    else if (detail.cancelled) { freeze(t("question.skipped"), "skipped"); }
    else { freeze(t("question.answered"), "answered"); }
  }

  paint();

  return {
    id: id,
    el: el,
    resolve: resolve,
    isLocked: function () { return locked; }
  };
}
