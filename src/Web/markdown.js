// Self-contained Markdown renderer + syntax highlighter. No CDN, no build step.
import { t } from "./i18n.js";

export function escapeHtml(text) {
  return String(text == null ? "" : text).replace(/[&<>"']/g, function (ch) {
    return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[ch];
  });
}

/* ---------------- syntax highlighting ---------------- */

const LANGS = {
  js: "js", javascript: "js", jsx: "js", mjs: "js", cjs: "js", ts: "js", tsx: "js", typescript: "js", node: "js",
  json: "json", jsonc: "json",
  ps1: "ps1", powershell: "ps1", pwsh: "ps1",
  html: "html", htm: "html", xml: "html", svg: "html", vue: "html",
  css: "css", scss: "css", less: "css",
  bash: "bash", sh: "bash", shell: "bash", zsh: "bash", console: "bash", ps: "bash",
  py: "py", python: "py",
  go: "go", golang: "go",
  diff: "diff", patch: "diff"
};

const SPECS = {
  js: { flags: "g", parts: [
    { cls: "comment", re: "\\/\\/[^\\n]*|\\/\\*[\\s\\S]*?\\*\\/" },
    { cls: "string", re: "\"(?:\\\\.|[^\"\\\\\\n])*\"|'(?:\\\\.|[^'\\\\\\n])*'|`(?:\\\\.|[^`\\\\])*`" },
    { cls: "number", re: "\\b(?:0[xXbBoO][0-9a-fA-F]+|\\d+(?:\\.\\d+)?(?:[eE][+-]?\\d+)?)\\b" },
    { cls: "keyword", re: "\\b(?:const|let|var|function|return|if|else|for|while|do|switch|case|default|break|continue|new|class|extends|super|this|typeof|instanceof|in|of|try|catch|finally|throw|async|await|yield|import|export|from|delete|void|static|get|set)\\b" },
    { cls: "literal", re: "\\b(?:true|false|null|undefined|NaN|Infinity)\\b" }
  ] },
  json: { flags: "g", parts: [
    { cls: "key", re: "\"(?:\\\\.|[^\"\\\\])*\"(?=\\s*:)" },
    { cls: "string", re: "\"(?:\\\\.|[^\"\\\\])*\"" },
    { cls: "number", re: "-?\\b\\d+(?:\\.\\d+)?(?:[eE][+-]?\\d+)?\\b" },
    { cls: "literal", re: "\\b(?:true|false|null)\\b" }
  ] },
  ps1: { flags: "gi", parts: [
    { cls: "comment", re: "#[^\\n]*|<#[\\s\\S]*?#>" },
    { cls: "string", re: "'(?:''|[^'])*'|\"(?:[^\"]|\"\")*\"" },
    { cls: "literal", re: "\\$(?:true|false|null)\\b" },
    { cls: "variable", re: "\\$[A-Za-z_][\\w:]*|\\$\\{[^}]+\\}" },
    { cls: "number", re: "\\b\\d+(?:\\.\\d+)?\\b" },
    { cls: "keyword", re: "\\b(?:function|param|if|else|elseif|foreach|for|while|switch|return|try|catch|finally|throw|class|enum|begin|process|end|filter|do|until|break|continue|exit|import|using|module|in)\\b" }
  ] },
  html: { flags: "gi", parts: [
    { cls: "comment", re: "<!--[\\s\\S]*?-->" },
    { cls: "comment", re: "<!DOCTYPE[^>]*>|<\\?[\\s\\S]*?\\?>" },
    { cls: "string", re: "\"(?:[^\"]*)\"|'(?:[^']*)'" },
    { cls: "keyword", re: "<\\/?[A-Za-z][\\w:-]*|\\/?>" },
    { cls: "meta", re: "&[a-zA-Z#0-9]+;" }
  ] },
  css: { flags: "g", parts: [
    { cls: "comment", re: "\\/\\*[\\s\\S]*?\\*\\/" },
    { cls: "string", re: "\"(?:\\\\.|[^\"\\\\])*\"|'(?:\\\\.|[^'\\\\])*'" },
    { cls: "keyword", re: "@[\\w-]+" },
    { cls: "key", re: "[a-zA-Z-]+(?=\\s*:)" },
    { cls: "number", re: "#[0-9a-fA-F]{3,8}\\b|\\b\\d+(?:\\.\\d+)?(?:px|em|rem|%|vh|vw|vmin|vmax|s|ms|deg|fr|pt)?\\b" }
  ] },
  bash: { flags: "g", parts: [
    { cls: "comment", re: "#[^\\n]*" },
    { cls: "string", re: "\"(?:\\\\.|[^\"\\\\])*\"|'[^']*'" },
    { cls: "variable", re: "\\$\\{?[A-Za-z_][\\w]*\\}?" },
    { cls: "number", re: "\\b\\d+\\b" },
    { cls: "keyword", re: "\\b(?:if|then|else|elif|fi|for|while|do|done|case|esac|function|return|export|local|set|unset|echo|exit|cd|source|read)\\b" }
  ] },
  py: { flags: "g", parts: [
    { cls: "comment", re: "#[^\\n]*" },
    { cls: "string", re: "\"\"\"[\\s\\S]*?\"\"\"|'''[\\s\\S]*?'''|\"(?:\\\\.|[^\"\\\\])*\"|'(?:\\\\.|[^'\\\\])*'" },
    { cls: "keyword", re: "@[\\w.]+" },
    { cls: "number", re: "\\b\\d+(?:\\.\\d+)?\\b" },
    { cls: "keyword", re: "\\b(?:def|class|return|if|elif|else|for|while|try|except|finally|with|as|import|from|lambda|pass|break|continue|global|nonlocal|yield|assert|del|raise|in|is|not|and|or|None|True|False|async|await|self)\\b" }
  ] },
  go: { flags: "g", parts: [
    { cls: "comment", re: "\\/\\/[^\\n]*|\\/\\*[\\s\\S]*?\\*\\/" },
    { cls: "string", re: "\"(?:\\\\.|[^\"\\\\])*\"|`[^`]*`" },
    { cls: "number", re: "\\b\\d+(?:\\.\\d+)?\\b" },
    { cls: "keyword", re: "\\b(?:func|package|import|var|const|type|struct|interface|map|chan|go|defer|return|if|else|for|range|switch|case|break|continue|select|nil|true|false)\\b" }
  ] }
};

