#if os(macOS)
/// Runs beside the page, in a world of its own: the page can neither see it nor change it.
enum PageScript {
    static let shared = #"""
    const K = globalThis.__relay ??= (() => {
      const k = { n: 0, items: new Map(), ids: new WeakMap(), last: performance.now() };
      new MutationObserver(() => k.last = performance.now()).observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
      return k;
    })();
    const squash = (s, n = 90) => { s = (s ?? '').replace(/\s+/g, ' ').trim(); return s.length > n ? s.slice(0, n - 1) + '…' : s; };
    const seen = e => { const r = e.getBoundingClientRect(); return e.checkVisibility({ visibilityProperty: true }) && (r.width > 0 && r.height > 0 || getComputedStyle(e).display === 'contents'); };
    const roles = ['button','link','checkbox','radio','tab','menuitem','menuitemcheckbox','menuitemradio','switch','option','combobox','textbox','searchbox','slider','treeitem'];
    const usable = e => {
      const t = e.localName;
      if (t === 'input') return e.type !== 'hidden';
      if (t === 'a') return e.hasAttribute('href') || e.hasAttribute('onclick') || e.getAttribute('role') === 'button';
      if (['button','select','textarea','summary'].includes(t)) return true;
      if (roles.includes(e.getAttribute('role')) || e.hasAttribute('onclick') || e.hasAttribute('tabindex') && e.tabIndex >= 0) return true;
      if (e.isContentEditable) return !e.parentElement?.isContentEditable;
      return t !== 'label' && t !== 'html' && t !== 'body' && getComputedStyle(e).cursor === 'pointer' && (!e.parentElement || getComputedStyle(e.parentElement).cursor !== 'pointer');
    };
    const kind = e => {
      const t = e.localName, r = e.getAttribute('role');
      if (r && roles.includes(r)) return r === 'textbox' || r === 'searchbox' ? 'text box' : r;
      if (t === 'a') return 'link'; if (t === 'select') return 'menu'; if (t === 'textarea' || e.isContentEditable) return 'text box';
      if (t === 'input') return ['checkbox','radio'].includes(e.type) ? e.type : ['button','submit','reset','image'].includes(e.type) ? 'button' : e.type === 'file' ? 'file picker' : e.type === 'range' ? 'slider' : ['text','search'].includes(e.type) ? 'text box' : e.type + ' box';
      return t === 'button' || t === 'summary' ? 'button' : 'item';
    };
    const name = e => {
      const by = e.getAttribute('aria-labelledby')?.split(/\s+/).map(i => document.getElementById(i)?.innerText).filter(Boolean).join(' ');
      const own = ['input','select','textarea'].includes(e.localName) ? (['button','submit','reset'].includes(e.type) ? e.value || e.type : '') : e.innerText;
      return squash(e.getAttribute('aria-label') || by || (e.labels?.length ? e.labels[0].innerText : '') || own || e.placeholder || e.alt || e.title || e.querySelector?.('img[alt],svg title')?.alt || e.querySelector?.('svg title')?.textContent || e.name || e.id);
    };
    const said = e => `${kind(e)} “${name(e).replace(/[“”]/g, '"')}”`;
    const ref = e => { let n = K.ids.get(e); if (!n) { n = ++K.n; K.ids.set(e, n); } K.items.set(n, new WeakRef(e)); return n; };
    const get = n => { const e = K.items.get(n)?.deref(); return e?.isConnected ? e : null; };
    const at = (x, y) => { let e = document.elementFromPoint(x, y); while (e?.shadowRoot) { const i = e.shadowRoot.elementFromPoint(x, y); if (!i || i === e) break; e = i; } return e; };
    const up = e => e?.parentElement ?? e?.getRootNode()?.host;
    const within = (a, b) => { for (let e = b; e; e = up(e)) if (e === a) return true; return false; };
    /// What a click on the middle of this would really land on, if that is something else.
    const cover = e => {
      const r = e.getBoundingClientRect(), x = r.left + r.width / 2, y = r.top + r.height / 2;
      if (x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) return null;
      const t = at(x, y);
      return !t || within(e, t) || within(t, e) || t.closest('label')?.control === e ? null : t;
    };
    const called = e => { while (e && !usable(e) && !e.id && !e.className && up(e) && up(e) !== document.body) e = up(e); return usable(e) ? said(e) : `<${e.localName}${e.id ? ' id="' + e.id + '"' : typeof e.className === 'string' && e.className ? ' class="' + squash(e.className, 60) + '"' : ''}>`; };
    """#

    static let look = shared + #"""
    const out = []; let line = '';
    const end = () => { const s = line.replace(/\s+/g, ' ').trim(); if (s) out.push(s.replace(/^\[(\d+)\]/, '($1)')); line = ''; };
    const state = e => {
      const s = [];
      if (e.localName === 'select') s.push(`set to “${squash(e.selectedOptions[0]?.text)}”, can be: ${[...e.options].slice(0, 20).map(o => squash(o.text, 40)).join(' | ')}`);
      else if (e.type === 'password') s.push(e.value ? 'filled in' : 'empty');
      else if (e.type === 'checkbox' || e.type === 'radio') s.push(e.checked ? 'on' : 'off');
      else if (e.type === 'file') s.push('only the person can use this');
      else if (['input','textarea'].includes(e.localName) && kind(e) !== 'button') s.push(e.value ? `contains “${squash(e.value, 200)}”` : 'empty');
      for (const a of ['checked','selected','expanded','pressed']) if (e.hasAttribute('aria-' + a)) s.push(`${a}: ${e.getAttribute('aria-' + a)}`);
      if (e.disabled || e.getAttribute('aria-disabled') === 'true') s.push('disabled');
      if (e.validationMessage && e.value) s.push('not accepted: ' + squash(e.validationMessage));
      const c = cover(e); if (c) s.push('covered by ' + called(c));
      return s.length ? ', ' + s.join(', ') : '';
    };
    const skip = ['script','style','noscript','template','head','svg','canvas','video','audio'];
    const walk = n => {
      if (out.length > 1500) return;
      if (n.nodeType === 3) { line += n.data; return; }
      if (n.nodeType !== 1) { if (n.nodeType === 11) n.childNodes.forEach(walk); return; }
      if (skip.includes(n.localName) || n.getAttribute('aria-hidden') === 'true' && !usable(n)) return;
      if (n.localName === 'br') return end();
      if (!n.checkVisibility({ visibilityProperty: true }) && getComputedStyle(n).display === 'none') return;
      if (n.localName === 'iframe') { if (seen(n)) { end(); out.push(`(a page inside this page, from ${n.src || 'here'}, which can’t be read)`); } return; }
      if (n.localName === 'img') { if (n.alt && seen(n)) line += ` (picture: ${squash(n.alt)}) `; return; }
      const flows = getComputedStyle(n).display.startsWith('inline') || getComputedStyle(n).display === 'contents';
      if (usable(n) && seen(n)) {
        end(); out.push(`[${ref(n)}] ${said(n)}${state(n)}`);
        const inner = [...(n.querySelectorAll('a[href],button,input,select,textarea'))].filter(seen);
        if (inner.length) (n.shadowRoot ?? n).childNodes.forEach(walk);
        return end();
      }
      if (!flows) end();
      const h = /^h([1-6])$/.exec(n.localName); if (h) line = '#'.repeat(+h[1]) + ' ';
      if (n.localName === 'li') line = '- ';
      if (n.localName === 'slot' && n.assignedNodes().length) n.assignedNodes().forEach(walk); else (n.shadowRoot ?? n).childNodes.forEach(walk);
      if (['td','th'].includes(n.localName)) line += ' | '; else if (!flows) end();
    };
    if (document.body) walk(document.body); end();
    const failed = performance.getEntriesByType('resource').filter(r => r.responseStatus >= 400).slice(-5).map(r => `${r.responseStatus} from ${r.name.slice(0, 200)}`);
    const root = document.scrollingElement ?? document.documentElement;
    return { title: document.title, lines: out, failed, width: innerWidth, height: innerHeight, top: Math.round(scrollY), full: root.scrollHeight };
    """#

    static let failed = "return { failed: performance.getEntriesByType('resource').filter(r => r.responseStatus >= 400).slice(-5).map(r => `${r.responseStatus} from ${r.name.slice(0, 200)}`) };"

    static let quiet = shared + "return { quiet: performance.now() - K.last, ready: document.readyState === 'complete' };"

    static let name = shared + "const e = get(item); return e ? { said: said(e) } : {};"

    /// Brings it into view and says where it is, or why it can't be used.
    static let find = shared + #"""
    const e = get(item); if (!e) return { problem: `There is no [${item}] on the page now. These are the ones there are:` };
    e.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
    await new Promise(r => setTimeout(r, 60));
    const s = said(e), r = e.getBoundingClientRect(), c = cover(e);
    if (e.disabled || e.getAttribute('aria-disabled') === 'true') return { said: s, problem: `The ${s} is disabled.` };
    if (!seen(e)) return { said: s, problem: `The ${s} can’t be seen now. Look again.` };
    if (e.type === 'file') return { said: s, problem: 'Only the person can choose files. Ask them to take over.' };
    if (c && !typing) return { said: s, problem: `The ${s} is covered by ${called(c)}, so a click would land on that instead. Nothing was clicked.`, short: `Covered by ${called(c)}`, x: r.left, y: r.top, w: r.width, h: r.height };
    return { said: s, x: r.left, y: r.top, w: r.width, h: r.height };
    """#

    static let click = shared + #"""
    const e = get(item); if (!e) return { problem: 'It went away before it could be clicked. Look again.' };
    const r = e.getBoundingClientRect(), x = r.left + r.width / 2, y = r.top + r.height / 2;
    const hit = at(x, y), t = hit && within(e, hit) ? hit : e;
    const o = { bubbles: true, cancelable: true, composed: true, clientX: x, clientY: y, button: 0, detail: 1, view: window };
    t.dispatchEvent(new PointerEvent('pointerover', o)); t.dispatchEvent(new MouseEvent('mouseover', o)); t.dispatchEvent(new MouseEvent('mousemove', o));
    t.dispatchEvent(new PointerEvent('pointerdown', { ...o, buttons: 1, isPrimary: true, pointerType: 'mouse' }));
    if (t.dispatchEvent(new MouseEvent('mousedown', { ...o, buttons: 1 }))) (t.closest('a[href],button,input,select,textarea,[tabindex]') ?? e).focus?.({ preventScroll: true });
    t.dispatchEvent(new PointerEvent('pointerup', { ...o, isPrimary: true, pointerType: 'mouse' })); t.dispatchEvent(new MouseEvent('mouseup', o));
    // The rest happens after this returns, since it may leave the page.
    setTimeout(() => t.dispatchEvent(new MouseEvent('click', o)), 0);
    return {};
    """#

    static let type = shared + #"""
    const e = get(item); if (!e) return { problem: 'It went away before it could be filled in. Look again.' };
    e.focus({ preventScroll: true });
    const tell = () => { e.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText', data: text })); e.dispatchEvent(new Event('change', { bubbles: true })); };
    if (e.localName === 'select') {
      const want = text.trim().toLowerCase(), o = [...e.options].find(o => o.text.trim().toLowerCase() === want || o.value.toLowerCase() === want);
      if (!o) return { problem: `There is no “${text}” in it. It can be: ${[...e.options].map(o => o.text.trim()).join(' | ')}` };
      e.value = o.value; tell();
    } else if (e.type === 'checkbox' || e.type === 'radio') return { problem: 'Click this one instead of typing in it.' };
    else if (e.localName === 'input' || e.localName === 'textarea') {
      if (e.readOnly) return { problem: 'It can’t be edited.' };
      Object.getOwnPropertyDescriptor(e.localName === 'input' ? HTMLInputElement.prototype : HTMLTextAreaElement.prototype, 'value').set.call(e, text); tell();
      if (e.value !== text && !e.value) return { problem: `It doesn’t accept “${text}”.` };
    } else if (e.isContentEditable) { getSelection().selectAllChildren(e); document.execCommand('insertText', false, text); }
    else return { problem: `The ${said(e)} isn’t something to type in.` };
    if (enter) setTimeout(() => {
      const k = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true, composed: true };
      const go = e.dispatchEvent(new KeyboardEvent('keydown', k)); e.dispatchEvent(new KeyboardEvent('keyup', k));
      if (go && e.localName === 'input') e.form?.requestSubmit();
    }, 0);
    return {};
    """#

    static let scroll = shared + #"""
    const e = document.scrollingElement ?? document.documentElement, by = innerHeight * 0.85;
    // Many apps scroll a part of the page and not the page itself.
    let t = e; if (e.scrollHeight <= innerHeight + 4) { for (let x = at(innerWidth / 2, innerHeight / 2); x; x = up(x)) if (x.scrollHeight > x.clientHeight + 4 && /auto|scroll/.test(getComputedStyle(x).overflowY)) { t = x; break; } }
    const was = t.scrollTop; t.scrollTo({ top: to === 'top' ? 0 : to === 'bottom' ? t.scrollHeight : was + (to === 'up' ? -by : by), behavior: 'instant' });
    return { moved: Math.abs(t.scrollTop - was) > 1 };
    """#

    /// A person's finger, from a phone. Places are shares of the window.
    static let touch = shared + #"""
    const px = x * innerWidth, py = y * innerHeight, t = at(px, py);
    if (!t) return {};
    if (t.localName === 'iframe' || t.localName === 'frame') return { problem: 'That part is a page inside the page. It can only be used on your Mac.' };
    const c = t.closest('input,select,textarea,label')?.control ?? t.closest('input,select,textarea');
    if (c && !c.disabled) {
      if (c.type === 'file') return { problem: 'Files can only be chosen on your Mac.' };
      if (['date','time','datetime-local','month','week','color','range'].includes(c.type)) return { problem: 'That one can only be set on your Mac.' };
      if (c.localName === 'select') { c.focus({ preventScroll: true }); return {}; }
    }
    const o = { bubbles: true, cancelable: true, composed: true, clientX: px, clientY: py, button: 0, detail: 1, view: window };
    t.dispatchEvent(new PointerEvent('pointerover', o)); t.dispatchEvent(new MouseEvent('mouseover', o)); t.dispatchEvent(new MouseEvent('mousemove', o));
    t.dispatchEvent(new PointerEvent('pointerdown', { ...o, buttons: 1, isPrimary: true, pointerType: 'mouse' }));
    if (t.dispatchEvent(new MouseEvent('mousedown', { ...o, buttons: 1 }))) {
      let f = t; while (f && !f.matches?.('a[href],button,input,select,textarea,[tabindex],[contenteditable]')) f = up(f);
      if (f) f.focus({ preventScroll: true }); else if (!t.closest('label')) document.activeElement?.blur?.();
    }
    t.dispatchEvent(new PointerEvent('pointerup', { ...o, isPrimary: true, pointerType: 'mouse' })); t.dispatchEvent(new MouseEvent('mouseup', o));
    setTimeout(() => t.dispatchEvent(new MouseEvent('click', o)), 0);
    return {};
    """#

    private static let active = "let e = document.activeElement; while (e?.shadowRoot?.activeElement) e = e.shadowRoot.activeElement;\n"

    /// What would be typed into now. Never what is in it.
    static let field = active + #"""
    if (!e || e === document.body || e.disabled || e.readOnly) return {};
    const text = ['text','search','email','url','tel','number','password'], many = e.localName === 'textarea' || e.isContentEditable;
    const kind = e.localName === 'select' ? 'select' : many ? 'text' : e.localName === 'input' && text.includes(e.type) ? e.type : null;
    if (!kind) return {};
    const r = e.getBoundingClientRect(), out = { kind, lines: many, x: r.left / innerWidth, y: r.top / innerHeight, w: r.width / innerWidth, h: r.height / innerHeight };
    if (kind === 'select') { out.options = [...e.options].slice(0, 300).map(o => o.text.trim()); out.picked = e.selectedIndex; }
    return out;
    """#

    static let write = active + #"""
    if (!e || e === document.body) return {};
    const own = e.localName === 'input' || e.localName === 'textarea', was = own ? e.value : null;
    const k = text.length === 1 ? { key: text, bubbles: true, cancelable: true, composed: true } : null;
    if (k && !e.dispatchEvent(new KeyboardEvent('keydown', k))) return {};
    document.execCommand('insertText', false, text);
    // Some boxes don't take that. Then what is in them is set, and told the way typing would.
    if (own && e.value === was && !(e.maxLength >= 0 && was.length >= e.maxLength)) {
      Object.getOwnPropertyDescriptor(e.localName === 'input' ? HTMLInputElement.prototype : HTMLTextAreaElement.prototype, 'value').set.call(e, was + text);
      e.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText', data: text }));
    }
    if (k) e.dispatchEvent(new KeyboardEvent('keyup', k));
    return {};
    """#

    static let erase = active + #"""
    if (!e || e === document.body) return {};
    const own = e.localName === 'input' || e.localName === 'textarea', k = { key: 'Backspace', code: 'Backspace', keyCode: 8, which: 8, bubbles: true, cancelable: true, composed: true };
    for (let i = 0; i < count; i++) {
      const was = own ? e.value : null;
      if (e.dispatchEvent(new KeyboardEvent('keydown', k))) {
        document.execCommand('delete');
        if (own && was && e.value === was) {
          Object.getOwnPropertyDescriptor(e.localName === 'input' ? HTMLInputElement.prototype : HTMLTextAreaElement.prototype, 'value').set.call(e, [...was].slice(0, -1).join(''));
          e.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'deleteContentBackward' }));
        }
      }
      e.dispatchEvent(new KeyboardEvent('keyup', k));
    }
    return {};
    """#

    static let enter = active + #"""
    if (!e) return {};
    setTimeout(() => {
      const k = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true, composed: true }, go = e.dispatchEvent(new KeyboardEvent('keydown', k));
      if (go && (e.localName === 'textarea' || e.isContentEditable)) document.execCommand(e.isContentEditable ? 'insertParagraph' : 'insertText', false, '\n');
      else if (go && e.localName === 'input') { e.dispatchEvent(new Event('change', { bubbles: true })); e.form?.requestSubmit(); }
      e.dispatchEvent(new KeyboardEvent('keyup', k));
    }, 0);
    return {};
    """#

    static let choose = active + #"""
    if (e?.localName !== 'select' || !e.options[index] || e.options[index].disabled) return {};
    e.selectedIndex = index;
    e.dispatchEvent(new Event('input', { bubbles: true, composed: true })); e.dispatchEvent(new Event('change', { bubbles: true }));
    return {};
    """#

    /// Moves whatever is under the finger and can still go that way, like a finger on the page itself.
    static let drag = shared + #"""
    const left = across * innerWidth, top = down * innerHeight, page = document.scrollingElement ?? document.documentElement, upright = Math.abs(top) >= Math.abs(left);
    const room = e => upright ? (top > 0 ? e.scrollTop + e.clientHeight < e.scrollHeight - 1 : e.scrollTop > 0) : (left > 0 ? e.scrollLeft + e.clientWidth < e.scrollWidth - 1 : e.scrollLeft > 0);
    let t = page;
    for (let e = at(x * innerWidth, y * innerHeight); e && e !== page && e !== document.body; e = up(e)) {
      const s = getComputedStyle(e);
      if (/auto|scroll/.test(upright ? s.overflowY : s.overflowX) && room(e)) { t = e; break; }
    }
    t.scrollBy({ left: upright ? 0 : left, top: upright ? top : 0, behavior: glides ? 'smooth' : 'instant' });
    return {};
    """#

    /// In the page's own world, because that is where its errors are.
    static let listen = #"""
    (() => {
      const post = window.webkit.messageHandlers.relay.postMessage.bind(window.webkit.messageHandlers.relay);
      const text = a => { try { return a instanceof Error ? `${a.name}: ${a.message}` : typeof a === 'object' ? JSON.stringify(a) : String(a); } catch { return String(a); } };
      const tell = s => { try { post(String(s).slice(0, 500)); } catch {} };
      for (const l of ['error', 'warn']) { const was = console[l]; console[l] = function (...a) { tell(`${l === 'warn' ? 'warning' : l}: ${a.map(text).join(' ')}`); return was.apply(this, a); }; }
      addEventListener('error', e => { if (e.message) tell(`error: ${e.message} (${(e.filename || '').split('/').pop()}:${e.lineno})`); });
      addEventListener('unhandledrejection', e => tell('error: not handled: ' + text(e.reason)));
    })();
    """#
}
#endif
