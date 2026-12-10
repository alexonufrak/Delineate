// The outline editor inside each input card.
//
// A document is a flat list of lines. Every line has an indent level and may carry a bullet
// or a number. Keeping indentation as a property of the line (instead of nesting lists) is
// what makes Tab and Shift-Tab behave the same on every line, bulleted or not.

import { EditorState, Plugin, PluginKey } from 'prosemirror-state';
import { EditorView, Decoration, DecorationSet } from 'prosemirror-view';
import { Schema, DOMParser as PMParser, DOMSerializer, Slice, Fragment } from 'prosemirror-model';
import { keymap } from 'prosemirror-keymap';
import { history, undo, redo } from 'prosemirror-history';
import { baseKeymap, toggleMark } from 'prosemirror-commands';
import { inputRules, InputRule } from 'prosemirror-inputrules';
import { serializeOutline as legacyOutline } from './outline.js';

const MAX_LEVEL = 8;

export const schema = new Schema({
  nodes: {
    doc: { content: 'line+' },
    line: {
      content: 'inline*',
      group: 'block',
      attrs: { level: { default: 0 }, kind: { default: 'plain' } },
      parseDOM: [{
        tag: 'p',
        getAttrs: (dom) => ({
          level: Math.min(MAX_LEVEL, Math.max(0, Number(dom.dataset.level) || 0)),
          kind: ['bullet', 'number'].includes(dom.dataset.kind) ? dom.dataset.kind : 'plain',
        }),
      }],
      toDOM: (node) => ['p', {
        class: 'line',
        'data-level': String(node.attrs.level),
        'data-kind': node.attrs.kind,
        style: `--level:${node.attrs.level}`,
      }, 0],
    },
    text: { group: 'inline' },
  },
  marks: {
    strong: { parseDOM: [{ tag: 'strong' }, { tag: 'b' }], toDOM: () => ['strong', 0] },
    em: { parseDOM: [{ tag: 'em' }, { tag: 'i' }], toDOM: () => ['em', 0] },
    underline: { parseDOM: [{ tag: 'u' }], toDOM: () => ['u', 0] },
  },
});

const { line } = schema.nodes;

// ---------------------------------------------------------------- numbering

// The number each numbered line shows. A run continues across deeper lines and ends at a
// shallower line or at a line of another kind on the same level.
function lineNumbers(doc) {
  const counters = [];
  const numbers = [];
  doc.forEach((node) => {
    const { level, kind } = node.attrs;
    counters.length = Math.min(counters.length, level + 1);
    if (kind === 'number') {
      counters[level] = (counters[level] || 0) + 1;
      numbers.push(counters[level]);
    } else {
      counters[level] = 0;
      numbers.push(null);
    }
  });
  return numbers;
}

// ---------------------------------------------------------------- text in and out

function inlineOutline(node) {
  let text = '';
  node.forEach((child) => {
    if (!child.isText) return;
    const bold = child.marks.some((mark) => mark.type === schema.marks.strong);
    text += bold && child.text.trim() ? `**${child.text}**` : child.text;
  });
  return text.replace(/ /g, ' ').trim();
}

// The outline, one entry per line: its text and which line of the document it is. A run of
// empty lines is one empty entry, and empty lines at either end are dropped.
function outlineEntries(doc) {
  const numbers = lineNumbers(doc);
  const lines = [];
  doc.forEach((node, _offset, index) => {
    const text = inlineOutline(node);
    const { level, kind } = node.attrs;
    if (!text && kind === 'plain') {
      if (lines.length && lines[lines.length - 1].text !== '') lines.push({ text: '', index: null });
      return;
    }
    const marker = kind === 'bullet' ? '- ' : kind === 'number' ? `${numbers[index]}. ` : '';
    lines.push({ text: '  '.repeat(level) + marker + text, index });
  });
  while (lines.length && lines[lines.length - 1].text === '') lines.pop();
  return lines;
}

/** The document as the plain outline the model reads. */
export function outlineText(doc) {
  return outlineEntries(doc).map((line) => line.text).join('\n');
}