function escapeLineForDiff(line) {
  const safe = escapeHtml(line);
  if (/^@@/.test(line)) { return '<span class="tok-meta">' + safe + "</span>"; }
  if (/^\+\+\+|^---/.test(line)) { return '<span class="tok-meta">' + safe + "</span>"; }
  if (/^\+/.test(line)) { return '<span class="tok-add">' + safe + "</span>"; }
  if (/^-/.test(line)) { return '<span class="tok-del">' + safe + "</span>"; }
  return safe;
}

export function highlightCode(code, lang) {
  const text = String(code == null ? "" : code);
  const key = LANGS[String(lang || "").trim().toLowerCase()];
  if (!key) { return escapeHtml(text); }
  if (key === "diff") { return text.split("\n").map(escapeLineForDiff).join("\n"); }

  const spec = SPECS[key];
  if (!spec) { return escapeHtml(text); }

  try {
    const pattern = spec.parts.map(function (part) { return "(" + part.re + ")"; }).join("|");
    const regex = new RegExp(pattern, spec.flags);
    let out = "";
    let last = 0;
    let match = regex.exec(text);
    while (match) {
      if (match.index > last) { out += escapeHtml(text.slice(last, match.index)); }
      let cls = "string";
      for (let i = 0; i < spec.parts.length; i++) {
        if (match[i + 1] !== undefined) { cls = spec.parts[i].cls; break; }
      }
      out += '<span class="tok-' + cls + '">' + escapeHtml(match[0]) + "</span>";
      last = match.index + match[0].length;
      if (match[0].length === 0) { regex.lastIndex++; }
      match = regex.exec(text);
    }
    if (last < text.length) { out += escapeHtml(text.slice(last)); }
    return out;
  } catch (err) {
    return escapeHtml(text);
  }
}

