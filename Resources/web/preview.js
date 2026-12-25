'use strict';
// Renders Markdown block by block. Only blocks whose HTML changed touch the DOM, and the heavy
// libraries (highlight.js, KaTeX, Mermaid) load the first time a document needs them.
window.marka = (() => {
  const content = document.getElementById('marka-content');
  const dropMark = document.getElementById('marka-drop');
  const dark = matchMedia('(prefers-color-scheme: dark)');
  const post = (m) => window.webkit?.messageHandlers?.marka?.postMessage(m);

  let blocks = [];          // { html, el, start, end } in document order; lines are 0-based, end exclusive
  let base = null;          // directory URL of the document, or null when it is unsaved
  let syncing = false;
  let printing = false;
  let pending = new Set();  // async decorations still running

  // ---------- Markdown ----------

  const md = window.markdownit({ html: true, linkify: true, highlight: null })
    .use(window.markdownitTaskLists)
    .use(window.markdownitFootnote);
  // Without this, bare file names such as README.md turn into links (.md is a real TLD).
  md.linkify.set({ fuzzyLink: false });
  const esc = md.utils.escapeHtml;

  md.inline.ruler.before('escape', 'math', (state, silent) => {
    const s = state.src, p = state.pos;
    if (s[p] !== '$') return false;
    const double = s[p + 1] === '$';
    const open = double ? 2 : 1;
    if (!double && /\s/.test(s[p + 1] ?? ' ')) return false;
    let q = p + open;
    for (;;) {
      q = s.indexOf('$', q);
      if (q < 0 || q >= state.posMax) return false;
      let slashes = 0;
      while (s[q - 1 - slashes] === '\\') slashes++;
      if (slashes % 2 === 0) break;
      q++;
    }
    if (q === p + open) return false;
    if (double ? s[q + 1] !== '$' : (/\s/.test(s[q - 1]) || /[0-9]/.test(s[q + 1] ?? ''))) return false;
    if (!silent) {
      const t = state.push('math', '', 0);
      t.content = s.slice(p + open, q);
      t.meta = { display: double };
    }
    state.pos = q + open;
    return true;
  });

  md.block.ruler.before('fence', 'math_block', (state, start, end, silent) => {
    const line = (n) => state.src.slice(state.bMarks[n] + state.tShift[n], state.eMarks[n]);
    if (state.sCount[start] - state.blkIndent >= 4) return false;
    const first = line(start).trim();
    if (!first.startsWith('$$')) return false;
    let next = start, tex;
    if (first.length > 4 && first.endsWith('$$')) {
      tex = first.slice(2, -2);
      if (tex.includes('$$')) return false;
    } else {
      if (first.slice(2).includes('$$')) return false;
      const lines = [first.slice(2)];
      let closed = false;
      while (++next < end) {
        if (state.sCount[next] < state.blkIndent) break;
        const l = line(next).trimEnd();
        if (l.endsWith('$$')) { lines.push(l.slice(0, -2)); closed = true; break; }
        lines.push(l);
      }
      if (!closed) return false;
      tex = lines.join('\n');
    }
    if (silent) return true;
    state.line = next + 1;
    const t = state.push('math', '', 0);
    t.block = true;
    t.content = tex;
    t.meta = { display: true };
    t.map = [start, state.line];
    return true;
  }, { alt: ['paragraph', 'blockquote', 'list'] });

  md.renderer.rules.math = (tokens, i) => {
    const t = tokens[i];
    const tag = t.block ? 'div' : 'span';
    return `<${tag} class="marka-math" data-display="${t.meta.display ? 1 : 0}">${esc(t.content)}</${tag}>`;
  };
  md.renderer.rules.fence = (tokens, i) => {
    const t = tokens[i];
    const lang = t.info.trim().split(/\s+/)[0].toLowerCase();
    if (lang === 'mermaid') return `<div class="marka-mermaid"><pre>${esc(t.content)}</pre></div>`;
    return `<pre><code data-lang="${esc(lang)}">${esc(t.content)}</code></pre>`;
  };

  const VOID = /^(area|base|br|col|embed|hr|img|input|link|meta|source|track|wbr)$/i;
  function tagBalance(html) {
    let depth = 0;
    const tags = html.replace(/<!--[\s\S]*?(-->|$)/g, '')
      .matchAll(/<(\/?)([a-z][a-z0-9-]*)(?:"[^"]*"|'[^']*'|[^'">])*?(\/?)>/gi);
    for (const [, close, name, self] of tags) {
      if (VOID.test(name) || self) continue;
      depth += close ? -1 : 1;
    }
    return depth;
  }

  // Splits the document into top-level blocks. Raw HTML that opens in one block and closes in a
  // later one (<details>, <div align="center">) keeps everything in between in a single block.
  function split(text) {
    const out = [];
    const front = /^---[ \t]*\r?\n([\s\S]*?)\r?\n(?:---|\.\.\.)[ \t]*(?:\r?\n|$)/.exec(text);
    if (front) {
      const lines = front[0].split('\n').length - (front[0].endsWith('\n') ? 1 : 0);
      out.push({ html: `<pre class="marka-front"><code data-lang="yaml">${esc(front[1])}</code></pre>`, start: 0, end: lines });
      text = '\n'.repeat(lines) + text.slice(front[0].length);
    }
    const env = {};
    const tokens = md.parse(text, env);
    let group = [], depth = 0, htmlDepth = 0, start = 0, end = 0;
    for (const t of tokens) {
      if (!group.length) { start = t.map ? t.map[0] : end; }
      group.push(t);
      if (t.map) end = Math.max(end, t.map[1]);
      depth += t.nesting;
      if (depth === 0 && t.type === 'html_block') htmlDepth = Math.max(0, htmlDepth + tagBalance(t.content));
      if (depth === 0 && htmlDepth === 0) {
        out.push({ html: md.renderer.render(group, md.options, env), start, end });
        group = [];
      }
    }
    if (group.length) out.push({ html: md.renderer.render(group, md.options, env), start, end });
    return out;
  }

  // ---------- Sanitizing ----------

  function resolve(url) {
    if (/^[a-z][a-z0-9+.-]*:/i.test(url) || url.startsWith('#')) return url;
    if (url.startsWith('//')) return 'https:' + url;
    if (!base) return null;
    try { return new URL(url, base).href; } catch { return null; }
  }
  DOMPurify.addHook('afterSanitizeAttributes', (node) => {
    for (const a of ['src', 'href']) {
      if (!node.hasAttribute?.(a) || node.namespaceURI !== 'http://www.w3.org/1999/xhtml') continue;
      const r = resolve(node.getAttribute(a));
      if (r === null) node.removeAttribute(a); else node.setAttribute(a, r);
    }
    node.removeAttribute?.('srcset');
  });
  const sanitize = (html) => DOMPurify.sanitize(html, {
    RETURN_DOM_FRAGMENT: true,
    FORBID_TAGS: ['style', 'form', 'button', 'textarea', 'select'],
  });

  // ---------- Decorations ----------

  const loads = {};
  function load(file) {
    return loads[file] ??= new Promise((ok, fail) => {
      const css = file.endsWith('.css');
      const el = document.createElement(css ? 'link' : 'script');
      if (css) { el.rel = 'stylesheet'; el.href = 'marka://app/vendor/' + file; } else el.src = 'marka://app/vendor/' + file;
      el.onload = ok; el.onerror = () => fail(new Error('Could not load ' + file));
      document.head.append(el);
    });
  }
  function track(promise) {
    const p = promise.catch((e) => console.error(e)).finally(() => pending.delete(p));
    pending.add(p);
  }

  async function highlight(codes) {
    await load('highlight.min.js');
    for (const c of codes) {
      const lang = c.dataset.lang;
      if (!hljs.getLanguage(lang) || c.textContent.length > 200000) continue;
      c.innerHTML = hljs.highlight(c.textContent, { language: lang, ignoreIllegals: true }).value;
    }
  }
  async function math(nodes) {
    await Promise.all([load('katex.min.js'), load('katex.min.css')]);
    for (const n of nodes) {
      const tex = n.textContent;
      katex.render(tex, n, { displayMode: n.dataset.display === '1', throwOnError: false, trust: false, maxExpand: 500, maxSize: 50 });
    }
  }

  const svgCache = new Map();
  let mermaidId = 0, mermaidTheme = null, mermaidQueue = Promise.resolve();
  function drawMermaid(node, source) {
    node.markaSource = source;
    const job = mermaidQueue.then(async () => {
      await load('mermaid.min.js');
      if (node.markaSource !== source) return;
      const theme = dark.matches && !printing ? 'dark' : 'default';
      if (theme !== mermaidTheme) {
        mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme, suppressErrorRendering: true });
        mermaidTheme = theme;
      }
      const key = theme + '\n' + source;
      const id = 'marka-mermaid-' + ++mermaidId;
      try {
        let svg = svgCache.get(key);
        if (!svg) {
          svg = (await mermaid.render(id, source)).svg;
          if (svgCache.size > 60) svgCache.clear();
          svgCache.set(key, svg);
        }
        node.innerHTML = svg;
      } catch (e) {
        document.getElementById('d' + id)?.remove();
        const pre = document.createElement('pre'); pre.textContent = source;
        const msg = document.createElement('p'); msg.className = 'marka-error';
        msg.textContent = 'Mermaid: ' + String(e?.message ?? e).split('\n')[0];
        node.replaceChildren(msg, pre);
      }
    });
    mermaidQueue = job.catch(() => {});
    track(job);
  }

  const ALERT = /^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*/;
  function decorate(root, oldDiagram) {
    const codes = [...root.querySelectorAll('code[data-lang]')].filter((c) => c.dataset.lang);
    if (codes.length) track(highlight(codes));
    const maths = [...root.querySelectorAll('.marka-math')];
    if (maths.length) track(math(maths));
    for (const m of root.querySelectorAll('.marka-mermaid')) {
      const source = m.textContent;
      if (oldDiagram) { m.innerHTML = oldDiagram; oldDiagram = null; }  // avoids a flash while typing
      drawMermaid(m, source);
    }
    for (const q of root.querySelectorAll('blockquote')) {
      const first = q.querySelector(':scope > p:first-child')?.firstChild;
      const hit = first?.nodeType === 3 && ALERT.exec(first.data);
      if (!hit) continue;
      first.data = first.data.slice(hit[0].length);
      const kind = hit[1].toLowerCase();
      q.classList.add('marka-alert', 'marka-' + kind);
      const title = document.createElement('p');
      title.className = 'marka-alert-title';
      title.textContent = kind[0].toUpperCase() + kind.slice(1);
      q.prepend(title);
    }
    for (const t of root.querySelectorAll('table')) {
      const wrap = document.createElement('div'); wrap.className = 'marka-table';
      t.replaceWith(wrap); wrap.append(t);
    }
  }

  // ---------- Rendering ----------

  function render(text, directory) {
    const newBase = directory ? 'marka://doc' + directory.split('/').map(encodeURIComponent).join('/').replace(/\/?$/, '/') : null;
    if (newBase !== base) { base = newBase; content.replaceChildren(); blocks = []; }
    const next = split(text);
    let a = 0, z = 0;
    const max = Math.min(blocks.length, next.length);
    while (a < max && blocks[a].html === next[a].html) a++;
    while (z < max - a && blocks[blocks.length - 1 - z].html === next[next.length - 1 - z].html) z++;

    const removed = blocks.slice(a, blocks.length - z);
    const diagrams = removed.map((b) => b.el.querySelector('.marka-mermaid > svg')).filter(Boolean);
    const added = next.slice(a, next.length - z);
    const frag = document.createDocumentFragment();
    for (const b of added) {
      b.el = document.createElement('div');
      b.el.className = 'marka-block';
      b.el.append(sanitize(b.html));
      decorate(b.el, diagrams.length === 1 ? diagrams.pop().outerHTML : null);
      frag.append(b.el);
    }
    const before = z ? blocks[blocks.length - z].el : null;
    removed.forEach((b) => b.el.remove());
    content.insertBefore(frag, before);
    for (let i = 0; i < a; i++) next[i].el = blocks[i].el;
    for (let i = 1; i <= z; i++) next[next.length - i].el = blocks[blocks.length - i].el;
    blocks = next;
    return { blocks: blocks.length, replaced: added.length };
  }

  async function settle() {
    while (pending.size) await Promise.all([...pending]);
    const imgs = [...document.images].filter((i) => !i.complete);
    await Promise.race([
      Promise.all(imgs.map((i) => new Promise((r) => { i.onload = i.onerror = r; }))),
      new Promise((r) => setTimeout(r, 5000)),
    ]);
    await document.fonts.ready;
    return true;
  }

  function redrawDiagrams() {
    for (const m of content.querySelectorAll('.marka-mermaid')) if (m.markaSource) drawMermaid(m, m.markaSource);
  }
  dark.addEventListener('change', redrawDiagrams);

  async function setPrinting(on) {
    printing = on;
    document.documentElement.classList.toggle('marka-print', on);
    redrawDiagrams();
    return settle();
  }

  // ---------- Scroll sync: line <-> y, interpolated inside each block ----------

  const topOf = (b) => b.el.getBoundingClientRect().top + scrollY;
  function firstBlock(test) {  // binary search: first block for which test is true
    let lo = 0, hi = blocks.length;
    while (lo < hi) { const m = (lo + hi) >> 1; if (test(blocks[m])) hi = m; else lo = m + 1; }
    return lo;
  }
  function yForLine(line) {
    const i = firstBlock((b) => b.start > line) - 1;
    if (i < 0) return 0;
    const b = blocks[i], n = blocks[i + 1];
    const y0 = topOf(b), y1 = n ? topOf(n) : y0 + b.el.offsetHeight;
    const l1 = n ? n.start : b.end;
    return y0 + (y1 - y0) * Math.min(1, (line - b.start) / Math.max(1, l1 - b.start));
  }
  function lineForY(y) {
    const i = firstBlock((b) => topOf(b) > y) - 1;
    if (i < 0) return 0;
    const b = blocks[i], n = blocks[i + 1];
    const y0 = topOf(b), y1 = n ? topOf(n) : y0 + b.el.offsetHeight;
    const l1 = n ? n.start : b.end;
    return b.start + (l1 - b.start) * Math.min(1, (y - y0) / Math.max(1, y1 - y0));
  }
  let quietUntil = 0;
  function scrollToLine(line) {
    quietUntil = performance.now() + 150;
    scrollTo(0, line <= 0 ? 0 : yForLine(line) - 24);
  }
  const topLine = () => scrollY <= 0 ? 0 : lineForY(scrollY + 24);
  addEventListener('scroll', () => {
    if (syncing && performance.now() > quietUntil) post({ type: 'scroll', line: topLine() });
  }, { passive: true });

  // ---------- Dropping images onto the preview ----------

  // Returns the source line to insert after, and marks that spot.
  function showDrop(clientY) {
    const y = clientY + scrollY;
    let i = firstBlock((b) => { const r = topOf(b); return r + b.el.offsetHeight / 2 > y; });
    const prev = blocks[i - 1];
    dropMark.hidden = false;
    dropMark.style.top = (prev ? topOf(prev) + prev.el.offsetHeight + 4 : (blocks[0] ? topOf(blocks[0]) - 8 : 24)) + 'px';
    return prev ? prev.end : 0;
  }
  const hideDrop = () => { dropMark.hidden = true; };

  // ---------- Links ----------

  const slug = (s) => s.trim().toLowerCase().replace(/[^\p{L}\p{N}\p{M}_\- ]/gu, '').replace(/ /g, '-');
  function goTo(hash) {
    let id = hash.replace(/^#/, '');
    try { id = decodeURIComponent(id); } catch {}
    let target = null;
    const seen = {};
    for (const h of content.querySelectorAll('h1,h2,h3,h4,h5,h6')) {
      const s = slug(h.textContent);
      const n = seen[s] = (seen[s] ?? -1) + 1;
      if ((n ? s + '-' + n : s) === id.toLowerCase()) { target = h; break; }
    }
    target ??= document.getElementById(id) ?? document.getElementsByName(id)[0];
    if (target) target.scrollIntoView(); else if (!id || id === 'top') scrollTo(0, 0);
  }
  document.addEventListener('click', (e) => {
    const a = e.target.closest?.('a');
    if (!a) return;
    e.preventDefault();
    const href = a.getAttribute('href') ?? a.getAttribute('xlink:href');
    if (!href) return;
    if (href.startsWith('#')) goTo(href); else post({ type: 'link', href });
  });

  return {
    render, settle, setPrinting, scrollToLine, topLine, showDrop, hideDrop, goTo,
    setSyncing: (on) => { syncing = on; },
  };
})();
