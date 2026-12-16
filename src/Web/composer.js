// Composer: autosize, send/stop, slash + @file palettes and image attachments.
import { iconMarkup } from "./icons.js";
import { t } from "./i18n.js";
import { getJson } from "./api.js";
import { matchCommands } from "./commands.js";
import { trackComposition, composingNow } from "./composition.js";

// The server reads the JSON body with a 4 MiB character budget (Read-OcWebJsonBody's MaxChars
// default in src/Core/WebServer.ps1). A data URL carries the file as base64 - about 4 characters per
// 3 bytes - plus a JSON envelope, so a 5 MiB image was accepted here and could never be sent: the
// composer showed a successful attachment and the request came back 413 (B22). The per-image limit
// and the running total are both derived from that same budget.
const MAX_BODY_CHARS = 4 * 1024 * 1024;
const BODY_RESERVE_CHARS = 128 * 1024;
const MAX_IMAGE_BYTES = Math.floor(((MAX_BODY_CHARS - BODY_RESERVE_CHARS - 64) / 4) * 3);

// Exported so the budget arithmetic is testable without a DOM.
export function imageRequestChars(bytes) {
  return Math.ceil(bytes / 3) * 4 + 64;
}

export function imageBudget() {
  return { maxBodyChars: MAX_BODY_CHARS, reserveChars: BODY_RESERVE_CHARS, maxImageBytes: MAX_IMAGE_BYTES };
}

// The body the client actually posts, built in one place so the budget can be checked against the
// exact object that gets sent rather than an estimate of it (R09). app.js imports this, so the two
// cannot drift.
export function buildChatBody(text, images) {
  const body = { text: text };
  if (images && images.length) {
    body.images = images.map(function (image) {
      return { name: image.name, mediaType: image.mediaType, data: image.data };
    });
  }
  return body;
}

export function bodyChars(body) {
  try { return JSON.stringify(body).length; } catch (err) { return Number.MAX_SAFE_INTEGER; }
}

export function bodyFits(body) {
  return bodyChars(body) <= MAX_BODY_CHARS;
}

const IMAGE_TYPES = ["image/png", "image/jpeg", "image/gif", "image/webp"];

function readAsDataUrl(file) {
  return new Promise(function (resolve, reject) {
    const reader = new FileReader();
    reader.onload = function () { resolve(String(reader.result || "")); };
    reader.onerror = function () { reject(new Error("read failed")); };
    reader.readAsDataURL(file);
  });
}

