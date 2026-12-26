// An event records entry into its destination. Only the last visit can still be running.
export function stageVisits(history, currentState, nowMs = Date.now()) {
  return history.map((event, index) => {
    const next = history[index + 1];
    const current = !next && event.to === currentState;
    const end = next ? Date.parse(next.at) : current ? nowMs : NaN;
    const elapsed = end - Date.parse(event.at);
    const durationMs = Number.isFinite(elapsed) && elapsed >= 0 ? elapsed : null;
    return {...event, durationMs, current};
  });
}

export function stageTotals(visits) {
  const totals = new Map();
  for (const visit of visits) {
    const previous = totals.get(visit.to) ?? {durationMs: 0, current: false};
    const durationMs = previous.durationMs === null || visit.durationMs === null
      ? null : previous.durationMs + visit.durationMs;
    totals.set(visit.to, {durationMs, current: visit.current});
  }
  return totals;
}

// Show the two largest units, retaining seconds for the short demo transitions.
export function durationText(ms) {
  if (!Number.isFinite(ms) || ms < 0) return 'Indisponível';
  if (ms > 0 && ms < 1000) return 'menos de 1 s';
  const seconds = Math.floor(ms / 1000);
  const parts = [
    [Math.floor(seconds / 86400), 'd'],
    [Math.floor(seconds / 3600) % 24, 'h'],
    [Math.floor(seconds / 60) % 60, 'min'],
    [seconds % 60, 's'],
  ];
  const first = parts.findIndex(([n]) => n > 0);
  if (first < 0) return '0 s';
  return parts.slice(first, first + 2).filter(([n]) => n > 0)
    .map(([n, unit]) => `${n} ${unit}`).join(' ');
}