/**
 * For each line of the outline, which line of the document it is (or null for a gap). The model
 * is shown the outline with its lines numbered from 1, so entry 0 here is its line 1.
 */
export function outlineLines(doc) {
  return outlineEntries(doc).map((line) => line.index);
}

// A line that starts with // is a direction to the model about the drawing, not something to
// draw, and so is everything indented under it.
function asides(doc) {
  const marked = [];
  let under = null; // the level of the direction line we are inside
  doc.forEach((node) => {
    const starts = node.textContent.trimStart().startsWith('//');
    if (under !== null && !starts && (node.attrs.level <= under || !node.textContent.trim())) under = null;
    if (starts && under === null) under = node.attrs.level;
    marked.push(under !== null);
  });
  return marked;
}

function inlineNodes(text) {
  const nodes = [];
  text.split(/(\*\*[^*]+\*\*)/).forEach((part) => {
    if (!part) return;
    const bold = /^\*\*[^*]+\*\*$/.test(part);
    nodes.push(schema.text(bold ? part.slice(2, -2) : part, bold ? [schema.marks.strong.create()] : []));
  });
  return nodes;
}

/** Reads pasted or legacy plain text, keeping its indentation and list markers. */
export function linesFromText(text) {
  const rows = String(text).replace(/\r\n?/g, '\n').split('\n');
  const indents = rows.filter((row) => row.trim()).map((row) => row.match(/^[ \t]*/)[0].replace(/\t/g, '  ').length);
  // Indentation is measured in the smallest step the text itself uses (2, 4, a tab...).
  const steps = indents.filter((indent) => indent > 0);
  const step = steps.length ? Math.max(1, Math.min(...steps, 4)) : 2;
  const base = indents.length ? Math.min(...indents) : 0;

  return rows.map((row) => {
    const indent = row.match(/^[ \t]*/)[0].replace(/\t/g, '  ').length;
    let content = row.trim();
    let kind = 'plain';
    const bullet = content.match(/^[-*•◦‣]\s+(.*)$/);
    const number = content.match(/^\d+[.)]\s+(.*)$/);
    if (bullet) { kind = 'bullet'; content = bullet[1]; }
    else if (number) { kind = 'number'; content = number[1]; }
    const level = content ? Math.min(MAX_LEVEL, Math.max(0, Math.round((indent - base) / step))) : 0;
    return line.create({ level, kind }, content ? inlineNodes(content) : null);
  });
}

function docFromLines(lines) {
  return schema.node('doc', null, lines.length ? lines : [line.create()]);
}

/** Builds a document from stored HTML, including the nested-list HTML older versions saved. */
export function docFromHTML(html) {
  if (!html || !html.trim()) return docFromLines([]);
  const holder = document.createElement('div');
  holder.innerHTML = html;
  if (holder.querySelector('p[data-level]')) {
    return PMParser.fromSchema(schema).parse(holder);
  }
  return docFromLines(linesFromText(legacyOutline(holder)));
}

const serializer = DOMSerializer.fromSchema(schema);

function htmlFromDoc(doc) {
  if (doc.childCount === 1 && doc.firstChild.content.size === 0 && doc.firstChild.attrs.kind === 'plain') return '';
  const holder = document.createElement('div');
  holder.appendChild(serializer.serializeFragment(doc.content));
  return holder.innerHTML;
}

// ---------------------------------------------------------------- commands

function selectedLines(state) {
  const found = [];
  const { from, to } = state.selection;
  state.doc.nodesBetween(from, to, (node, pos) => {
    if (node.type === line) found.push({ node, pos });
    return false;
  });
  return found;
}

function setLines(state, dispatch, change) {
  const tr = state.tr;
  let changed = false;
  selectedLines(state).forEach(({ node, pos }) => {
    const attrs = change(node.attrs);
    if (attrs.level === node.attrs.level && attrs.kind === node.attrs.kind) return;
    tr.setNodeMarkup(pos, null, attrs);
    changed = true;
  });
  if (changed && dispatch) dispatch(tr.scrollIntoView());
  return changed;
}

