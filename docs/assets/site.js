// kuraokami docs: a dependency-free single-page doc site.
// Pages are Markdown files in ../content, rendered in the browser by the small renderer below.
"use strict";

const NAV = [
  { title: "はじめに", items: [
    ["home", "ホーム"],
    ["introduction", "kuraokami とは"],
    ["install", "インストール"],
    ["quickstart", "クイックスタート"],
  ]},
  { title: "学ぶ", items: [
    ["terminal-basics", "ターミナルの基礎知識"],
    ["everyday", "日常の操作"],
    ["shell", "シェル統合とプリセット"],
    ["customize", "見た目のカスタマイズ"],
    ["animation", "アニメーションとシェーダー"],
    ["fastfetch", "fastfetch とロゴ"],
    ["images", "画像と動画"],
    ["agents", "AI エージェント"],
    ["editors", "エディタ連携 (Zed など)"],
  ]},
  { title: "リファレンス", items: [
    ["config", "設定リファレンス"],
    ["keybindings", "キーバインドとアクション"],
    ["sequences", "制御シーケンス"],
    ["cli", "コマンドライン"],
  ]},
  { title: "内部構造", items: [
    ["architecture", "全体アーキテクチャ"],
    ["vt-parser", "VT パーサと画面モデル"],
    ["reflow", "リフローとスクロールバック"],
    ["unicode", "Unicode と文字幅"],
    ["fonts", "フォントとシェーピング"],
    ["rendering", "GPU 描画と省電力"],
    ["input", "キーボード・IME"],
    ["graphics-protocol", "Kitty graphics と Sixel"],
    ["security", "セキュリティモデル"],
    ["performance", "パフォーマンス"],
    ["internals", "速さの理論と実装（詳解）"],
  ]},
  { title: "開発", items: [
    ["contributing", "ビルドとコードの歩き方"],
    ["troubleshooting", "トラブルシューティング"],
    ["references", "参考文献"],
  ]},
  { title: "開発ブログ", items: [
    ["blog", "記事一覧"],
    ["blog-2026-11-14", "11/14 Odin だけで書く"],
    ["blog-2026-11-15", "11/15 セキュリティ強化"],
    ["blog-2026-11-16", "11/16 IME のバグ"],
    ["blog-2026-11-16b", "11/16 動くロゴ"],
    ["blog-2026-11-25", "11/25 --shell"],
    ["blog-2026-11-28", "11/28 AI エージェント"],
    ["blog-2026-12-16", "12/16 パーサとセル"],
    ["blog-2026-12-17", "12/17 AVX2 と bash"],
    ["blog-2026-12-19", "12/19 消えない画像"],
    ["blog-2026-12-20", "12/20 行の遅延消去"],
    ["blog-2026-12-20b", "12/20 境界検査とファジング"],
    ["blog-2026-12-23", "12/23 Claude Code の起動演出とパネル"],
    ["blog-2026-12-23b", "12/23 減らないメモリ"],
  ]},
];

const PAGES = NAV.flatMap(s => s.items.map(([id, title]) => ({ id, title, section: s.title })));
const cache = new Map();
const $ = s => document.querySelector(s);

// ---------------------------------------------------------------- markdown

const esc = s => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

function slug(text) {
  return text.toLowerCase().replace(/<[^>]+>/g, "").replace(/[`*_~()[\]{}.,:;!?'"/\\|<>@#$%^&+=]/g, "")
    .trim().replace(/\s+/g, "-") || "section";
}

function inline(s) {
  // Protect code spans first so their content is never formatted.
  const codes = [];
  s = s.replace(/`([^`]+)`/g, (_, c) => { codes.push(c); return `\u0000${codes.length - 1}\u0000`; });
  s = esc(s);
  s = s.replace(/!\[([^\]]*)\]\(([^)\s]+)\)/g, (_, a, u) => `<img src="${u}" alt="${a}" loading="lazy">`);
  s = s.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_, t, u) => {
    const ext = /^https?:/.test(u);
    return `<a href="${u}"${ext ? ' target="_blank" rel="noopener"' : ""}>${t}</a>`;
  });
  s = s.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
  s = s.replace(/(^|[^*])\*([^*\s][^*]*)\*/g, "$1<em>$2</em>");
  s = s.replace(/~~([^~]+)~~/g, "<del>$1</del>");
  return s.replace(/\u0000(\d+)\u0000/g, (_, i) => `<code>${esc(codes[+i])}</code>`);
}