/* ---------------- inline ---------------- */

function renderInline(text) {
  const spans = [];
  let src = String(text);

  // Protect inline code first so later rules cannot touch its content.
  src = src.replace(/`([^`]+)`/g, function (match, code) {
    spans.push("<code>" + code + "</code>");
    return "\u0001S" + (spans.length - 1) + "\u0001";
  });

  src = src.replace(/!\[([^\]]*)\]\((https?:[^)\s]+)\)/g, function (match, alt, url) {
    return '<img src="' + url + '" alt="' + alt + '" loading="lazy" referrerpolicy="no-referrer">';
  });
  src = src.replace(/\[([^\]]+)\]\((https?:[^)\s]+)\)/g, function (match, label, url) {
    return '<a href="' + url + '" target="_blank" rel="noreferrer noopener">' + label + "</a>";
  });
  src = src.replace(/(^|[\s(])(https?:\/\/[^\s<)]+)/g, function (match, prefix, url) {
    return prefix + '<a href="' + url + '" target="_blank" rel="noreferrer noopener">' + url + "</a>";
  });
  src = src.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
  src = src.replace(/(^|[^*])\*([^*\n]+)\*/g, "$1<em>$2</em>");
  // Underscore emphasis needs a word boundary: snake_case_identifiers must stay
  // literal, while _snake_case_ at a boundary is still emphasis.
  src = src.replace(/(^|[^_\w])_([^_\n]+)_(?=[^_\w]|$)/g, "$1<em>$2</em>");
  src = src.replace(/~~([^~]+)~~/g, "<del>$1</del>");

  src = src.replace(/\u0001S(\d+)\u0001/g, function (match, index) {
    return spans[Number(index)];
  });

  return src;
}

/* ---------------- blocks ---------------- */

const LIST_RE = /^(\s*)([-*+]|\d+[.)])\s+(.*)$/;

function listItemHtml(text) {
  const task = text.match(/^\[( |x|X)\]\s+(.*)$/);
  if (task) {
    const checked = task[1].toLowerCase() === "x";
    return '<label class="task"><input type="checkbox" disabled' + (checked ? " checked" : "") + "><span>" + renderInline(task[2]) + "</span></label>";
  }
  return renderInline(text);
}

function buildList(items, start, indent, ordered, out) {
  out.push(ordered ? "<ol>" : "<ul>");
  let index = start;
  while (index < items.length) {
    const item = items[index];
    if (item.indent < indent) { break; }
    if (item.indent > indent) {
      index = buildList(items, index, item.indent, item.ordered, out);
      continue;
    }
    out.push("<li>" + listItemHtml(item.text));
    index++;
    if (index < items.length && items[index].indent > indent) {
      index = buildList(items, index, items[index].indent, items[index].ordered, out);
    }
    out.push("</li>");
  }
  out.push(ordered ? "</ol>" : "</ul>");
  return index;
}

function codeBlockHtml(lang, code) {
  const trimmed = code.replace(/\n$/, "");
  const label = lang ? '<span class="code-lang">' + escapeHtml(lang) + "</span>" : "<span></span>";
  return '<div class="code-block"><div class="code-head">' + label +
    '<button class="copy-btn" type="button" data-code="' + encodeURIComponent(trimmed) + '">' +
    escapeHtml(t("action.copy")) + "</button></div><pre><code>" +
    highlightCode(trimmed, lang) + "</code></pre></div>";
}

/* ---------------- incremental rendering ---------------- */

// The one normalizer every entry point uses. The incremental renderer slices the text at
// offsets that have to be measured in the same coordinates the full renderer works in, so
// CRLF and the NUL placeholder marker are handled here and nowhere else (normalizing only
// inside renderMarkdown made stableBoundary cut the *raw* string at offsets computed for
// another string).
export function normalizeMarkdownText(text) {
  return String(text == null ? "" : text).replace(/\r\n?/g, "\n").replace(/\u0000/g, "");
}

// The one fence classifier the full renderer and the incremental boundary share. An opener
// has at most three leading spaces, a backtick opener may not carry a backtick in its info
// string (`` ```bad`info `` is content, not a fence), and a closing fence may only be
// followed by spaces. Divergence here is what made the two renderers disagree about where
// a block ends.
export function classifyFenceLine(line) {
  const match = /^(?: {0,3})(`{3,}|~{3,})[ \t]*(.*)$/.exec(String(line == null ? "" : line));
  if (!match) { return null; }
  const fence = match[1];
  const info = String(match[2] || "");
  if (fence[0] === "`" && info.indexOf("`") >= 0) { return null; }
  return { fence: fence, info: info.trim(), closing: /^[ \t]*$/.test(info) };
}

