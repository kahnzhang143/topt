// Turn identity for the event stream: one rule, kept here so it can be tested without a DOM.
//
// A turn owns its events. The browser learns the id of a turn from two places (the
// /api/chat response that accepted it and the events it publishes), and a slow connection
// can deliver events of a turn that already finished *after* the next one started. Those
// stale events must not touch the view, the busy state or the id a Stop request names -
// otherwise a late "done" clears the running turn's view, and a Stop that was meant for the
// old turn unlocks the new one.
//
// The rule is the one the server applies to its own lock: while a turn is running, only its
// own events count. When nothing is running, an event of another turn means the browser is
// behind (a turn just started), and adopting it is correct.

// The id of the turn an event belongs to, or "" when the event carries none.
export function eventTurnId(event) {
  if (!event || !event.turnId) { return ""; }
  return String(event.turnId);
}

// What to do with one event: apply it or drop it, and which turn id to track afterwards.
export function resolveTurnEvent(currentTurnId, busy, event) {
  const current = currentTurnId ? String(currentTurnId) : "";
  const eventTurn = eventTurnId(event);

  if (!eventTurn) { return { apply: true, turnId: current }; }
  if (!current || eventTurn === current) { return { apply: true, turnId: eventTurn }; }
  // A different turn while the current one is running: stale, so it is dropped.
  if (busy) { return { apply: false, turnId: current }; }
  return { apply: true, turnId: eventTurn };
}

// The browser's gate, a little richer than the single rule above: a message is sent and the
// accepted turn id is not known yet (it comes back with the /api/chat answer, or from a
// /api/state snapshot). Events of the new turn may already arrive in that window - they must
// be held, not dropped, or the turn's whole answer is lost when the answer arrives second.
// The gate is a plain object so it can be tested without a DOM.

// Start a gate. "turnId" is the turn the view follows, "pending" is true while a request is
// in flight without a confirmed id, and "buffered" holds the events seen in that window.
export function createGate() {
  return { turnId: "", pending: false, buffered: [] };
}

// A message was sent; hold events until an authoritative id names the accepted turn.
export function beginRequest(gate) {
  gate.pending = true;
  gate.buffered = [];
  return gate;
}

// The request failed before any id came back: stop holding and keep nothing.
export function endRequest(gate) {
  gate.pending = false;
  gate.buffered = [];
  return gate;
}

// An authoritative id arrived (the /api/chat answer or /api/state). Adopt it and hand back
// the buffered events that belong to it; everything else in the buffer is stale and dropped.
export function adoptTurn(gate, turnId) {
  const id = turnId ? String(turnId) : "";
  gate.turnId = id;
  gate.pending = false;
  const buffered = gate.buffered;
  gate.buffered = [];
  if (!id) { return []; }
  const matched = [];
  for (let index = 0; index < buffered.length; index++) {
    if (eventTurnId(buffered[index]) === id) { matched.push(buffered[index]); }
  }
  return matched;
}

// The answer to a /api/cancel names the turn it cancelled. A newer turn may have started
// while the request was in flight, so its id is adopted only when nothing newer replaced the
// turn the request named - otherwise a late answer would rebind Stop to a finished turn.
export function adoptCancelAnswer(gate, requestedTurnId, resultTurnId) {
  if (!resultTurnId) { return; }
  if (gate.pending) { return; }
  const requested = requestedTurnId ? String(requestedTurnId) : "";
  const current = gate.turnId ? String(gate.turnId) : "";
  if (requested !== current) { return; }
  gate.turnId = String(resultTurnId);
}

// What to do with one event, updating the buffer when needed. Returns one of
//   { action: "apply", turnId }  - apply it and adopt turnId,
//   { action: "drop" }           - a stale event, do nothing,
//   { action: "buffer" }         - hold it until the accepted id is known.
export function gateEvent(gate, event) {
  const current = gate.turnId ? String(gate.turnId) : "";
  const eventTurn = eventTurnId(event);

  if (!eventTurn) { return { action: "apply", turnId: current }; }

  if (gate.pending) {
    // A new turn is being started. An event that names the turn already followed is a late
    // leftover of a finished turn - applying its "done" would end the new turn's view - so it
    // is dropped. Any other id may be the new turn: hold it until the accepted id is known.
    if (current && eventTurn === current) { return { action: "drop" }; }
    if (gate.buffered.length >= 1000) { gate.buffered.shift(); }
    gate.buffered.push(event);
    return { action: "buffer" };
  }

  if (!current || eventTurn === current) { return { action: "apply", turnId: eventTurn }; }
  // A different turn while the current one is running: stale, so it is dropped.
  if (gate.busy) { return { action: "drop" }; }
  return { action: "apply", turnId: eventTurn };
}
