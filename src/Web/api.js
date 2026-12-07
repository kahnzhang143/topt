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
// just finished). -1 means "not known yet" and asks the server to skip the check.
let sessionVersion = -1;
let onStaleSession = null;

export function setSessionVersion(value) {
  if (typeof value === "number" && isFinite(value)) { sessionVersion = value; }
}

// Registered by the app: reloads the view (and with it the version) so a retry is based on
// what the server actually has.
export function setStaleSessionHandler(handler) { onStaleSession = handler; }

export async function postSessionChange(url, body) {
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
    // The session moved on since this view was built. Reload once and retry, so the user
    // does not have to notice and repeat the change themselves.
    if (onStaleSession) {
      try { await onStaleSession(); } catch (inner) { /* retry with what we have */ }
    }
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
  try {
    const area = document.createElement("textarea");
    area.value = value;
    area.setAttribute("readonly", "readonly");
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.appendChild(area);
    area.select();
    const ok = document.execCommand("copy");
    document.body.removeChild(area);
    return ok;
  } catch (err) {
    return false;
  }
}