// Index of the last block boundary (a blank line) that is not inside a code fence.
// Everything before it is stable: rendering head and tail separately produces the
// same blocks as rendering the whole text, so a streaming answer can append to the
// head and only re-render the still-growing tail.
export function stableBoundary(text) {
  const source = normalizeMarkdownText(text);
  const lines = source.split("\n");
  let offset = 0;
  let split = 0;
  let fence = null;

  // A line that could still become a list item while the answer streams: "2", "2.",
  // "-" and so on. A boundary after a list item is not committed while the next line
  // is still undecidable, because renderMarkdown merges a loose list into one <ol>.
  const isListStart = function (line) {
    return LIST_RE.test(line) || /^\s*(?:\d+|[-*+])(?:[.)])?\s*$/.test(line);
  };

  const previousNonBlank = function (index) {
    for (let k = index - 1; k >= 0; k--) {
      if (lines[k].trim() !== "") { return lines[k]; }
    }
    return null;
  };
  const nextNonBlank = function (index) {
    for (let k = index + 1; k < lines.length; k++) {
      if (lines[k].trim() !== "") { return lines[k]; }
    }
    return null;
  };

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    // One classifier for both renderers: a "```js" line inside a block is content (so it
    // cannot close it), and an opener whose info string carries a backtick is not an opener.
    const fenceLine = classifyFenceLine(line);
    if (fence) {
      if (fenceLine && fenceLine.closing && fenceLine.fence[0] === fence[0] && fenceLine.fence.length >= fence.length) { fence = null; }
    }
    else if (fenceLine) {
      fence = fenceLine.fence;
    }

    const isLast = (i === lines.length - 1);
    if (!fence && !isLast && line.trim() === "" && offset + line.length + 1 < source.length) {
      // renderMarkdown merges a blank-line separated list into one <ol>, so a blank
      // line after a list item is only a block boundary once the next content is
      // known to be something else. Holding it in the tail while the answer streams
      // avoids showing two numbered lists that both start at 1.
      const before = previousNonBlank(i);
      if (before !== null && LIST_RE.test(before)) {
        const after = nextNonBlank(i);
        if (after !== null && !isListStart(after)) { split = offset + line.length + 1; }
      }
      else {
        split = offset + line.length + 1;
      }
    }
    offset += line.length + 1;
  }

  return split;
}