const shift = (delta) => (state, dispatch) => {
  setLines(state, dispatch, (attrs) => ({
    ...attrs,
    level: Math.min(MAX_LEVEL, Math.max(0, attrs.level + delta)),
  }));
  return true; // Tab never leaves the editor
};

const toggleKind = (kind) => (state, dispatch) => {
  const all = selectedLines(state).every(({ node }) => node.attrs.kind === kind);
  setLines(state, dispatch, (attrs) => ({ ...attrs, kind: all ? 'plain' : kind }));
  return true;
};

// Stepping a line back: first drop its bullet, then its indentation.
function retreat(state, dispatch) {
  const { $from } = state.selection;
  const { level, kind } = $from.parent.attrs;
  if (kind === 'plain' && level === 0) return false;
  const attrs = kind !== 'plain' ? { level, kind: 'plain' } : { level: level - 1, kind };
  if (dispatch) dispatch(state.tr.setNodeMarkup($from.before(), null, attrs));
  return true;
}

function enter(state, dispatch) {
  const { $from, empty } = state.selection;
  if ($from.parent.type !== line) return false;
  // Return on an empty bulleted or indented line steps it back, which ends the list.
  if (empty && $from.parent.content.size === 0 && retreat(state, dispatch)) return true;
  if (dispatch) {
    const tr = state.tr.deleteSelection();
    const position = tr.selection.$from;
    tr.split(position.pos, 1, [{ type: line, attrs: { ...position.parent.attrs } }]);
    dispatch(tr.scrollIntoView());
  }
  return true;
}

function backspace(state, dispatch) {
  const { $from, empty } = state.selection;
  if (!empty || $from.parentOffset !== 0 || $from.parent.type !== line) return false;
  return retreat(state, dispatch);
}

// Typing "- " or "1. " at the start of a line turns it into a list item.
function markerRule(pattern, kind) {
  return new InputRule(pattern, (state, _match, start, end) => {
    const $start = state.doc.resolve(start);
    if ($start.parentOffset !== 0 || $start.parent.attrs.kind === kind) return null;
    return state.tr.delete(start, end).setNodeMarkup($start.before(), null, { ...$start.parent.attrs, kind });
  });
}

// ---------------------------------------------------------------- view

const PLACEHOLDER = 'Write steps, paths, or ideas. Tab indents a line.';

const adornmentsKey = new PluginKey('adornments');

const adornments = new Plugin({
  key: adornmentsKey,
  // Which lines of the document are lit: the ones a hovered diagram node was drawn from.
  state: {
    init: () => [],
    apply: (transaction, lit) => transaction.getMeta(adornmentsKey) ?? (transaction.docChanged ? [] : lit),
  },
  props: {
    decorations(state) {
      const { doc } = state;
      const decorations = [];
      const numbers = lineNumbers(doc);
      const aside = asides(doc);
      const lit = adornmentsKey.getState(state);
      doc.forEach((node, offset, index) => {
        if (numbers[index] != null) {
          decorations.push(Decoration.node(offset, offset + node.nodeSize, { 'data-n': String(numbers[index]) }));
        }
        const classes = [aside[index] && 'aside', lit.includes(index) && 'lit'].filter(Boolean).join(' ');
        if (classes) decorations.push(Decoration.node(offset, offset + node.nodeSize, { class: classes }));
      });
      const only = doc.firstChild;
      if (doc.childCount === 1 && only.content.size === 0 && only.attrs.kind === 'plain') {
        decorations.push(Decoration.node(0, only.nodeSize, { class: 'placeholder', 'data-placeholder': PLACEHOLDER }));
      }
      return DecorationSet.create(doc, decorations);
    },
  },
});

function pastedSlice(text) {
  const lines = linesFromText(text);
  // A single pasted line joins the line it lands in instead of starting a new one.
  return lines.length === 1
    ? new Slice(lines[0].content, 0, 0)
    : new Slice(Fragment.from(lines), 1, 1);
}

