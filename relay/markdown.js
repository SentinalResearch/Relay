/* ============================================================
   Relay — markdown.js
   Minimal, dependency-free markdown renderer for chat replies.
   Input is HTML-escaped first, so output is safe by default.
   Supports: headings, bold/italic/strike, inline code, fenced
   code blocks, links (http/https/mailto only), unordered and
   ordered lists, blockquotes, horizontal rules, pipe tables,
   paragraphs.
   Exposes: window.renderMarkdown(src) -> html string
   ============================================================ */
(function () {
  "use strict";

  const esc = (s) =>
    s.replace(/&/g, "&amp;").replace(/</g, "&lt;")
     .replace(/>/g, "&gt;").replace(/"/g, "&quot;");

  // Inline formatting on already-escaped text.
  function inline(s) {
    // protect code spans first so * and _ inside them stay literal
    const codes = [];
    s = s.replace(/`([^`\n]+)`/g, (_, c) => {
      codes.push(c);
      return `\u0000C${codes.length - 1}\u0000`;
    });
    // links — only safe schemes; text stays escaped
    s = s.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (m, t, u) =>
      /^(https?:|mailto:)/i.test(u)
        ? `<a href="${u}" target="_blank" rel="noopener noreferrer">${t}</a>`
        : t);
    s = s.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
    s = s.replace(/(^|[^*])\*([^*\n]+)\*(?!\*)/g, "$1<em>$2</em>");
    s = s.replace(/~~([^~]+)~~/g, "<del>$1</del>");
    // restore code spans
    s = s.replace(/\u0000C(\d+)\u0000/g, (_, i) => `<code>${codes[+i]}</code>`);
    return s;
  }

  window.renderMarkdown = function (src) {
    if (src === null || src === undefined) return "";
    const text = String(src);

    // 1. pull fenced code blocks out before escaping
    const blocks = [];
    const body = text.replace(/```([\w+-]*)[^\n]*\n?([\s\S]*?)(?:```|$)/g, (_, lang, code) => {
      blocks.push(
        `<pre class="md-pre"><code${lang ? ` data-lang="${esc(lang)}"` : ""}>` +
        `${esc(code.replace(/\n$/, ""))}</code></pre>`);
      return `\n\u0000B${blocks.length - 1}\u0000\n`;
    });

    // 2. escape everything, then parse blocks line by line
    const lines = esc(body).split("\n");
    const out = [];
    let list = null;          // "ul" | "ol" while a list is open
    let para = [];

    const flushPara = () => {
      if (para.length) { out.push(`<p>${inline(para.join("<br>"))}</p>`); para = []; }
    };
    const closeList = () => { if (list) { out.push(`</${list}>`); list = null; } };

    // ---- pipe tables ----
    // a header row followed by a |---|---| style divider line starts one
    const rawCells = (s) => {
      let t = s.trim();
      if (t.startsWith("|")) t = t.slice(1);
      if (t.endsWith("|")) t = t.slice(0, -1);
      return t.split("|").map((c) => c.trim());
    };
    const isDivider = (s) =>
      s.includes("|") && rawCells(s).length > 0 &&
      rawCells(s).every((c) => /^:?-{2,}:?$/.test(c));
    const tableRow = (s, tag, aligns) =>
      `<tr>${rawCells(s).map((c, k) => `<${tag}${aligns[k] ? ` style="text-align:${aligns[k]}"` : ""}>${inline(c)}</${tag}>`).join("")}</tr>`;

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const b = line.match(/^\u0000B(\d+)\u0000$/);
      if (b) { flushPara(); closeList(); out.push(blocks[+b[1]]); continue; }

      const h = line.match(/^(#{1,5})\s+(.*)$/);
      if (h) {
        flushPara(); closeList();
        const level = Math.min(h[1].length + 1, 6); // keep h1 for the page
        out.push(`<h${level} class="md-h">${inline(h[2])}</h${level}>`);
        continue;
      }

      if (/^\s*(---+|\*\*\*+|___+)\s*$/.test(line)) {
        flushPara(); closeList(); out.push("<hr>"); continue;
      }

      const q = line.match(/^\s*&gt;\s?(.*)$/);
      if (q) { flushPara(); closeList(); out.push(`<blockquote>${inline(q[1])}</blockquote>`); continue; }

      const ul = line.match(/^\s*[-*+]\s+(.*)$/);
      const ol = line.match(/^\s*\d{1,3}[.)]\s+(.*)$/);
      if (ul || ol) {
        flushPara();
        const want = ul ? "ul" : "ol";
        if (list !== want) { closeList(); out.push(`<${want}>`); list = want; }
        out.push(`<li>${inline(ul ? ul[1] : ol[1])}</li>`);
        continue;
      }

      // pipe table: header row + divider, then body rows
      if (line.includes("|") && isDivider(lines[i + 1] || "")) {
        flushPara(); closeList();
        const aligns = rawCells(lines[i + 1]).map((c) =>
          c.startsWith(":") && c.endsWith(":") ? "center"
          : c.endsWith(":") ? "right" : "");
        let html = '<table class="md-table"><thead><tr>' +
          rawCells(line).map((c, k) =>
            `<th${aligns[k] ? ` style="text-align:${aligns[k]}"` : ""}>${inline(c)}</th>`).join("") +
          "</tr></thead><tbody>";
        let j = i + 2;
        for (; j < lines.length && lines[j].includes("|") && !isDivider(lines[j]); j++) {
          html += tableRow(lines[j], "td", aligns);
        }
        html += "</tbody></table>";
        out.push(html);
        i = j - 1;
        continue;
      }

      if (line.trim() === "") { flushPara(); closeList(); continue; }

      para.push(line);
    }
    flushPara(); closeList();
    return out.join(""); // no whitespace between blocks — .msg-content is pre-wrap
  };
})();