const KEYWORDS = {
  odin: "package import proc struct enum union map dynamic for in if else when switch case return defer do break continue using distinct bit_set foreign true false nil context cast transmute auto_cast",
  glsl: "void float int vec2 vec3 vec4 mat2 mat3 mat4 uniform in out return if else for sampler2D texture const",
  sh: "if then else elif fi for in do done while case esac function return export local exec alias set unset echo cd source",
  zsh: "if then else elif fi for in do done while case esac function return export local exec alias setopt bindkey zle autoload typeset print",
  jsonc: "true false null",
  ini: "true false",
};

function highlight(code, lang) {
  lang = (lang || "").toLowerCase();
  if (lang === "bash" || lang === "shell" || lang === "fish") lang = "sh";
  if (lang === "json") lang = "jsonc";
  const hashComment = ["sh", "zsh", "ini", "conf", "toml", "pkgbuild"].includes(lang);
  const slashComment = ["odin", "glsl", "c", "jsonc", "js"].includes(lang);
  if (!hashComment && !slashComment) return esc(code);
  const kw = KEYWORDS[lang] ? KEYWORDS[lang].split(" ") : [];
  const parts = [
    hashComment ? "#[^\\n]*" : "\\/\\/[^\\n]*",
    "\"(?:[^\"\\\\\\n]|\\\\.)*\"",
    "'(?:[^'\\\\\\n]|\\\\.)*'",
    "\\b\\d+(?:\\.\\d+)?\\b",
  ];
  if (kw.length) parts.push(`\\b(?:${kw.join("|")})\\b`);
  if (lang === "ini") parts.push("^[\\w.-]+(?=\\s*=)");
  const re = new RegExp(parts.join("|"), "gm");
  let out = "", last = 0, m;
  while ((m = re.exec(code))) {
    out += esc(code.slice(last, m.index));
    const t = m[0];
    const cls = t.startsWith("#") || t.startsWith("//") ? "c" : /^["']/.test(t) ? "s" : /^\d/.test(t) ? "n" : kw.includes(t) ? "k" : "p";
    out += `<span class="tok-${cls}">${esc(t)}</span>`;
    last = m.index + t.length;
  }
  return out + esc(code.slice(last));
}

const CALLOUT = {
  NOTE: ["note", "メモ"],
  PITFALL: ["pitfall", "落とし穴"],
  DEEPDIVE: ["deepdive", "さらに詳しく"],
  LEARN: ["learn", "このページで学ぶこと"],
  TIP: ["tip", "ヒント"],
};

function render(md) {
  const lines = md.replace(/\r/g, "").split("\n");
  const out = [];
  let i = 0;
  const para = [];
  const flush = () => { if (para.length) { out.push(`<p>${inline(para.join(" "))}</p>`); para.length = 0; } };

  while (i < lines.length) {
    const line = lines[i];

    const fence = line.match(/^```(\w+)?(?:\s+title="([^"]*)")?\s*$/);
    if (fence) {
      flush();
      const body = [];
      i++;
      while (i < lines.length && !/^```\s*$/.test(lines[i])) body.push(lines[i++]);
      i++;
      const lang = fence[1] || "";
      const title = fence[2] ? `<div class="code-title">${esc(fence[2])}</div>` : "";
      out.push(`<div class="code">${title}<button class="copy" aria-label="コピー">コピー</button><pre data-lang="${esc(lang)}"><code>${highlight(body.join("\n"), lang)}</code></pre></div>`);
      continue;
    }
    const h = line.match(/^(#{1,4})\s+(.*)$/);
    if (h) {
      flush();
      const lvl = h[1].length, text = h[2];
      const id = slug(text);
      out.push(`<h${lvl} id="${id}">${inline(text)}${lvl > 1 ? `<a class="anchor" href="#" data-anchor="${id}" aria-hidden="true">#</a>` : ""}</h${lvl}>`);
      i++;
      continue;
    }
    if (/^---+\s*$/.test(line)) { flush(); out.push("<hr>"); i++; continue; }
    if (/^</.test(line)) { // raw HTML block until a blank line
      flush();
      const block = [];
      while (i < lines.length && lines[i].trim() !== "") block.push(lines[i++]);
      out.push(block.join("\n"));
      continue;
    }
    if (/^>/.test(line)) {
      flush();
      const block = [];
      while (i < lines.length && /^>/.test(lines[i])) block.push(lines[i++].replace(/^>\s?/, ""));
      const c = block[0].match(/^\[!(\w+)\]\s*(.*)$/);
      if (c && CALLOUT[c[1]]) {
        const [cls, label] = CALLOUT[c[1]];
        const inner = render(block.slice(1).join("\n"));
        const title = c[2] || label;
        if (cls === "deepdive") {
          out.push(`<details class="callout deepdive"><summary><span class="callout-label">${label}</span><span class="callout-title">${inline(title)}</span></summary><div class="callout-body">${inner}</div></details>`);
        } else {
          out.push(`<div class="callout ${cls}"><div class="callout-label">${inline(title)}</div><div class="callout-body">${inner}</div></div>`);
        }
      } else {
        out.push(`<blockquote>${render(block.join("\n"))}</blockquote>`);
      }
      continue;
    }
    if (/^\|/.test(line) && i + 1 < lines.length && /^\|[\s:|-]+\|\s*$/.test(lines[i + 1])) {
      flush();
      const row = l => l.trim().replace(/^\||\|$/g, "").split(/(?<!\\)\|/).map(c => inline(c.trim().replace(/\\\|/g, "|")));
      const head = row(line);
      i += 2;
      const rows = [];
      while (i < lines.length && /^\|/.test(lines[i])) rows.push(row(lines[i++]));
      out.push(`<div class="table-wrap"><table><thead><tr>${head.map(c => `<th>${c}</th>`).join("")}</tr></thead><tbody>${rows.map(r => `<tr>${r.map(c => `<td>${c}</td>`).join("")}</tr>`).join("")}</tbody></table></div>`);
      continue;
    }
    const li = line.match(/^(\s*)([-*]|\d+\.)\s+(.*)$/);
    if (li) {
      flush();
      const ordered = /\d/.test(li[2]);
      const base = li[1].length;
      const items = [];
      while (i < lines.length) {
        const m = lines[i].match(/^(\s*)([-*]|\d+\.)\s+(.*)$/);
        if (m && m[1].length === base) { items.push([m[3]]); i++; continue; }
        if (m && m[1].length > base) { // nested list: collect its lines
          const nested = [];
          while (i < lines.length && (lines[i].match(/^(\s*)([-*]|\d+\.)\s+/) || [, ""])[1].length > base) nested.push(lines[i++].slice(base + 2));
          items[items.length - 1].push(render(nested.join("\n")));
          continue;
        }
        if (/^\s{2,}\S/.test(lines[i]) && items.length) { items[items.length - 1][0] += " " + lines[i].trim(); i++; continue; }
        break;
      }
      const tag = ordered ? "ol" : "ul";
      out.push(`<${tag}>${items.map(([t, ...rest]) => `<li>${inline(t)}${rest.join("")}</li>`).join("")}</${tag}>`);
      continue;
    }
    if (line.trim() === "") { flush(); i++; continue; }
    para.push(line.trim());
    i++;
  }
  flush();
  return out.join("\n");
}

// ---------------------------------------------------------------- pages

async function load(id) {
  if (cache.has(id)) return cache.get(id);
  const res = await fetch(`content/${id}.md`);
  if (!res.ok) throw new Error(`${id}: ${res.status}`);
  const text = await res.text();
  cache.set(id, text);
  return text;
}

function buildSidebar(current) {
  const sb = $("#sidebar");
  sb.innerHTML = NAV.map(s => `<div class="nav-section"><div class="nav-title">${s.title}</div>${
    s.items.map(([id, t]) => `<a class="nav-link${id === current ? " active" : ""}" href="#/${id}">${t}</a>`).join("")}</div>`).join("");
}

function buildToc() {
  const hs = [...document.querySelectorAll("#content h2, #content h3")];
  const toc = $("#toc");
  if (hs.length < 2) { toc.innerHTML = ""; return; }
  toc.innerHTML = `<div class="toc-title">このページの内容</div>` + hs.map(h =>
    `<a class="toc-link lvl${h.tagName[1]}" href="#" data-anchor="${h.id}">${esc([...h.childNodes].filter(n => !n.dataset?.anchor).map(n => n.textContent).join(""))}</a>`).join("");
  const links = [...toc.querySelectorAll(".toc-link")];
  const obs = new IntersectionObserver(entries => {
    for (const e of entries) if (e.isIntersecting) {
      links.forEach(l => l.classList.toggle("active", l.dataset.anchor === e.target.id));
    }
  }, { rootMargin: "-80px 0px -70% 0px" });
  hs.forEach(h => obs.observe(h));
}

function pager(id) {
  const i = PAGES.findIndex(p => p.id === id);
  const prev = PAGES[i - 1], next = PAGES[i + 1];
  return `<nav class="pager">${prev ? `<a class="prev" href="#/${prev.id}"><span>前へ</span>${prev.title}</a>` : "<span></span>"}${
    next ? `<a class="next" href="#/${next.id}"><span>次へ</span>${next.title}</a>` : ""}</nav>`;
}

function scrollToAnchor(anchor) {
  const el = anchor && document.getElementById(anchor);
  if (el) el.scrollIntoView({ behavior: "smooth", block: "start" });
  else window.scrollTo(0, 0);
}

async function route() {
  let raw = location.hash.replace(/^#\/?/, "");
  try { raw = decodeURIComponent(raw); } catch {} // a lone "%"
  const [name, anchor] = raw.split(":");
  const page = PAGES.find(p => p.id === name);
  const id = page ? name : "home"; // only names from the list get into the page: anybody can write a link
  buildSidebar(id);
  document.body.classList.remove("nav-open");
  const content = $("#content");
  try {
    const md = await load(id);
    content.innerHTML = `<article class="${id === "home" ? "home" : "doc"}">${
      page && id !== "home" ? `<div class="crumb">${page.section}</div>` : ""}${render(md)}</article>${id !== "home" ? pager(id) : ""}
      <footer class="foot">kuraokami ドキュメント · <a href="https://github.com/TatsuyaM2667/kuraokami/blob/main/docs/content/${id}.md" target="_blank" rel="noopener">このページを GitHub で編集</a> · GPL-3.0-or-later</footer>`;
  } catch (e) {
    content.innerHTML = `<article class="doc"><h1>ページが見つかりません</h1><p>${esc(String(e))}</p><p><a href="#/">ホームへ戻る</a></p></article>`;
  }
  document.title = `${page && id !== "home" ? page.title + " – " : ""}kuraokami ドキュメント`;
  buildToc();
  scrollToAnchor(anchor);
}

// In-page anchors (headings, TOC) without breaking the hash router.
document.addEventListener("click", e => {
  const a = e.target.closest("[data-anchor]");
  if (a) {
    e.preventDefault();
    const id = (location.hash.replace(/^#\/?/, "").split(":")[0]) || "home";
    history.replaceState(null, "", `#/${id}:${a.dataset.anchor}`);
    scrollToAnchor(a.dataset.anchor);
    return;
  }
  const btn = e.target.closest(".copy");
  if (btn) {
    const code = btn.parentElement.querySelector("code").innerText;
    navigator.clipboard?.writeText(code).then(() => { btn.textContent = "コピーしました"; setTimeout(() => btn.textContent = "コピー", 1500); });
  }
});

// ---------------------------------------------------------------- search

let index = null;
async function buildIndex() {
  if (index) return index;
  index = [];
  await Promise.all(PAGES.map(async p => {
    let md = "";
    try { md = await load(p.id); } catch { return; }
    let head = p.title, anchor = "", buf = [];
    const push = () => index.push({ page: p, head, anchor, text: buf.join(" ").replace(/[`*#>|[\]()!-]/g, " ").replace(/\s+/g, " ") });
    for (const line of md.split("\n")) {
      const h = line.match(/^#{2,3}\s+(.*)$/);
      if (h) { push(); head = h[1]; anchor = slug(h[1]); buf = []; } else buf.push(line);
    }
    push();
  }));
  return index;
}

let results = [], sel = 0;
function showResults(q) {
  const ul = $("#search-results");
  q = q.trim().toLowerCase();
  if (!q) { ul.innerHTML = ""; results = []; return; }
  const terms = q.split(/\s+/);
  results = index.map(r => {
    const hay = (r.head + " " + r.text).toLowerCase();
    if (!terms.every(t => hay.includes(t))) return null;
    const score = terms.reduce((s, t) => s + (r.head.toLowerCase().includes(t) ? 10 : 0) + (r.page.title.toLowerCase().includes(t) ? 5 : 0), 0);
    return { r, score };
  }).filter(Boolean).sort((a, b) => b.score - a.score).slice(0, 30).map(x => x.r);
  sel = 0;
  ul.innerHTML = results.length ? results.map((r, i) => {
    const pos = r.text.toLowerCase().indexOf(terms[0]);
    const snip = pos < 0 ? r.text.slice(0, 90) : "…" + r.text.slice(Math.max(0, pos - 30), pos + 60) + "…";
    return `<li class="${i === 0 ? "sel" : ""}" data-i="${i}"><div class="r-page">${r.page.section} › ${r.page.title}</div><div class="r-head">${esc(r.head)}</div><div class="r-snip">${esc(snip)}</div></li>`;
  }).join("") : `<li class="empty">「${esc(q)}」に一致する項目はありません</li>`;
}

function openResult(i) {
  const r = results[i];
  if (!r) return;
  closeSearch();
  location.hash = `#/${r.page.id}${r.anchor ? ":" + r.anchor : ""}`;
}

async function openSearch() {
  $("#search-overlay").hidden = false;
  const input = $("#search-input");
  input.value = "";
  input.focus();
  $("#search-results").innerHTML = `<li class="empty">索引を作成中…</li>`;
  await buildIndex();
  showResults(input.value);
}
function closeSearch() { $("#search-overlay").hidden = true; }

$("#search-btn").addEventListener("click", openSearch);
$("#search-input").addEventListener("input", e => showResults(e.target.value));
$("#search-results").addEventListener("click", e => { const li = e.target.closest("li[data-i]"); if (li) openResult(+li.dataset.i); });
$("#search-overlay").addEventListener("click", e => { if (e.target.id === "search-overlay") closeSearch(); });
document.addEventListener("keydown", e => {
  if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "k") { e.preventDefault(); openSearch(); return; }
  if ($("#search-overlay").hidden) return;
  const lis = [...document.querySelectorAll("#search-results li[data-i]")];
  if (e.key === "Escape") closeSearch();
  else if (e.key === "ArrowDown" || e.key === "ArrowUp") {
    e.preventDefault();
    sel = Math.max(0, Math.min(lis.length - 1, sel + (e.key === "ArrowDown" ? 1 : -1)));
    lis.forEach((l, i) => l.classList.toggle("sel", i === sel));
    lis[sel]?.scrollIntoView({ block: "nearest" });
  } else if (e.key === "Enter") openResult(sel);
});

// ---------------------------------------------------------------- chrome

$("#theme-btn").addEventListener("click", () => {
  const t = document.documentElement.dataset.theme === "dark" ? "light" : "dark";
  document.documentElement.dataset.theme = t;
  try { localStorage.setItem("kuraokami-docs-theme", t); } catch {}
});
$("#menu-btn").addEventListener("click", () => document.body.classList.toggle("nav-open"));
window.addEventListener("hashchange", route);
route();
