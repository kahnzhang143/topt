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
  return new Error(message || ("HTTP " + response.status));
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
