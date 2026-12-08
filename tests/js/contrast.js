// Contrast audit for the web UI's design tokens.
//
// The tokens were originally checked against --panel alone, which is not where most of the text
// is painted: --dim measured 4.8:1 on --panel but 4.45:1 on --panel-2, and the light theme's
// --dim was 3.99:1 on --bg. So the numbers are read straight out of style.css (the audit cannot
// drift from the stylesheet), flattened over the surface they really sit on, and checked against
// WCAG AA (4.5:1) for small text.
//
// Every failure that shipped was found this way, which is why it is a test rather than a script:
// a token edit that drops a pair below AA now fails the build.

import fs from "fs";

const AA = 4.5;

export function readContrastTokens(css) {
  const block = (selector) => {
    const start = css.indexOf(selector + " {");
    if (start < 0) { throw new Error("block not found: " + selector); }
    return css.slice(start, css.indexOf("}", start));
  };
  const token = (text, name) => {
    const match = text.match(new RegExp("--" + name + ":\\s*([^;]+);"));
    if (!match) { throw new Error("token not found: " + name); }
    return match[1].trim();
  };
  const themes = {
    dark: { block: block(":root"), accent: new Map(), accent2: new Map(), accentText: new Map() },
    light: { block: block("[data-theme=\"light\"]"), accent: new Map(), accent2: new Map(), accentText: new Map() }
  };
  for (const match of css.matchAll(/\[data-theme="(\w+)"\]\[data-accent="(\w+)"\]\s*\{([^}]*)\}/g)) {
    const theme = themes[match[1]];
    if (!theme) { continue; }
    const body = match[3];
    const read = (name) => {
      const found = body.match(new RegExp("--" + name + ":\\s*([\\d.]+)%"));
      return found ? parseFloat(found[1]) : null;
    };
    const l = read("accent-l");
    const l2 = read("accent-2-l");
    const l3 = read("accent-text-l");
    if (l !== null) { theme.accent.set(match[2], l); }
    if (l2 !== null) { theme.accent2.set(match[2], l2); }
    if (l3 !== null) { theme.accentText.set(match[2], l3); }
  }
  return { block: block, token: token, themes: themes };
}

function hexToRgb(hex) {
  const value = hex.replace("#", "");
  const full = value.length === 3 ? value.split("").map((c) => c + c).join("") : value;
  return [0, 2, 4].map((i) => parseInt(full.substr(i, 2), 16));
}

function color(value) {
  const text = String(value).trim();
  if (text.startsWith("#")) { return { rgb: hexToRgb(text), alpha: 1 }; }
  const match = text.match(/rgba?\(([^)]+)\)/);
  if (!match) { throw new Error("cannot read colour: " + text); }
  const parts = match[1].split(",").map((x) => parseFloat(x));
  return { rgb: [parts[0], parts[1], parts[2]], alpha: parts.length > 3 ? parts[3] : 1 };
}

// hsl() with numeric channels only: the tokens use hsl(var(--h), var(--s), var(--l)), so the
// channels are substituted by the caller rather than parsed.
export function hslToRgb(hue, saturation, lightness) {
  const h = hue / 360, s = saturation / 100, l = lightness / 100;
  const channel = (p, q, t) => {
    let x = t;
    if (x < 0) { x += 1; }
    if (x > 1) { x -= 1; }
    if (x < 1 / 6) { return p + (q - p) * 6 * x; }
    if (x < 1 / 2) { return q; }
    if (x < 2 / 3) { return p + (q - p) * (2 / 3 - x) * 6; }
    return p;
  };
  if (s === 0) { return [l * 255, l * 255, l * 255]; }
  const q = l < 0.5 ? l * (1 + s) : l + s - l * s;
  const p = 2 * l - q;
  return [channel(p, q, h + 1 / 3) * 255, channel(p, q, h) * 255, channel(p, q, h - 1 / 3) * 255];
}

// A translucent surface is painted over --bg, and it is what is really behind the glyphs.
export function flatten(fg, base, alpha) {
  return fg.map((channel, index) => channel * alpha + base[index] * (1 - alpha));
}

export function luminance(rgb) {
  const linear = rgb.map((v) => v / 255).map((v) => (v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4)));
  return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2];
}

export function contrast(a, b) {
  const x = Math.max(a, b), y = Math.min(a, b);
  return (x + 0.05) / (y + 0.05);
}

// sRGB-space brightness: what CSS filter: brightness() multiplies (each channel scaled and
// clamped, not the relative luminance).
export function brighten(rgb, factor) {
  return rgb.map((v) => Math.min(255, v * factor));
}

const ACCENTS = [
  { id: "blue", hue: 216, hue2: 248 },
  { id: "violet", hue: 262, hue2: 300 },
  { id: "teal", hue: 174, hue2: 196 },
  { id: "amber", hue: 34, hue2: 14 },
  { id: "rose", hue: 336, hue2: 300 }
];

