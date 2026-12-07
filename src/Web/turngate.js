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