// The token the caret sits inside: a slash command (never quoted) or an @file reference, which may
// be quoted so the path can contain spaces. Shared by the palette lookup and the replacement so the
// two cannot disagree, and exported as a pure function so both cases are testable without a DOM.
// `start` is the index of the @ that a replacement has to overwrite.
export function parseComposerToken(value, caret) {
  const before = value.slice(0, caret);
  const slash = before.match(/^\s*\/([^\s]*)$/);
  if (slash) { return { kind: "command", query: slash[1] }; }
  const quoted = before.match(/(?:^|\s)@(")([^"]*)$/);
  if (quoted) { return { kind: "file", query: quoted[2], start: before.length - quoted[2].length - 2, quoted: true }; }
  const plain = before.match(/(?:^|\s)@([^\s@"]*)$/);
  if (plain) { return { kind: "file", query: plain[1], start: before.length - plain[1].length - 1, quoted: false }; }
  return null;
}

export function createComposer(options) {
  const input = options.input;
  const sendBtn = options.sendBtn;
  const cancelBtn = options.cancelBtn;
  const attachBtn = options.attachBtn;
  const attachInput = options.attachInput;
  const attachmentsEl = options.attachmentsEl;
  const palette = options.palette;
  const toast = options.toast;
  const onSend = options.onSend;
  const onLine = options.onLine;
  const onCancel = options.onCancel;

  let images = [];
  let fileItems = [];
  let fileTimer = null;
  // A monotonically increasing request id rather than Date.now(): two requests within the same
  // millisecond compare equal, so a stale answer could be mistaken for the current one (the review's
  // boundary case after the blur invalidation above).
  let fileSeq = 0;
  let busy = false;
  // Characters reserved by attachments that are still being read. Several entry points (paste,
  // drop, the file picker) can run at once, and each one would otherwise check the budget against
  // the same `images` snapshot and all pass, so the total could exceed the request limit even
  // though each add looked fine (R08). The reservation is taken before the read and released when
  // the read finishes.
  let pendingChars = 0;
  // Which message the attachments belong to. Bumped on every accepted send, so a read that is still
  // in flight when the message goes out cannot attach its image to the *next* one (T12), and a failed
  // payload waits here until the pending reads settle instead of forcing the restore through a
  // reservation it cannot see (T13).
  let draftSeq = 0;
  let failedDraft = null;

  function autoResize() {
    input.style.height = "auto";
    input.style.height = Math.min(input.scrollHeight, 220) + "px";
  }

  function attachedChars() {
    let total = 0;
    for (let i = 0; i < images.length; i++) { total += imageRequestChars(images[i].size); }
    return total;
  }

  function restoreInput(text, payload) {
    // B23: a send that was not accepted puts the text and attachments back so a retry does not
    // mean attaching the images again. Nothing that arrived after the failure is overwritten: the
    // text is only refilled into an empty composer, and the attachments only when the user has not
    // attached new ones and none are still being read - a read in flight has already reserved budget
    // that this restore cannot see, so restoring now could push the total past the limit (T13).
    if (pendingChars > 0) {
      // Hold the payload until the reads settle; tryRestoreFailedDraft below then applies it.
      failedDraft = { text: text, images: payload ? payload.slice() : [] };
      if (!input.value) { input.value = text; autoResize(); input.focus(); }
      return;
    }
    if (!input.value) { input.value = text; }
    if (images.length === 0 && payload && payload.length) {
      // Restoring must not push the composer past the request budget either.
      if (bodyFits(buildChatBody(input.value, payload))) { images = payload.slice(); }
    }
    renderAttachments();
    autoResize();
    if (input.value) { input.focus(); }
  }

  function tryRestoreFailedDraft() {
    // Called once the last in-flight read has released its reservation.
    if (!failedDraft || pendingChars > 0) { return; }
    const pending = failedDraft;
    failedDraft = null;
    restoreInput(pending.text, pending.images);
  }

  function renderAttachments() {
    attachmentsEl.innerHTML = "";
    attachmentsEl.classList.toggle("hidden", images.length === 0);
    images.forEach(function (image, index) {
      const chip = document.createElement("div");
      chip.className = "attach-chip";
      const thumb = document.createElement("img");
      thumb.src = image.data;
      thumb.alt = image.name || "image";
      const meta = document.createElement("span");
      meta.className = "attach-meta";
      meta.textContent = (image.name || "image") + "  " + Math.round(image.size / 1024) + " KB";
      const remove = document.createElement("button");
      remove.className = "mini-btn";
      remove.type = "button";
      remove.innerHTML = iconMarkup("close", 12);
      remove.addEventListener("click", function () {
        images.splice(index, 1);
        renderAttachments();
      });
      chip.appendChild(thumb);
      chip.appendChild(meta);
      chip.appendChild(remove);
      attachmentsEl.appendChild(chip);
    });
  }

  async function addFiles(fileList) {
    const files = Array.prototype.slice.call(fileList || []);
    // The message this attachment belongs to: if it is sent while the read is still running, the
    // image must not attach itself to the next message (T12).
    const gen = draftSeq;
    for (let i = 0; i < files.length; i++) {
      const file = files[i];
      if (IMAGE_TYPES.indexOf(file.type) < 0) { toast(t("toast.imageType"), "error"); continue; }
      if (file.size > MAX_IMAGE_BYTES) { toast(t("toast.imageTooLarge", (MAX_IMAGE_BYTES / (1024 * 1024)).toFixed(1)), "error"); continue; }
      // The budget is shared across the whole message, and includes what other in-flight adds have
      // already reserved, so two concurrent reads cannot both fit "the" remaining room (R08).
      const cost = imageRequestChars(file.size);
      if (attachedChars() + pendingChars + cost > MAX_BODY_CHARS - BODY_RESERVE_CHARS) {
        toast(t("toast.imageBudget"), "error");
        continue;
      }
      pendingChars += cost;
      try {
        const data = await readAsDataUrl(file);
        if (gen !== draftSeq) {
          // The message this belonged to has already gone out.
          toast(t("toast.imageStale"), "error");
          continue;
        }
        images.push({ name: file.name, mediaType: file.type, data: data, size: file.size });
      } catch (err) {
        toast(t("toast.requestFailed"), "error");
      }
      finally {
        pendingChars -= cost;
        if (pendingChars <= 0) { pendingChars = 0; tryRestoreFailedDraft(); }
      }
    }
    renderAttachments();
    if (images.length) { toast(t("toast.attached"), "success"); }
  }

  // The tokenizer is the exported pure function above, so the palette lookup here and the
  // replacement in showFilePalette cannot disagree about where a token starts.
  const currentToken = parseComposerToken;

  function showCommandPalette(query) {
    const items = matchCommands("/" + query).map(function (command) {
      return { icon: "chevronRight", title: command.name, subtitle: command.description, value: command.name };
    });
    palette.show({
      items: items,
      emptyText: t("commands.empty"),
      onPick: function (item) {
        palette.close();
        input.value = item.value + " ";
        input.focus();
        autoResize();
      }
    });
  }

  function showFilePalette(query) {
    palette.show({
      items: fileItems.map(function (item) {
        return { icon: "file", title: item.path, subtitle: "", value: item.path };
      }),
      emptyText: t("files.searchEmpty"),
      onPick: function (item) {
        palette.close();
        const caret = input.selectionStart;
        const token = parseComposerToken(input.value, caret);
        if (!token) { return; }
        // A terminated quoted token leaves its closing quote behind the caret, so consume it: editing
        // an existing @"path with space" used to leave a stray quote and stop completing (B25).
        let end = caret;
        if (token.quoted && input.value.charAt(caret) === '"') { end = caret + 1; }
        const insert = item.value.indexOf(" ") >= 0 ? '@"' + item.value + '"' : "@" + item.value;
        input.value = input.value.slice(0, token.start) + insert + " " + input.value.slice(end);
        const next = token.start + insert.length + 1;
        input.setSelectionRange(next, next);
        input.focus();
        autoResize();
      }
    });
  }

  async function loadFiles(query, requestId) {
    try {
      const payload = await getJson("/api/files?query=" + encodeURIComponent(query));
      if (requestId !== fileTimer) { return; }
      fileItems = payload.items || [];
      // Show the results whenever the caret is still in an @token. Waiting for
      // palette.isOpen() meant the file panel never opened: typing "@" does not open
      // a palette by itself.
      const token = currentToken(input.value, input.selectionStart || 0);
      if (!token || token.kind !== "file" || token.query !== query) { return; }
      // The caret can have left while the request was in flight; showing the results would reopen a
      // palette the user already dismissed (B24).
      if (typeof document !== "undefined" && document.activeElement !== input) { return; }
      showFilePalette(query);
    } catch (err) { /* ignore */ }
  }

  function refreshPalette() {
    if (busy) { return; }
    const token = currentToken(input.value, input.selectionStart || 0);
    if (!token) { palette.close(); return; }
    if (token.kind === "command") { showCommandPalette(token.query); return; }
    fileTimer = ++fileSeq;
    loadFiles(token.query, fileTimer);
  }

  function submit() {
    const text = input.value.trim();
    if (!text && !images.length) { return false; }
    if (text.startsWith("/")) {
      if (busy) { return false; }
      input.value = "";
      autoResize();
      palette.close();
      onLine(text);
      return true;
    }
    if (busy) { return false; }
    if (pendingChars > 0) {
      // An attachment is still being read: sending now would post the message without it and then
      // leave the image behind for the next one (T12). Keep the text and the attachments, and say so.
      toast(t("toast.imagePending"), "error");
      return false;
    }
    const payload = images.slice();
    // The budget is checked against the body that will actually be posted, including the text and
    // the escaping JSON adds, so a message that would be refused by the server is refused here with
    // the input intact instead of coming back as a 413 after the composer was emptied (R09).
    if (!bodyFits(buildChatBody(text, payload))) {
      toast(t("toast.imageBudget"), "error");
      return false;
    }
    images = [];
    // The next message is a new draft: a read still in flight from the previous one must not attach
    // itself to it (T12).
    draftSeq++;
    renderAttachments();
    input.value = "";
    autoResize();
    palette.close();
    // The composer is emptied optimistically; an answer that says the turn was not accepted puts
    // the text and attachments back (B23). A sender that returns nothing reports its own failure.
    Promise.resolve(onSend(text, payload)).then(function (accepted) {
      if (accepted === false) { restoreInput(text, payload); }
    }).catch(function () { restoreInput(text, payload); });
    return true;
  }

  input.addEventListener("input", function () { autoResize(); refreshPalette(); });
  input.addEventListener("click", refreshPalette);
  input.addEventListener("blur", function () {
    // Invalidate any in-flight file request so its late answer cannot reopen the palette; the
    // delayed close still lets a click on a palette item land first (B24).
    fileTimer = ++fileSeq;
    setTimeout(function () { palette.close(); }, 120);
  });

  // An IME commit is not the user pressing Enter (see composition.js).
  trackComposition(input);

  input.addEventListener("keydown", function (event) {
    if (composingNow(input, event)) { return; }
    if (palette.isOpen() && event.key !== "Escape") {
      if (palette.keydown(event)) { return; }
    }
    if (event.key === "Escape") {
      palette.close();
      if (busy) { onCancel(); }
      return;
    }
    if (event.key === "Enter" && !event.shiftKey) {
      event.preventDefault();
      submit();
    }
  });

  input.addEventListener("paste", function (event) {
    const data = event.clipboardData;
    if (!data) { return; }
    const files = [];
    for (let i = 0; i < data.items.length; i++) {
      const item = data.items[i];
      if (item.kind === "file") {
        const file = item.getAsFile();
        if (file) { files.push(file); }
      }
    }
    if (files.length) {
      event.preventDefault();
      addFiles(files);
    }
  });

  attachBtn.addEventListener("click", function () { attachInput.click(); });
  attachInput.addEventListener("change", function () {
    addFiles(attachInput.files);
    attachInput.value = "";
  });

  sendBtn.addEventListener("click", submit);
  cancelBtn.addEventListener("click", onCancel);

  const dropOverlay = options.dropOverlay;
  let dragDepth = 0;
  window.addEventListener("dragenter", function (event) {
    if (!event.dataTransfer || Array.prototype.indexOf.call(event.dataTransfer.types || [], "Files") < 0) { return; }
    dragDepth++;
    dropOverlay.classList.remove("hidden");
  });
  window.addEventListener("dragover", function (event) { event.preventDefault(); });
  window.addEventListener("dragleave", function () {
    dragDepth = Math.max(0, dragDepth - 1);
    if (!dragDepth) { dropOverlay.classList.add("hidden"); }
  });
  window.addEventListener("drop", function (event) {
    dragDepth = 0;
    dropOverlay.classList.add("hidden");
    if (event.dataTransfer && event.dataTransfer.files && event.dataTransfer.files.length) {
      event.preventDefault();
      addFiles(event.dataTransfer.files);
    }
  });

  return {
    submit: submit,
    focus: function () { input.focus(); },
    setBusy: function (next) {
      busy = next;
      sendBtn.disabled = next;
      cancelBtn.classList.toggle("hidden", !next);
      if (options.hintEl) {
        options.hintEl.textContent = next ? t("composer.busy") : "";
        options.hintEl.classList.toggle("hidden", !next);
      }
      if (!next) { palette.close(); }
    },
    setValue: function (value) {
      input.value = value;
      autoResize();
      input.focus();
      input.setSelectionRange(input.value.length, input.value.length);
    },
    getValue: function () { return input.value; },
    clearImages: function () { images = []; renderAttachments(); },
    hasImages: function () { return images.length > 0; },
    autoResize: autoResize,
    refreshCommands: function () { /* command list is loaded by the app */ }
  };
}