export function auditContrast(css) {
  const { block, token, themes } = readContrastTokens(css);
  const rows = [];
  const record = (label, ratio) => rows.push({ label: label, ratio: ratio, ok: ratio >= AA });

  // The hover factor of the primary button, read from the stylesheet so the audit cannot drift
  // from the CSS (dark mode brightens a dark label, light mode darkens a white one).
  const hoverOf = (themeName) => {
    const pattern = themeName === "light"
      ? /\[data-theme="light"\]\s*\.btn\.primary:hover\s*\{[^}]*brightness\(([\d.]+)\)/
      : /\.btn\.primary:hover\s*\{[^}]*brightness\(([\d.]+)\)/;
    const found = css.match(pattern);
    if (!found) { throw new Error("no primary hover brightness for " + themeName); }
    return parseFloat(found[1]);
  };

  for (const name of ["dark", "light"]) {
    const theme = themes[name];
    const body = theme.block;
    const base = color(token(body, "bg"));
    const panel = color(token(body, "panel"));
    const panel2 = color(token(body, "panel-2"));
    const panel3 = color(token(body, "panel-3"));
    const glass = color(token(body, "glass"));
    const glass2 = color(token(body, "glass-2"));
    const softAlpha = parseFloat(String(token(body, "accent-soft")).match(/,\s*([\d.]+)\s*\)/)[1]);
    const surfaces = [
      ["panel", panel.rgb],
      ["panel-2", panel2.rgb],
      ["panel-3", panel3.rgb],
      ["bg", base.rgb],
      ["glass-2", flatten(glass2.rgb, base.rgb, glass2.alpha)],
      ["glass", flatten(glass.rgb, base.rgb, glass.alpha)]
    ];

    for (const textToken of ["text", "muted", "dim"]) {
      const fg = luminance(color(token(body, textToken)).rgb);
      for (const [surfaceName, bg] of surfaces) {
        // --dim is hint text (foot lines, timestamps, empty states). Nothing paints it on
        // --panel-3, so asserting it there would brighten the tone for no visible reason.
        if (textToken === "dim" && surfaceName === "panel-3") { continue; }
        record(name + " " + textToken + " on " + surfaceName, contrast(fg, luminance(bg)));
      }
    }

    // The accent has two jobs and therefore two tokens: a fill that carries --on-accent, and a
    // text colour. Checking the fill as text (what used to happen) hides the failure, because
    // a fill dark enough for white text is far too dark to read as text on white.
    const accentTextDefault = parseFloat(token(body, "accent-text-l"));
    const accentDefault = parseFloat(token(body, "accent-l"));
    const accent2Default = parseFloat(token(body, "accent-2-l"));
    const onAccent = luminance(color(token(body, "on-accent")).rgb);
    for (const accent of ACCENTS) {
      const textL = theme.accentText.has(accent.id) ? theme.accentText.get(accent.id) : accentTextDefault;
      const fillL = theme.accent.has(accent.id) ? theme.accent.get(accent.id) : accentDefault;
      const fg = luminance(hslToRgb(accent.hue, 100, textL));
      const softOn = flatten(hslToRgb(accent.hue, 100, fillL), panel.rgb, softAlpha);
      const spots = [
        [name + " accent-text " + accent.id + " on panel", panel.rgb],
        [name + " accent-text " + accent.id + " on panel-2", panel2.rgb],
        [name + " accent-text " + accent.id + " on glass-2", flatten(glass2.rgb, base.rgb, glass2.alpha)],
        [name + " accent-text " + accent.id + " on accent-soft", softOn]
      ];
      for (const [label, bg] of spots) { record(label, contrast(fg, luminance(bg))); }

      const end1 = theme.accent.has(accent.id) ? theme.accent.get(accent.id) : accentDefault;
      const end2 = theme.accent2.has(accent.id) ? theme.accent2.get(accent.id) : accent2Default;
      const hover = hoverOf(name);
      for (const [which, hue, lightness] of [["fill", accent.hue, end1], ["fill-2", accent.hue2, end2]]) {
        record(name + " button " + accent.id + " " + which, contrast(onAccent, luminance(hslToRgb(hue, 100, lightness))));
        record(name + " button " + accent.id + " " + which + " hover",
          contrast(onAccent, luminance(brighten(hslToRgb(hue, 100, lightness), hover))));
      }
    }
  }

  const failures = rows.filter((row) => !row.ok);
  return { rows: rows, failures: failures };
}

// Convenience for running the audit from the command line while tuning a token.
export function auditFile(cssPath) {
  return auditContrast(fs.readFileSync(cssPath, "utf8"));
}
