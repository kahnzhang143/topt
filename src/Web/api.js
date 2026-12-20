// Thin REST + SSE client. No third-party HTTP layer.

async function parseError(response) {
  // The body can only be read once (a real Response has a single-use stream): reading it
  // as JSON and then as text left the second read empty, so a plain text error body lost
  // the explanation the server sent. Read it once and try to parse it.
  let text = "";
  try { text = (await response.text()).trim(); } catch (err) { text = ""; }
  let payload = null;
  if (text) {
    try { payload = JSON.parse(text); } catch (err) { payload = null; }
  }
  // A plain text body (for example the origin check explaining itself) is far more
  // useful than a bare status code; a JSON body may carry error/message.
  let message = "";
  if (payload && typeof payload === "object") { message = String(payload.error || payload.message || ""); }
  if (!message) { message = text; }
  if (message.length > 400) { message = message.slice(0, 400) + "..."; }
  const error = new Error(message || ("HTTP " + response.status));
  // The status is kept so a caller can tell a genuine conflict (the session moved on under
  // it) from any other failure and react to it instead of just showing the message.
  error.status = response.status;
  return error;
}

export async function getJson(url) {
  const response = await fetch(url, { headers: { Accept: "application/json" } });
  if (!response.ok) { throw await parseError(response); }
  return response.json();
}

export async function postJson(url, body) {
  const response = await fetch(url, {
    method: "POST",
    headers: { "Content-Type": "application/json", Accept: "application/json" },
    body: JSON.stringify(body || {})
  });
  if (!response.ok) { throw await parseError(response); }
  if (response.status === 204) { return {}; }
  return response.json();
}

// Session-changing requests carry the version of the session this view was built from, so
// the server can reject a change built on a stale snapshot instead of letting it overwrite
// somebody else's (a rename racing a model switch, or a rewind built before the turn that
// just finished). -1 means "not known yet": the field is then left out and the server skips
// the check. An explicit version is a claim the server verifies - it must be a non-negative
// integer, and anything else is refused before the route runs.
let sessionVersion = -1;
let onStaleSession = null;

export function setSessionVersion(value) {
  if (typeof value === "number" && isFinite(value)) { sessionVersion = value; }
}

// Registered by the app: reloads the view (and with it the version) so a retry is based on
// what the server actually has.
export function setStaleSessionHandler(handler) { onStaleSession = handler; }

// A 409 means this view was built from a version the server has since moved past. Reloading and
// repeating the request is only safe when the request names its own target: a rename carries
// the session id, a model or agent change is absolute, so a retry lands on the same thing.
//
// A request whose meaning is *relative to the current session* must never be retried: /rewind
// carries a turn count and /command a verb, so if the reload swapped the session under it, the
// retry applies the user's action to a different conversation (rewinding B by the number of
// turns the user counted in A). Those callers have to see the conflict, not have it papered
// over, so the retry is opt-in rather than the default.
export async function postSessionChange(url, body, options) {
  const retryOnConflict = Boolean(options && options.retryOnConflict);
  const send = function () {
    const payload = Object.assign({}, body || {});
    if (sessionVersion >= 0) { payload.version = sessionVersion; }
    return postJson(url, payload);
  };
  try {
    return await send();
  }
  catch (err) {
    if (!err || err.status !== 409) { throw err; }
    // Reload either way: the version in hand is stale, so whatever the caller does next has to
    // be based on what the server really has rather than on this view.
    if (onStaleSession) {
      try { await onStaleSession(); } catch (inner) { /* the caller still needs its error */ }
    }
    if (!retryOnConflict) { throw err; }
    return send();
  }
}

// EventSource reconnects on its own; we only surface the state transitions.
export function connectStream(handlers) {
  let source = null;

  function open() {
    source = new EventSource("/api/stream");
    source.onopen = function () { if (handlers.onOpen) { handlers.onOpen(); } };
    source.onerror = function () { if (handlers.onError) { handlers.onError(); } };
    source.onmessage = function (event) {
      if (!event.data) { return; }
      let payload = null;
      try { payload = JSON.parse(event.data); } catch (err) { return; }
      if (handlers.onEvent) { handlers.onEvent(payload); }
    };
  }

  open();

  return {
    close: function () { if (source) { source.close(); source = null; } }
  };
}

export async function copyText(text) {
  const value = String(text == null ? "" : text);
  if (navigator.clipboard && navigator.clipboard.writeText) {
    try {
      await navigator.clipboard.writeText(value);
      return true;
    } catch (err) { /* fall through to the legacy path */ }
  }
  // The temporary textarea is removed in a finally: the legacy path can throw at execCommand (a
  // policy that forbids copying), and leaving the element behind left one hidden node per failure
  // (R14).
  let area = null;
  try {
    area = document.createElement("textarea");
    area.value = value;
    area.setAttribute("readonly", "readonly");
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.appendChild(area);
    area.select();
    return document.execCommand("copy");
  } catch (err) {
    return false;
  } finally {
    if (area && area.parentNode) { area.parentNode.removeChild(area); }
  }
}
