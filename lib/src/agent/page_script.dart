/// JavaScript injected (per call) into pages driven by [AgentPage].
///
/// `window.__bcef` provides:
/// - `snapshot({fullPage, maxNodes})`: a compact, LLM-friendly outline of the
///   page where every interactive element gets a ref (`@12`).
/// - `resolve(target)`: `@12` ref, `text=Sign in`, or a CSS selector (also
///   searched inside open shadow roots and same-origin iframes).
/// - `point(target)`: scrolls the element into view and returns its center in
///   top-level viewport CSS pixels, for trusted CDP mouse input.
library;

const String agentPageScript = r'''
(() => {
  if (window.__bcef && window.__bcef.v === 1) return;
  const SKIP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'HEAD', 'META', 'LINK']);
  const TEXT_TAGS = new Set(['P', 'LI', 'TD', 'TH', 'DT', 'DD', 'LABEL', 'SPAN', 'DIV', 'BLOCKQUOTE', 'PRE', 'CODE', 'STRONG', 'EM', 'B', 'I', 'SMALL', 'FIGCAPTION', 'CAPTION', 'LEGEND']);
  let refs = new Map();

  const clean = (s, max = 160) => {
    s = (s || '').replace(/\s+/g, ' ').trim();
    return s.length > max ? s.slice(0, max - 1) + '…' : s;
  };

  function roleOf(el) {
    const explicit = el.getAttribute('role');
    if (explicit) return explicit.split(/\s+/)[0];
    const t = el.tagName;
    if (t === 'A' && el.hasAttribute('href')) return 'link';
    if (t === 'BUTTON' || t === 'SUMMARY') return 'button';
    if (t === 'INPUT') {
      const ty = (el.type || 'text').toLowerCase();
      if (ty === 'hidden') return null;
      if (['button', 'submit', 'reset', 'image', 'file'].includes(ty)) return 'button';
      if (ty === 'checkbox') return 'checkbox';
      if (ty === 'radio') return 'radio';
      if (ty === 'range') return 'slider';
      if (ty === 'number') return 'spinbutton';
      if (ty === 'search') return 'searchbox';
      return 'textbox';
    }
    if (t === 'TEXTAREA') return 'textbox';
    if (t === 'SELECT') return el.multiple ? 'listbox' : 'combobox';
    if (t === 'OPTION') return 'option';
    if (/^H[1-6]$/.test(t)) return 'heading';
    if (t === 'IMG') return el.getAttribute('alt') ? 'img' : null;
    if (t === 'IFRAME' || t === 'FRAME') return 'iframe';
    if (t === 'DIALOG') return 'dialog';
    if (t === 'NAV') return 'navigation';
    if (t === 'MAIN') return 'main';
    if (t === 'ASIDE') return 'complementary';
    if (t === 'SEARCH') return 'search';
    if (t === 'UL' || t === 'OL' || t === 'MENU') return 'list';
    if (t === 'TABLE') return 'table';
    if (t === 'FORM' && (el.hasAttribute('aria-label') || el.hasAttribute('aria-labelledby'))) return 'form';
    if (el.isContentEditable && el.getAttribute('contenteditable') !== null) return 'textbox';
    if (el.hasAttribute('onclick') || (el.hasAttribute('tabindex') && el.tabIndex >= 0)) return 'clickable';
    return null;
  }

  // Containers shown as a header line with their contents indented.
  const SECTIONS = new Set(['navigation', 'main', 'banner', 'contentinfo', 'complementary', 'search', 'form', 'region', 'list', 'table', 'grid', 'menu', 'menubar', 'tablist', 'tabpanel', 'alert', 'alertdialog']);
  // Explicit roles that only describe their text.
  const TEXTUAL = new Set(['listitem', 'row', 'cell', 'gridcell', 'columnheader', 'rowheader', 'paragraph', 'generic', 'none', 'presentation', 'group', 'article', 'status', 'note']);

  const INTERACTIVE = new Set(['link', 'button', 'checkbox', 'radio', 'slider', 'spinbutton', 'searchbox', 'textbox', 'combobox', 'listbox', 'option', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'tab', 'switch', 'treeitem', 'clickable']);

  function nameOf(el, role) {
    const aria = el.getAttribute('aria-label');
    if (aria) return clean(aria);
    const by = el.getAttribute('aria-labelledby');
    if (by) {
      const text = by.split(/\s+/).map((id) => {
        const n = el.ownerDocument.getElementById(id);
        return n ? n.innerText || n.textContent : '';
      }).join(' ');
      if (clean(text)) return clean(text);
    }
    if (el.labels && el.labels.length) {
      const text = Array.from(el.labels).map((l) => l.innerText).join(' ');
      if (clean(text)) return clean(text);
    }
    if (role === 'img') return clean(el.getAttribute('alt'));
    if (el.tagName === 'INPUT' && ['button', 'submit', 'reset'].includes(el.type)) return clean(el.value);
    if (role === 'textbox' || role === 'searchbox' || role === 'combobox' || role === 'spinbutton') {
      return clean(el.getAttribute('placeholder') || el.getAttribute('title') || el.getAttribute('name'));
    }
    const text = clean(el.innerText || el.textContent);
    if (text) return text;
    return clean(el.getAttribute('title') || el.getAttribute('name') || '');
  }

  // Name from aria-label(ledby) only: containers have no name from content.
  function labelOf(el) {
    const aria = el.getAttribute('aria-label');
    if (aria) return clean(aria);
    const by = el.getAttribute('aria-labelledby');
    if (!by) return '';
    return clean(by.split(/\s+/).map((id) => {
      const n = el.ownerDocument.getElementById(id);
      return n ? n.innerText || n.textContent : '';
    }).join(' '));
  }

  function isVisible(el, rect) {
    if (rect.width <= 0 || rect.height <= 0) return false;
    const st = el.ownerDocument.defaultView.getComputedStyle(el);
    return st.visibility !== 'hidden' && st.display !== 'none' && parseFloat(st.opacity || '1') > 0;
  }

  function ownText(el) {
    let s = '';
    for (const n of el.childNodes) if (n.nodeType === 3) s += n.nodeValue + ' ';
    return clean(s, 300);
  }

  function snapshot(opts) {
    const fullPage = !!(opts && opts.fullPage);
    const maxNodes = (opts && opts.maxNodes) || 800;
    refs = new Map();
    let next = 1;
    let hiddenBelow = 0;
    const lines = [];
    const nodes = [];
    const vw = window.innerWidth;
    const vh = window.innerHeight;

    const walk = (root, ox, oy, depth) => {
      const kids = root.children ? Array.from(root.children) : [];
      for (const el of kids) {
        if (nodes.length >= maxNodes) return;
        if (SKIP.has(el.tagName)) continue;
        // Hidden from assistive tech and from input.
        if (el.getAttribute('aria-hidden') === 'true' || el.inert) continue;
        const rect = el.getBoundingClientRect();
        const visible = isVisible(el, rect);
        const x = rect.left + ox;
        const y = rect.top + oy;
        const inView = x < vw && y < vh && x + rect.width > 0 && y + rect.height > 0;
        let role = visible ? roleOf(el) : null;
        if (role && TEXTUAL.has(role)) role = null;
        let childDepth = depth;
        if (role && (fullPage || inView)) {
          const pad = '  '.repeat(depth);
          if (INTERACTIVE.has(role)) {
            const ref = next++;
            refs.set(ref, el);
            const name = nameOf(el, role);
            const node = { ref, role, name, x: x + rect.width / 2, y: y + rect.height / 2 };
            let line = `${pad}@${ref} ${role}`;
            if (name) line += ` "${name}"`;
            if ('value' in el && ['textbox', 'searchbox', 'combobox', 'spinbutton', 'slider'].includes(role) && el.type !== 'password') {
              node.value = clean(String(el.value), 120);
              line += ` value="${node.value}"`;
            }
            if (el.type === 'password') line += ' [password]';
            if (el.checked || el.getAttribute('aria-checked') === 'true') { node.checked = true; line += ' [checked]'; }
            if (el.disabled || el.getAttribute('aria-disabled') === 'true') { node.disabled = true; line += ' [disabled]'; }
            if (role === 'link') { node.href = el.getAttribute('href'); line += ` -> ${clean(node.href, 120)}`; }
            if (role === 'combobox' && el.tagName === 'SELECT') {
              const opts = Array.from(el.options).slice(0, 25).map((o) => clean(o.text, 40));
              line += ` options=[${opts.join(' | ')}]`;
            }
            lines.push(line);
            nodes.push(node);
            if (role !== 'clickable') continue;  // contents are described by the name
          } else if (role === 'heading') {
            lines.push(`${pad}heading(${el.tagName.slice(1) || '?'}) "${nameOf(el, role)}"`);
            continue;
          } else if (role === 'img') {
            lines.push(`${pad}img "${nameOf(el, role)}"`);
          } else if (role === 'iframe') {
            let doc = null;
            try { doc = el.contentDocument; } catch (_) {}
            if (doc && doc.body) {
              lines.push(`${pad}iframe ${clean(el.getAttribute('src') || '', 80)}`);
              walk(doc.body, x + el.clientLeft, y + el.clientTop, depth + 1);
            } else {
              lines.push(`${pad}iframe (cross-origin) ${clean(el.getAttribute('src') || '', 80)}`);
            }
            continue;
          } else if (role === 'dialog') {
            lines.push(`${pad}dialog "${nameOf(el, role)}"`);
            childDepth = depth + 1;
          } else if (SECTIONS.has(role)) {
            const label = labelOf(el);
            lines.push(label ? `${pad}${role} "${label}"` : `${pad}${role}`);
            childDepth = depth + 1;
          }
        } else if (visible && !role && TEXT_TAGS.has(el.tagName) && (fullPage || inView)) {
          const t = ownText(el);
          if (t) lines.push(`${'  '.repeat(depth)}text "${t}"`);
        } else if (visible && role && !inView && !fullPage && y >= vh) {
          if (INTERACTIVE.has(role)) hiddenBelow++;
        }
        if (el.shadowRoot) walk(el.shadowRoot, ox, oy, childDepth);
        walk(el, ox, oy, childDepth);
      }
    };
    if (document.body) walk(document.body, 0, 0, 0);
    if (!fullPage && hiddenBelow) {
      lines.push(`(${hiddenBelow} more interactive elements below the viewport; scroll or snapshot with fullPage)`);
    }
    return {
      url: location.href,
      title: document.title,
      text: `page "${clean(document.title, 120)}" ${location.href}\n` + lines.join('\n'),
      nodes,
      scrollY: window.scrollY,
      scrollHeight: document.documentElement.scrollHeight,
      viewportHeight: vh,
    };
  }

  function deepQuery(root, selector) {
    const found = root.querySelector(selector);
    if (found) return found;
    for (const el of root.querySelectorAll('*')) {
      if (el.shadowRoot) {
        const r = deepQuery(el.shadowRoot, selector);
        if (r) return r;
      }
      if (el.tagName === 'IFRAME') {
        let doc = null;
        try { doc = el.contentDocument; } catch (_) {}
        if (doc) {
          const r = deepQuery(doc, selector);
          if (r) return r;
        }
      }
    }
    return null;
  }

  function byText(text) {
    const want = text.toLowerCase();
    let best = null;
    const all = document.querySelectorAll('a, button, [role], input, label, summary, h1, h2, h3, h4, h5, h6, li, span, div, p, td');
    for (const el of all) {
      const r = el.getBoundingClientRect();
      if (!isVisible(el, r)) continue;
      const t = clean(el.innerText || el.value || '', 500).toLowerCase();
      if (!t.includes(want)) continue;
      const interactive = INTERACTIVE.has(roleOf(el) || '');
      if (!best || (interactive && !best.interactive) || (interactive === best.interactive && t.length < best.len)) {
        best = { el, interactive, len: t.length };
      }
    }
    return best ? best.el : null;
  }

  function resolve(target) {
    if (typeof target !== 'string') return null;
    if (/^@\d+$/.test(target)) {
      const el = refs.get(Number(target.slice(1)));
      if (el && !el.isConnected) throw new Error('BCEF_STALE_REF: ' + target + ' is gone; take a new snapshot');
      return el || null;
    }
    if (target.startsWith('text=')) return byText(target.slice(5));
    return deepQuery(document, target);
  }

  function point(target) {
    const el = resolve(target);
    if (!el) return null;
    el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
    const r = el.getBoundingClientRect();
    let x = r.left + r.width / 2;
    let y = r.top + r.height / 2;
    let w = el.ownerDocument.defaultView;
    while (w && w !== window.top && w.frameElement) {
      const fr = w.frameElement.getBoundingClientRect();
      x += fr.left + w.frameElement.clientLeft;
      y += fr.top + w.frameElement.clientTop;
      w = w.parent;
    }
    return { x, y, width: r.width, height: r.height, tag: el.tagName.toLowerCase() };
  }

  function focusForFill(target) {
    const el = resolve(target);
    if (!el) return null;
    el.scrollIntoView({ block: 'center', behavior: 'instant' });
    el.focus();
    if (typeof el.select === 'function' && el.tagName !== 'SELECT') {
      el.select();
    } else if (el.isContentEditable) {
      const range = el.ownerDocument.createRange();
      range.selectNodeContents(el);
      const sel = el.ownerDocument.getSelection();
      sel.removeAllRanges();
      sel.addRange(range);
    }
    return el.tagName.toLowerCase();
  }

  function selectOptions(target, values) {
    const el = resolve(target);
    if (!el || el.tagName !== 'SELECT') return null;
    const wanted = new Set(values);
    const chosen = [];
    for (const o of el.options) {
      const hit = wanted.has(o.value) || wanted.has(o.text.trim());
      o.selected = hit;
      if (hit) chosen.push(o.value);
    }
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
    return chosen;
  }

  window.__bcef = { v: 1, snapshot, resolve, point, focusForFill, selectOptions };
})();
''';