// Streaming helper: keep the html of the already-stable head, append only the newly
// stable blocks, and re-render just the growing tail. Joining the parts with "\n"
// mirrors renderMarkdown's own block separator, so the result is byte identical to a
// full render of the whole text (which the JS tests assert).
export function renderMarkdownIncremental(previous, text) {
  const state = previous || { headHtml: "", headLength: 0 };
  // Every offset below is measured in the normalized text, which is exactly what
  // renderMarkdown renders: mixing the raw stream into the arithmetic shifted the tail by
  // the characters normalization removes.
  const source = normalizeMarkdownText(text);
  // The head is append only: a boundary that moved backwards (a blank line that later
  // turned out to continue a list) must not make the tail re-render committed content.
  const split = Math.max(state.headLength, stableBoundary(source));

  let headHtml = state.headHtml;
  let headLength = state.headLength;
  if (split > headLength) {
    const chunk = renderMarkdown(source.slice(headLength, split));
    // Only join when there is something to join: an empty chunk used to append a
    // stray newline, which broke the byte-identical guarantee for blank lines.
    if (chunk) { headHtml = headHtml ? (headHtml + "\n" + chunk) : chunk; }
    headLength = split;
  }

  const tailText = source.slice(split);
  const tailHtml = tailText ? renderMarkdown(tailText) : "";
  const html = tailHtml ? (headHtml ? headHtml + "\n" + tailHtml : tailHtml) : headHtml;

  return { headHtml: headHtml, headLength: headLength, tailHtml: tailHtml, html: html };
}

function extractFencedBlocks(source, codes) {
  // Pull fenced code blocks out before any escaping. The rules mirror stableBoundary
  // exactly - an opener has at most three leading spaces, a closing fence may be *longer*
  // than the opening one (CommonMark) but not shorter, and an unterminated fence runs to
  // the end of the text - so the incremental renderer and the full render cannot disagree
  // about where a block ends (the previous regex required a closing fence of exactly the
  // same length, which swallowed the extra character of a longer closer into the code).
  const lines = source.split("\n");
  const kept = [];
  let i = 0;
  while (i < lines.length) {
    // The same classifier stableBoundary uses, so the two cannot disagree.
    const opener = classifyFenceLine(lines[i]);
    if (!opener) {
      kept.push(lines[i]);
      i++;
      continue;
    }
    const fence = opener.fence;
    let end = -1;
    for (let j = i + 1; j < lines.length; j++) {
      const closer = classifyFenceLine(lines[j]);
      if (closer && closer.closing && closer.fence[0] === fence[0] && closer.fence.length >= fence.length) { end = j; break; }
    }
    const last = end >= 0 ? end : lines.length;
    codes.push({ lang: String(opener.info || ""), code: lines.slice(i + 1, last).join("\n") });
    kept.push("\u0000CODE" + (codes.length - 1) + "\u0000");
    i = end >= 0 ? end + 1 : lines.length;
  }
  return kept.join("\n");
}

