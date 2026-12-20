// Inline SVG icon set. No external icon font or CDN, keeps the bundle self-contained.
const PATHS = {
  plus: ["M12 5v14", "M5 12h14"],
  search: ["M11 4a7 7 0 1 0 0 14 7 7 0 0 0 0-14", "M20 20l-3.6-3.6"],
  settings: ["M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6", "M12 2v3", "M12 19v3", "M2 12h3", "M19 12h3", "M4.9 4.9l2.1 2.1", "M17 17l2.1 2.1", "M19.1 4.9L17 7", "M7 17l-2.1 2.1"],
  menu: ["M4 7h16", "M4 12h16", "M4 17h16"],
  send: ["M5 12l14-7-6.5 14-2-5.5L5 12z"],
  stop: ["M7 7h10v10H7z"],
  copy: ["M9 9h9v9H9z", "M6 15H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h8a2 2 0 0 1 2 2v1"],
  check: ["M5 13l4 4L19 7"],
  edit: ["M4 20l4-1 9-9-3-3-9 9-1 4z", "M14 7l3 3"],
  refresh: ["M20 12a8 8 0 1 1-2.4-5.7", "M20 4v4h-4"],
  close: ["M6 6l12 12", "M18 6L6 18"],
  image: ["M4 5h16v14H4z", "M4 15l4-4 4 4 3-3 5 5"],
  arrowDown: ["M12 5v14", "M6 13l6 6 6-6"],
  file: ["M7 3h7l5 5v13H7z", "M14 3v5h5"],
  terminal: ["M5 6l5 5-5 5", "M13 16h6"],
  folder: ["M4 6h5l2 2h9v11H4z"],
  external: ["M14 5h5v5", "M19 5l-8 8", "M12 5H6a1 1 0 0 0-1 1v12a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-6"],
  sun: ["M12 17a5 5 0 1 0 0-10 5 5 0 0 0 0 10", "M12 1v3", "M12 20v3", "M3.5 3.5l2 2", "M18.5 18.5l2 2", "M1 12h3", "M20 12h3", "M3.5 20.5l2-2", "M18.5 5.5l2-2"],
  moon: ["M20 14.5A8.5 8.5 0 0 1 9.5 4a8.5 8.5 0 1 0 10.5 10.5z"],
  trash: ["M4 7h16", "M9 7V5h6v2", "M6 7l1 13h10l1-13", "M10 11v6", "M14 11v6"],
  more: ["M6 12h.01", "M12 12h.01", "M18 12h.01"],
  chevronRight: ["M9 6l6 6-6 6"],
  chevronDown: ["M6 9l6 6 6-6"],
  brain: ["M9 4a3 3 0 0 0-3 3 3 3 0 0 0-1 5.8V15a3 3 0 0 0 3 3 2 2 0 0 0 4 0V4H9z", "M15 4a3 3 0 0 1 3 3 3 3 0 0 1 1 5.8V15a3 3 0 0 1-3 3 2 2 0 0 1-4 0"],
  wrench: ["M14.5 6.5a4 4 0 0 1-5.2 5.2L4 17v3h3l5.3-5.3a4 4 0 0 1 5.2-5.2l-2.8 2.8-2-2 2.8-2.8z"],
  alert: ["M12 3l9 16H3z", "M12 9v5", "M12 17h.01"],
  info: ["M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18", "M12 8h.01", "M11 12h1v5h1"],
  sparkles: ["M12 3l1.8 4.7L18.5 9.5 13.8 11.3 12 16l-1.8-4.7L5.5 9.5l4.7-1.8z"],
  user: ["M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8", "M5 20a7 7 0 0 1 14 0"],
  bot: ["M12 3v3", "M6 8h12v10H6z", "M9 12h.01", "M15 12h.01", "M9 16h6"],
  paperclip: ["M21 12.5l-8.5 8.5a4 4 0 0 1-5.7-5.7L15 7a3 3 0 0 1 4.2 4.2l-8.5 8.5a1 1 0 0 1-1.4-1.4L17 10"],
  clock: ["M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18", "M12 7v5l3 2"],
  split: ["M12 3v18", "M4 7h4v10H4z", "M16 7h4v10h-4z"]
};

const TOOL_ICONS = {
  read: "file", write: "edit", edit: "edit", patch: "edit",
  bash: "terminal", shell: "terminal", terminal: "terminal",
  grep: "search", glob: "folder", list: "folder",
  webfetch: "external", websearch: "search", fetch: "external",
  lint: "alert", git: "terminal",
  task: "bot", tasks: "bot", subagent: "bot",
  todowrite: "check", todoread: "check", todo: "check",
  skill: "sparkles", memory: "brain", question: "info", ask: "info"
};

export function iconMarkup(name, size) {
  // hasOwnProperty, not a truthy lookup: PATHS inherits from Object.prototype, so name="constructor"
  // returned the Object constructor, and `paths.map` then threw - which broke whatever markup was
  // being built (applyIcons reads the name out of a data-icon attribute, so any markup can reach it).
  const paths = Object.prototype.hasOwnProperty.call(PATHS, name) ? PATHS[name] : PATHS.wrench;
  // Only a finite positive number may be interpolated into an SVG attribute: the size lands inside
  // width="..." unescaped, so a non-numeric value could add attributes of its own.
  const candidate = Number(size);
  const dim = Number.isFinite(candidate) && candidate > 0 && candidate <= 1024 ? candidate : 16;
  const body = paths.map(function (d) { return '<path d="' + d + '"/>'; }).join("");
  return '<svg class="icon" width="' + dim + '" height="' + dim + '" viewBox="0 0 24 24" fill="none" ' +
    'stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
    body + "</svg>";
}

export function toolIconName(toolName) {
  // Same inherited-property hazard: TOOL_ICONS["constructor"] is a function, which was returned as if
  // it were an icon name.
  const key = String(toolName || "").toLowerCase();
  return Object.prototype.hasOwnProperty.call(TOOL_ICONS, key) ? TOOL_ICONS[key] : "wrench";
}

export function toolIconMarkup(toolName, size) {
  return iconMarkup(toolIconName(toolName), size);
}

// Replace every [data-icon="name"] placeholder in the document with its SVG.
export function hydrateIcons(root) {
  const scope = root || document;
  scope.querySelectorAll("[data-icon]").forEach(function (node) {
    const name = node.getAttribute("data-icon");
    if (!name || node.dataset.iconReady === "1") { return; }
    node.innerHTML = iconMarkup(name, Number(node.getAttribute("data-icon-size")) || 16);
    node.dataset.iconReady = "1";
  });
}
