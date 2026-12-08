// IME-safe key handling, shared by every field that acts on Enter or on an arrow key.
//
// A Chinese, Japanese or Korean input method commits its candidate with Enter, and that Enter
// belongs to the composition: the text is not in the field yet, so acting on it sends an empty
// message, renames a session to its old value, or runs the wrong palette entry. Three signals
// are needed because no single one covers every browser: `isComposing` is the standard flag,
// keyCode 229 is the legacy report older Chrome/Edge send, and the composition events cover the
// gap where keydown for the committing Enter arrives after compositionend (or before
// compositionstart on a browser that orders the events differently).
//
// Guard every keydown handler of a text field with composingNow(input, event).

export function isComposing(event) {
  if (!event) { return false; }
  return Boolean(event.isComposing) || event.keyCode === 229;
}

// Marks the element while an IME composition is open. Storing it on the element (rather than in
// a closure) lets a caller that only has the element — a delegated handler, or a card created
// elsewhere — still ask whether it is mid-composition.
export function trackComposition(input) {
  if (!input || !input.addEventListener) { return input; }
  input.addEventListener("compositionstart", function () { input.dataset.composing = "1"; });
  input.addEventListener("compositionend", function () { delete input.dataset.composing; });
  return input;
}

export function composingNow(input, event) {
  if (isComposing(event)) { return true; }
  return Boolean(input && input.dataset && input.dataset.composing);
}