/**
 * Mounts an editor. `onChange(html, text)` fires shortly after the content changes, with the
 * HTML to store and the outline text to draw from.
 */
export function createEditor(mount, { html, onChange, onFocus }) {
  let timer = null;

  const flush = () => {
    if (!timer) return;
    clearTimeout(timer);
    timer = null;
    onChange(htmlFromDoc(view.state.doc), outlineText(view.state.doc));
  };

  const view = new EditorView(mount, {
    state: EditorState.create({
      doc: docFromHTML(html),
      plugins: [
        inputRules({
          rules: [
            markerRule(/^[-*•]\s$/, 'bullet'),
            markerRule(/^\d+[.)]\s$/, 'number'),
          ],
        }),
        keymap({
          Tab: shift(1),
          'Shift-Tab': shift(-1),
          'Mod-]': shift(1),
          'Mod-[': shift(-1),
          Enter: enter,
          Backspace: backspace,
          'Mod-b': toggleMark(schema.marks.strong),
          'Mod-i': toggleMark(schema.marks.em),
          'Mod-u': toggleMark(schema.marks.underline),
          'Mod-Shift-8': toggleKind('bullet'),
          'Mod-Shift-7': toggleKind('number'),
          'Mod-z': undo,
          'Shift-Mod-z': redo,
          Escape: (_state, _dispatch, editorView) => { editorView.dom.blur(); return true; },
        }),
        keymap(baseKeymap),
        history(),
        adornments,
      ],
    }),
    // An outline is notes, not prose. The system's autocorrect capitalises the first word of
    // every line, and when it lands on Return it takes the caret away from the new line.
    attributes: { class: 'editor', spellcheck: 'true', autocorrect: 'off', autocapitalize: 'off' },
    clipboardTextParser: (text) => pastedSlice(text),
    handlePaste(editorView, event) {
      // Always paste as an outline: plain text with its indentation and bullets kept.
      const text = event.clipboardData?.getData('text/plain');
      if (!text) return false;
      editorView.dispatch(editorView.state.tr.replaceSelection(pastedSlice(text)).scrollIntoView());
      return true;
    },
    handleDOMEvents: {
      focus: () => { onFocus?.(); return false; },
      blur: () => { flush(); return false; },
      // Edit > Undo arrives from the app's menu as a native history event.
      beforeinput(editorView, event) {
        if (event.inputType !== 'historyUndo' && event.inputType !== 'historyRedo') return false;
        event.preventDefault();
        (event.inputType === 'historyUndo' ? undo : redo)(editorView.state, editorView.dispatch);
        return true;
      },
      keydown: (_view, event) => { event.stopPropagation(); return false; },
    },
    dispatchTransaction(transaction) {
      view.updateState(view.state.apply(transaction));
      if (!transaction.docChanged) return;
      clearTimeout(timer);
      timer = setTimeout(flush, 120);
    },
  });

  return {
    view,
    focus: () => view.focus(),
    /** The outline line number (from 1) of the line holding this element, or null. */
    lineAt(element) {
      const line = element?.closest?.('.line');
      if (!line || !view.dom.contains(line)) return null;
      const index = Array.prototype.indexOf.call(view.dom.children, line);
      const at = outlineLines(view.state.doc).indexOf(index);
      return at < 0 ? null : at + 1;
    },
    /** Lights the given outline lines (numbered from 1), and only those. */
    light(numbers) {
      const map = outlineLines(view.state.doc);
      const next = numbers.map((number) => map[number - 1]).filter((index) => index != null);
      const now = adornmentsKey.getState(view.state);
      if (next.length === now.length && next.every((index) => now.includes(index))) return;
      view.dispatch(view.state.tr.setMeta(adornmentsKey, next).setMeta('addToHistory', false));
    },
    /** Replaces everything, as if it had been typed. Used by the end-to-end test hook. */
    setContent(nextHTML) {
      const doc = docFromHTML(nextHTML);
      view.dispatch(view.state.tr.replaceWith(0, view.state.doc.content.size, doc.content));
    },
    destroy() {
      clearTimeout(timer);
      view.destroy();
    },
  };
}