export function renderMarkdown(text) {
  // NUL is the marker character of the code placeholders, so it is removed from the input:
  // model text must not be able to forge a placeholder (that used to make the renderer
  // index an undefined block and throw). CRLF is normalized too, in the one shared helper.
  const source = normalizeMarkdownText(text);
  const codes = [];

  // 1. Pull fenced code blocks out before any escaping.
  let working = extractFencedBlocks(source, codes);

  // 2. Escape everything else so raw HTML cannot leak through.
  working = escapeHtml(working);

  const lines = working.split("\n");
  const out = [];
  let i = 0;
  let paragraph = [];

  function flushParagraph() {
    if (!paragraph.length) { return; }
    out.push("<p>" + paragraph.map(renderInline).join("<br>") + "</p>");
    paragraph = [];
  }

  while (i < lines.length) {
    const line = lines[i];

    const codeMarker = line.match(/^\u0000CODE(\d+)\u0000\s*$/);
    if (codeMarker) {
      flushParagraph();
      const block = codes[Number(codeMarker[1])];
      if (!block) {
        // Not a real placeholder (it cannot be forged any more, but the renderer must not
        // throw if one arrives anyway): show the line as text.
        out.push("<p>" + renderInline(line) + "</p>");
        i++;
        continue;
      }
      out.push(codeBlockHtml(block.lang, block.code));
      i++;
      continue;
    }

    if (/^\s*$/.test(line)) { flushParagraph(); i++; continue; }

    const heading = line.match(/^(#{1,6})\s+(.*?)\s*#*\s*$/);
    if (heading) {
      flushParagraph();
      const level = heading[1].length;
      out.push("<h" + level + ">" + renderInline(heading[2]) + "</h" + level + ">");
      i++;
      continue;
    }

    if (/^\s*(?:-\s*-\s*-+|\*\s*\*\s*\*+|_\s*_\s*_+)\s*$/.test(line)) {
      flushParagraph();
      out.push("<hr>");
      i++;
      continue;
    }

    // tables: a pipe row followed by a separator row
    if (line.indexOf("|") >= 0 && i + 1 < lines.length && /^\s*\|?[\s:|-]*-[\s:|-]*\|?\s*$/.test(lines[i + 1])) {
      const header = line.replace(/^\s*\|/, "").replace(/\|\s*$/, "").split("|").map(function (cell) { return cell.trim(); });
      const aligns = lines[i + 1].replace(/^\s*\|/, "").replace(/\|\s*$/, "").split("|").map(function (cell) {
        const value = cell.trim();
        if (/^:-+:$/.test(value)) { return "center"; }
        if (/^:-+/.test(value)) { return "left"; }
        if (/-+:$/.test(value)) { return "right"; }
        return "";
      });
      const rows = [];
      let j = i + 2;
      while (j < lines.length && lines[j].indexOf("|") >= 0 && !/^\s*$/.test(lines[j])) {
        rows.push(lines[j].replace(/^\s*\|/, "").replace(/\|\s*$/, "").split("|").map(function (cell) { return cell.trim(); }));
        j++;
      }
      flushParagraph();
      let table = "<table><thead><tr>";
      header.forEach(function (cell, index) {
        const align = aligns[index] ? ' style="text-align:' + aligns[index] + '"' : "";
        table += "<th" + align + ">" + renderInline(cell) + "</th>";
      });
      table += "</tr></thead><tbody>";
      rows.forEach(function (row) {
        table += "<tr>";
        header.forEach(function (cell, index) {
          const align = aligns[index] ? ' style="text-align:' + aligns[index] + '"' : "";
          table += "<td" + align + ">" + renderInline(row[index] === undefined ? "" : row[index]) + "</td>";
        });
        table += "</tr>";
      });
      table += "</tbody></table>";
      out.push(table);
      i = j;
      continue;
    }

    if (/^\s*&gt;\s?/.test(line)) {
      flushParagraph();
      const quoted = [];
      while (i < lines.length && /^\s*&gt;\s?/.test(lines[i])) {
        quoted.push(lines[i].replace(/^\s*&gt;\s?/, ""));
        i++;
      }
      out.push("<blockquote>" + quoted.map(renderInline).join("<br>") + "</blockquote>");
      continue;
    }

    if (LIST_RE.test(line)) {
      flushParagraph();
      const items = [];
      let j = i;
      while (j < lines.length) {
        const m = lines[j].match(LIST_RE);
        if (m) {
          items.push({ indent: m[1].replace(/\t/g, "    ").length, ordered: /^\d/.test(m[2]), text: m[3] });
          j++;
          continue;
        }
        if (/^\s*$/.test(lines[j]) && j + 1 < lines.length && LIST_RE.test(lines[j + 1])) { j++; continue; }
        break;
      }
      const buffer = [];
      buildList(items, 0, items[0].indent, items[0].ordered, buffer);
      out.push(buffer.join(""));
      i = j;
      continue;
    }

    paragraph.push(line);
    i++;
  }

  flushParagraph();
  return out.join("\n");
}
