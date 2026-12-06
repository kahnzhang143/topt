// Thin REST + SSE client. No third-party HTTP layer.

async function parseError(response) {
  let payload = null;
  let text = "";
  try { payload = await response.json(); } catch (err) { payload = null; }
  if (!payload) {
    // A plain text body (for example the origin check explaining itself) is far more
    // useful than a bare status code.
    try { text = (await response.text()).trim(); } catch (err) { text = ""; }
  }
  const message = (payload && (payload.error || payload.message)) || text;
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
