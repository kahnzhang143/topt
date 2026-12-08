// Static material controls only: no animation loop, tracking or network requests.
export function normalizeGlass(value) {
  return ['auto', 'balanced', 'lite', 'off'].includes(value) ? value : 'auto';
}
export function resolveGlass(preference, environment = {}) {
  const value = normalizeGlass(preference);
  if (value === 'off' || environment.forcedColors || environment.highContrast) return 'off';
  if (value === 'lite' || !environment.backdrop || environment.reducedTransparency || environment.saveData) return 'lite';
  const modest = (environment.memory > 0 && environment.memory <= 4) || (environment.cores > 0 && environment.cores <= 4);
  if (modest) return 'lite';
  return 'balanced';
}
export function readGlassEnvironment(host = globalThis) {
  const win = host.window || host;
  const nav = host.navigator || {};
  const media = query => { try { return !!win.matchMedia(query).matches; } catch { return false; } };
  let backdrop = false;
  try { backdrop = !!host.CSS && (host.CSS.supports('backdrop-filter', 'blur(1px)') || host.CSS.supports('-webkit-backdrop-filter', 'blur(1px)')); } catch { /* fallback */ }
  return { backdrop, memory: Number(nav.deviceMemory) || 0, cores: Number(nav.hardwareConcurrency) || 0,
    saveData: !!(nav.connection && nav.connection.saveData), reducedTransparency: media('(prefers-reduced-transparency: reduce)'),
    highContrast: media('(prefers-contrast: more)'), forcedColors: media('(forced-colors: active)') };
}
