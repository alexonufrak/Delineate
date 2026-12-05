// Canvas for Delineate. The Swift app owns the data and the Claude calls;
// this page owns pan/zoom, the input cards, and turning Mermaid source into SVG.

import mermaid from 'mermaid';
import elkLayouts from '@mermaid-js/layout-elk';
import { createEditor } from './editor.js';

const post = (message) => window.webkit?.messageHandlers?.bridge?.postMessage(message);

const viewport = document.getElementById('viewport');
const world = document.getElementById('world');
const hint = document.getElementById('hint');

const TOP_INSET = 64; // the window toolbar floats over the top of the canvas
const MIN_ZOOM = 0.15;
const MAX_ZOOM = 3;

const blocks = new Map(); // block id -> { data, el, editor, panels: [] }
const panels = new Map(); // panel id -> { data, block, el, stage, ... }
const view = { x: 0, y: 0, k: 1 };
let selectedId = null;
// A project opened without a saved view frames itself, and keeps reframing as its diagrams
// are measured, until the person moves the canvas or starts working in it.
let autoFraming = false;

// ---------------------------------------------------------------- theme

const darkQuery = window.matchMedia('(prefers-color-scheme: dark)');

const PALETTES = {
  light: {
    ink: '#1d1d1f', ink2: '#6e6e73', node: '#ffffff', nodeBorder: '#c4c4cc', edge: '#8a8a93',
    cluster: '#f6f6f8', clusterBorder: '#dcdce2', surface: '#ffffff', note: '#fff6d9', noteBorder: '#e6cf86',
    scale: ['#e7e6ff', '#dbf3e3', '#ffedc7', '#fde0e0', '#d9edff', '#efe1fb', '#d8f3f0', '#ececf0'],
    classes: {
      accent: ['#eceBff', '#5e5ce6', '#2b2a7a'],
      success: ['#e2f6e8', '#2fa457', '#14532d'],
      warn: ['#fff3d2', '#d99a00', '#6b4a00'],
      danger: ['#fde6e6', '#e0474c', '#7a1c1f'],
      muted: ['#f3f3f5', '#c4c4cc', '#6e6e73'],
    },
  },
  dark: {
    ink: '#f5f5f7', ink2: '#a1a1a6', node: '#2c2c2f', nodeBorder: '#55555c', edge: '#8e8e96',
    cluster: '#1b1b1d', clusterBorder: '#3a3a3f', surface: '#222224', note: '#3d3413', noteBorder: '#7d6a22',
    scale: ['#3a3880', '#1e5236', '#5e4a12', '#652428', '#1a4a70', '#4d2c69', '#195354', '#3a3a3f'],
    classes: {
      accent: ['#2d2b5e', '#8482ff', '#e6e5ff'],
      success: ['#163a25', '#3ecf6e', '#d3f5df'],
      warn: ['#40320d', '#f0b429', '#ffe9b0'],
      danger: ['#45191b', '#ff6369', '#ffd9db'],
      muted: ['#232325', '#4a4a50', '#a1a1a6'],
    },
  },
};

const palette = () => (darkQuery.matches ? PALETTES.dark : PALETTES.light);

function configureMermaid() {
  const p = palette();
  const sections = {};
  p.scale.forEach((color, index) => {
    sections[`cScale${index}`] = color;
    sections[`cScaleLabel${index}`] = p.ink;
    sections[`cScaleInv${index}`] = p.edge;
  });
  mermaid.initialize({
    startOnLoad: false,
    securityLevel: 'strict',
    suppressErrorRendering: true,
    theme: 'base',
    fontFamily: '-apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif',
    themeCSS: `
      .node rect.basic { rx: 10px; ry: 10px; }
      .node rect, .node polygon, .node path, .node circle { stroke-width: 1.25px; }
      .cluster rect { rx: 14px; ry: 14px; stroke-width: 1px; }
      .cluster-label, .cluster-label span { font-size: 12px; font-weight: 600; color: ${p.ink2}; fill: ${p.ink2}; }
      .flowchart-link, .edgePath path, .relationshipLine, .transition { stroke-width: 1.5px; }
      .edgeLabel, .edgeLabel span, .edgeLabel p { font-size: 12px; color: ${p.ink2}; fill: ${p.ink2}; }
      .actor { rx: 10px; ry: 10px; }
      .mindmap-node line, .section-edge { stroke-linecap: round; }
      .section-root rect, .section-root path, .section-root circle, .section-root polygon { fill: ${p.classes.accent[0]}; stroke: ${p.classes.accent[1]}; stroke-width: 1.5px; }
      .section-root text, .section-root span, .section-root p { fill: ${p.classes.accent[2]}; color: ${p.classes.accent[2]}; font-weight: 600; }
      .mindmap-node .node-bkg, .mindmap-node rect { rx: 8px; ry: 8px; }
    `,
    themeVariables: {
      darkMode: darkQuery.matches,
      fontSize: '14px',
      background: p.surface,
      primaryColor: p.node,
      primaryTextColor: p.ink,
      primaryBorderColor: p.nodeBorder,
      secondaryColor: p.cluster,
      secondaryTextColor: p.ink,
      secondaryBorderColor: p.clusterBorder,
      tertiaryColor: p.cluster,
      tertiaryTextColor: p.ink,
      tertiaryBorderColor: p.clusterBorder,
      lineColor: p.edge,
      textColor: p.ink,
      mainBkg: p.node,
      nodeBorder: p.nodeBorder,
      clusterBkg: p.cluster,
      clusterBorder: p.clusterBorder,
      titleColor: p.ink2,
      edgeLabelBackground: p.surface,
      noteBkgColor: p.note,
      noteBorderColor: p.noteBorder,
      noteTextColor: p.ink,
      actorBkg: p.node,
      actorBorder: p.nodeBorder,
      actorTextColor: p.ink,
      actorLineColor: p.clusterBorder,
      signalColor: p.edge,
      signalTextColor: p.ink,
      labelBoxBkgColor: p.cluster,
      labelBoxBorderColor: p.clusterBorder,
      labelTextColor: p.ink,
      loopTextColor: p.ink2,
      activationBkgColor: p.cluster,
      activationBorderColor: p.nodeBorder,
      ...sections,
    },
    flowchart: { htmlLabels: true, curve: 'basis', padding: 14, nodeSpacing: 44, rankSpacing: 52 },
    sequence: { useMaxWidth: false, mirrorActors: false, actorMargin: 60 },
    gantt: { useMaxWidth: false, useWidth: 900 },
    mindmap: { useMaxWidth: false, padding: 14 },
    timeline: { useMaxWidth: false },
    state: { useMaxWidth: false },
    er: { useMaxWidth: false },
    class: { useMaxWidth: false },
    journey: { useMaxWidth: false, useWidth: 900 },
    quadrantChart: { useMaxWidth: false },
  });
}

// Semantic classes the model may attach to flowchart nodes (`A:::danger`).
function semanticClasses() {
  return Object.entries(palette().classes)
    .map(([name, [fill, stroke, color]]) => {
      const dash = name === 'muted' ? ',stroke-dasharray:4 3' : '';
      return `classDef ${name} fill:${fill},stroke:${stroke},color:${color},stroke-width:1.5px${dash}`;
    })
    .join('\n');
}

function cleanSource(source) {
  let text = String(source || '').trim();
  text = text.replace(/^```(?:mermaid)?\s*\n?/i, '').replace(/\n?```\s*$/, '');
  text = text.replace(/%%\{[\s\S]*?\}%%/g, '').trim();
  return text;
}

const isFlowchart = (text) => /^(flowchart|graph)\b/.test(text);

function prepared(source, { elk = true } = {}) {
  const text = cleanSource(source);
  if (!isFlowchart(text)) return text;
  // ELK untangles large flowcharts best. Dagre is the fallback for the shapes ELK handles badly.
  return `---\nconfig:\n  layout: ${elk ? 'elk' : 'dagre'}\n---\n${text}\n${semanticClasses()}`;
}

const KIND_NAMES = {
  auto: 'Auto', flowchart: 'Flowchart', sequence: 'Sequence', state: 'State', er: 'Entity relationship',
  class: 'Class', mindmap: 'Mind map', timeline: 'Timeline', gantt: 'Gantt', journey: 'Journey',
  quadrant: 'Quadrant',
};

const KEYWORD_NAMES = [
  [/^(flowchart|graph)\b/, 'Flowchart'], [/^sequenceDiagram\b/, 'Sequence'], [/^stateDiagram/, 'State'],
  [/^erDiagram\b/, 'Entity relationship'], [/^classDiagram/, 'Class'], [/^mindmap\b/, 'Mind map'],
  [/^timeline\b/, 'Timeline'], [/^gantt\b/, 'Gantt'], [/^journey\b/, 'Journey'],
  [/^quadrantChart\b/, 'Quadrant'], [/^pie\b/, 'Pie'], [/^gitGraph\b/, 'Git graph'],
  [/^block/, 'Block'], [/^architecture/, 'Architecture'], [/^sankey/, 'Sankey'], [/^xychart/, 'Chart'],
];

function drawnName(source) {
  const text = cleanSource(source);
  const hit = KEYWORD_NAMES.find(([pattern]) => pattern.test(text));
  return hit ? hit[1] : null;
}

// ---------------------------------------------------------------- rendering

let renderQueue = Promise.resolve();
let renderCount = 0;

function sweepStrays() {
  document.querySelectorAll('body > [id^="dmm"], body > [id^="mm"]').forEach((node) => node.remove());
}

// Mermaid keeps global state while it renders, so renders run one at a time.
function render(panel, source, { preview = false } = {}) {
  const token = ++panel.renderToken;
  const report = (ok, error) => post({ type: 'rendered', id: panel.block.data.id, panel: panel.data.id, ok, error });
  renderQueue = renderQueue.then(async () => {
    if (token !== panel.renderToken) return; // a newer render replaced this one
    const plain = cleanSource(source);
    if (!plain) return;
    const flowchart = isFlowchart(plain);
    const text = prepared(source);
    try {
      if (preview) {
        const valid = await mermaid.parse(text, { suppressErrors: true });
        if (!valid) return; // half-written source: keep what is on screen
      }
      let svg;
      try {
        ({ svg } = await mermaid.render(`mm${++renderCount}`, text));
      } catch (error) {
        // ELK rejects a few graph shapes. The standard layout draws anything that parses.
        if (!flowchart) throw error;
        sweepStrays();
        ({ svg } = await mermaid.render(`mm${++renderCount}`, prepared(source, { elk: false })));
      }
      if (flowchart && entryMisplaced(svg, plain)) {
        ({ svg } = await mermaid.render(`mm${++renderCount}`, prepared(source, { elk: false })));
      }
      if (token !== panel.renderToken) return;
      showSVG(panel, svg);
      if (!preview) report(true);
    } catch (error) {
      sweepStrays();
      if (!preview) report(false, String(error?.message || error).split('\n').slice(0, 6).join('\n'));
    }
  });
  return renderQueue;
}

// When a later step loops back to the first one, ELK sometimes sinks that first step to the
// far end of the diagram. A flow should start where the reader starts, so those cases are
// redrawn with the standard layout, which always leads with the first step.
function entryMisplaced(svg, text) {
  const header = text.split('\n')[0];
  const direction = (header.match(/\b(TD|TB|LR|BT|RL)\b/) || [])[1] || 'TD';
  if (direction === 'BT' || direction === 'RL') return false;
  const first = text.split('\n').slice(1)
    .map((line) => line.trim())
    .find((line) => line && !/^(subgraph|direction|end|classDef|class|style|linkStyle)\b/.test(line));
  const id = first && (first.match(/^([A-Za-z0-9_]+)/) || [])[1];
  if (!id) return false;

  const probe = document.createElement('div');
  probe.style.cssText = 'position:absolute;left:-99999px;top:0;visibility:hidden';
  probe.innerHTML = svg;
  sizeToViewBox(probe.querySelector('svg'));
  document.body.appendChild(probe);
  try {
    const nodes = Array.from(probe.querySelectorAll('g.node'));
    const entry = nodes.find((node) => node.id.includes(`flowchart-${id}-`));
    if (!entry || nodes.length < 3) return false;
    const edge = (node) => {
      const rect = node.getBoundingClientRect();
      return direction === 'LR' ? rect.left : rect.top;
    };
    const lead = Math.min(...nodes.map(edge));
    return edge(entry) - lead > 60;
  } finally {
    probe.remove();
  }
}

// Mermaid sizes its SVGs to their container. On the canvas they keep their natural size.
function sizeToViewBox(art) {
  if (!art) return;
  const box = art.viewBox?.baseVal;
  if (box && box.width > 0 && box.height > 0) {
    art.setAttribute('width', Math.ceil(box.width));
    art.setAttribute('height', Math.ceil(box.height));
  }
  art.style.maxWidth = 'none';
}

function showSVG(panel, svg) {
  const holder = document.createElement('div');
  holder.className = 'art';
  holder.innerHTML = svg;
  const art = holder.querySelector('svg');
  if (!art) return;
  sizeToViewBox(art);
  if (panel.diagram.classList.contains('blank')) holder.classList.add('fresh');
  panel.diagram.classList.remove('blank');
  panel.stage.replaceChildren(holder);
  if (autoFraming) fit({ animate: false });
}

function showBlank(panel) {
  panel.renderToken += 1;
  panel.diagram.classList.add('blank');
  const note = document.createElement('div');
  note.className = 'blank-note';
  note.textContent = 'Your diagram draws itself here as you write.';
  panel.stage.replaceChildren(note);
}

// ---------------------------------------------------------------- blocks and panels

const CHEVRON = '<svg width="8" height="5" viewBox="0 0 8 5" fill="none"><path d="M1 1l3 3 3-3" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/></svg>';
const ELLIPSIS = '<svg width="14" height="4" viewBox="0 0 14 4" fill="currentColor"><circle cx="2" cy="2" r="1.5"/><circle cx="7" cy="2" r="1.5"/><circle cx="12" cy="2" r="1.5"/></svg>';
const PLUS = '<svg width="12" height="12" viewBox="0 0 12 12" fill="none"><path d="M6 1.5v9M1.5 6h9" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>';

function anchorBelow(button) {
  const rect = button.getBoundingClientRect();
  return { x: Math.round(rect.left), y: Math.round(rect.bottom + 4) };
}

function addBlock(data) {
  const el = document.createElement('div');
  el.className = 'block';
  el.dataset.id = data.id;
  el.innerHTML = `
    <div class="card">
      <div class="card-head">
        <span class="title"></span>
        <button class="more" title="More">${ELLIPSIS}</button>
      </div>
      <div class="editor-mount"></div>
    </div>
    <div class="panels"></div>
    <button class="add-panel" title="Add another diagram from this text">${PLUS}</button>`;

  const block = {
    data: { id: data.id, x: data.x, y: data.y },
    el,
    title: el.querySelector('.title'),
    row: el.querySelector('.panels'),
    panels: [],
    editor: null,
  };
  blocks.set(data.id, block);

  block.editor = createEditor(el.querySelector('.editor-mount'), {
    html: data.html,
    onChange: (html, text) => post({ type: 'text', id: data.id, html, text }),
    onFocus: () => { autoFraming = false; },
  });

  el.addEventListener('pointerdown', () => { autoFraming = false; select(data.id); }, true);
  el.querySelector('.card-head .more').addEventListener('click', (event) => {
    post({ type: 'blockMenu', id: data.id, ...anchorBelow(event.currentTarget) });
  });
  el.querySelector('.add-panel').addEventListener('click', (event) => {
    post({ type: 'addPanel', id: data.id, ...anchorBelow(event.currentTarget) });
  });
  el.querySelector('.card-head').addEventListener('pointerdown', (event) => startDrag(block, event));

  place(block);
  (data.panels || []).forEach((panel) => addPanel(block, panel));
  paintTitle(block);
  world.appendChild(el);
  hint.hidden = true;
  return block;
}

function removeBlock(id) {
  const block = blocks.get(id);
  if (!block) return;
  block.panels.forEach((panel) => { panel.renderToken += 1; panels.delete(panel.data.id); });
  block.editor.destroy();
  block.el.remove();
  blocks.delete(id);
  if (selectedId === id) selectedId = null;
  hint.hidden = blocks.size > 0;
}

function addPanel(block, data) {
  const el = document.createElement('div');
  el.className = 'panel';
  el.dataset.id = data.id;
  el.innerHTML = `
    <div class="link"></div>
    <div class="diagram">
      <div class="diagram-head">
        <button class="kind" title="Diagram type"><span class="kind-label"></span>${CHEVRON}</button>
        <span class="status"></span>
        <button class="more" title="More">${ELLIPSIS}</button>
      </div>
      <div class="stage"></div>
    </div>`;

  const panel = {
    data: { ...data },
    block,
    el,
    diagram: el.querySelector('.diagram'),
    stage: el.querySelector('.stage'),
    kindLabel: el.querySelector('.kind-label'),
    status: el.querySelector('.status'),
    renderToken: 0,
  };
  panels.set(data.id, panel);
  block.panels.push(panel);
  block.row.appendChild(el);

  const ids = { id: block.data.id, panel: data.id };
  el.querySelector('.kind').addEventListener('click', (event) => {
    post({ type: 'kindMenu', ...ids, ...anchorBelow(event.currentTarget) });
  });
  el.querySelector('.more').addEventListener('click', (event) => {
    post({ type: 'panelMenu', ...ids, ...anchorBelow(event.currentTarget) });
  });
  panel.diagram.addEventListener('pointerdown', (event) => startDrag(block, event));

  paintKind(panel);
  paintStatus(panel, data.status || 'idle', data.error);
  if (data.source) render(panel, data.source);
  else showBlank(panel);
  return panel;
}

function removePanel(id) {
  const panel = panels.get(id);
  if (!panel) return;
  panel.renderToken += 1;
  panel.el.remove();
  panels.delete(id);
  panel.block.panels = panel.block.panels.filter((other) => other !== panel);
  paintTitle(panel.block);
}

function place(block) {
  block.el.style.left = `${block.data.x}px`;
  block.el.style.top = `${block.data.y}px`;
}

// The card is named after its first diagram.
function paintTitle(block) {
  const title = (block.panels[0]?.data.title || '').trim();
  block.title.textContent = title || 'Untitled';
  block.title.classList.toggle('untitled', !title);
}

function paintKind(panel) {
  const kind = panel.data.kind || 'auto';
  if (kind !== 'auto') {
    panel.kindLabel.textContent = KIND_NAMES[kind] || kind;
    return;
  }
  const drawn = panel.data.source ? drawnName(panel.data.source) : null;
  panel.kindLabel.textContent = drawn ? `Auto · ${drawn}` : 'Auto';
}

function paintStatus(panel, status, error) {
  panel.data.status = status;
  panel.el.classList.toggle('working', status === 'working');
  panel.status.className = `status${status === 'error' ? ' error' : ''}`;
  panel.status.replaceChildren();
  if (status === 'working') {
    panel.status.innerHTML = '<span class="dots"><i></i><i></i><i></i></span>Drawing';
  } else if (status === 'error') {
    const label = document.createElement('span');
    label.textContent = "Couldn't draw this";
    label.title = error || '';
    const retry = document.createElement('button');
    retry.className = 'retry';
    retry.textContent = 'Try again';
    retry.addEventListener('click', () => post({ type: 'retry', id: panel.block.data.id, panel: panel.data.id }));
    panel.status.append(label, retry);
  }
}

function select(id) {
  if (selectedId === id) return;
  blocks.get(selectedId)?.el.classList.remove('selected');
  selectedId = id;
  blocks.get(id)?.el.classList.add('selected');
}

// Dragging the card header or any diagram moves the whole block.
function startDrag(block, event) {
  if (event.button !== 0 || event.target.closest('button')) return;
  event.preventDefault();
  document.activeElement?.blur?.();
  const origin = { px: event.clientX, py: event.clientY, x: block.data.x, y: block.data.y };
  let moved = false;
  const move = (e) => {
    const dx = (e.clientX - origin.px) / view.k;
    const dy = (e.clientY - origin.py) / view.k;
    if (!moved && Math.hypot(dx, dy) * view.k < 3) return;
    moved = true;
    block.el.classList.add('dragging');
    block.data.x = Math.round(origin.x + dx);
    block.data.y = Math.round(origin.y + dy);
    place(block);
  };
  const end = () => {
    window.removeEventListener('pointermove', move);
    window.removeEventListener('pointerup', end);
    block.el.classList.remove('dragging');
    if (moved) post({ type: 'moved', id: block.data.id, x: block.data.x, y: block.data.y });
  };
  window.addEventListener('pointermove', move);
  window.addEventListener('pointerup', end);
}

// ---------------------------------------------------------------- pan and zoom

let viewTimer = null;

function applyView({ animate = false } = {}) {
  world.style.transition = animate ? 'transform 0.32s cubic-bezier(0.2, 0.8, 0.2, 1)' : '';
  world.style.transform = `translate(${view.x}px, ${view.y}px) scale(${view.k})`;
  const step = 24 * view.k * (view.k < 0.5 ? 2 : 1);
  viewport.style.backgroundSize = `${step}px ${step}px`;
  viewport.style.backgroundPosition = `${view.x}px ${view.y}px`;
  clearTimeout(viewTimer);
  const framed = autoFraming;
  viewTimer = setTimeout(() => post({ type: 'view', x: view.x, y: view.y, k: view.k, auto: framed }), 140);
}

function zoomAt(clientX, clientY, nextK, options) {
  autoFraming = false;
  const k = Math.min(MAX_ZOOM, Math.max(MIN_ZOOM, nextK));
  view.x = clientX - ((clientX - view.x) / view.k) * k;
  view.y = clientY - ((clientY - view.y) / view.k) * k;
  view.k = k;
  applyView(options);
}

function zoomCentered(nextK) {
  zoomAt(window.innerWidth / 2, (window.innerHeight + TOP_INSET) / 2, nextK, { animate: true });
}

function contentBounds() {
  let bounds = null;
  blocks.forEach(({ el, data }) => {
    const right = data.x + el.offsetWidth;
    const bottom = data.y + el.offsetHeight;
    bounds = bounds
      ? { x0: Math.min(bounds.x0, data.x), y0: Math.min(bounds.y0, data.y), x1: Math.max(bounds.x1, right), y1: Math.max(bounds.y1, bottom) }
      : { x0: data.x, y0: data.y, x1: right, y1: bottom };
  });
  return bounds;
}

function fit({ animate = true } = {}) {
  const bounds = contentBounds();
  if (!bounds) {
    Object.assign(view, { x: 0, y: 0, k: 1 });
    applyView({ animate });
    return;
  }
  const pad = 48;
  const width = window.innerWidth - pad * 2;
  const height = window.innerHeight - TOP_INSET - pad * 2;
  const k = Math.min(1, Math.max(MIN_ZOOM, Math.min(width / (bounds.x1 - bounds.x0), height / (bounds.y1 - bounds.y0))));
  view.k = k;
  view.x = pad + (width - (bounds.x1 - bounds.x0) * k) / 2 - bounds.x0 * k;
  view.y = TOP_INSET + pad + Math.max(0, (height - (bounds.y1 - bounds.y0) * k) / 2) - bounds.y0 * k;
  applyView({ animate });
}

function reveal(block) {
  const rect = block.el.getBoundingClientRect();
  const margin = 32;
  let dx = 0;
  let dy = 0;
  if (rect.left < margin) dx = margin - rect.left;
  else if (rect.left + 380 > window.innerWidth) dx = window.innerWidth - margin - (rect.left + 380);
  if (rect.top < TOP_INSET + margin) dy = TOP_INSET + margin - rect.top;
  else if (rect.top + 200 > window.innerHeight) dy = window.innerHeight - margin - (rect.top + 200);
  if (dx || dy) {
    autoFraming = false;
    view.x += dx;
    view.y += dy;
    applyView({ animate: true });
  }
}

viewport.addEventListener('wheel', (event) => {
  event.preventDefault();
  if (event.ctrlKey || event.metaKey) {
    zoomAt(event.clientX, event.clientY, view.k * Math.exp(-event.deltaY * 0.012));
  } else {
    autoFraming = false;
    view.x -= event.deltaX;
    view.y -= event.deltaY;
    applyView();
  }
}, { passive: false });

viewport.addEventListener('pointerdown', (event) => {
  if (event.target !== viewport && event.target !== world) return;
  if (event.button !== 0) return;
  document.activeElement?.blur?.();
  select(null);
  const origin = { px: event.clientX, py: event.clientY, x: view.x, y: view.y };
  const move = (e) => {
    autoFraming = false;
    viewport.classList.add('panning');
    view.x = origin.x + (e.clientX - origin.px);
    view.y = origin.y + (e.clientY - origin.py);
    applyView();
  };
  const end = () => {
    viewport.classList.remove('panning');
    window.removeEventListener('pointermove', move);
    window.removeEventListener('pointerup', end);
  };
  window.addEventListener('pointermove', move);
  window.addEventListener('pointerup', end);
});

viewport.addEventListener('dblclick', (event) => {
  if (event.target !== viewport && event.target !== world) return;
  post({
    type: 'create',
    x: Math.round((event.clientX - view.x) / view.k - 20),
    y: Math.round((event.clientY - view.y) / view.k - 18),
  });
});

// A free spot for a block added from the toolbar: under the lowest block.
function nextSpot() {
  const bounds = contentBounds();
  if (!bounds) {
    return { x: Math.round((72 - view.x) / view.k), y: Math.round((TOP_INSET + 40 - view.y) / view.k) };
  }
  return { x: bounds.x0, y: bounds.y1 + 56 };
}

// ---------------------------------------------------------------- bridge

const handlers = {
  load({ project }) {
    Array.from(blocks.keys()).forEach(removeBlock);
    selectedId = null;
    project.blocks.forEach(addBlock);
    hint.hidden = blocks.size > 0;
    autoFraming = !project.view;
    if (project.view) {
      Object.assign(view, project.view);
      applyView();
    } else {
      fit({ animate: false });
    }
  },
  requestCreate() {
    post({ type: 'create', ...nextSpot() });
  },
  addBlock({ block: data, focus }) {
    const block = addBlock(data);
    if (focus) {
      select(data.id);
      reveal(block);
      block.editor.focus();
    }
  },
  removeBlock({ id }) {
    removeBlock(id);
  },
  addPanel({ id, panel }) {
    const block = blocks.get(id);
    if (block) addPanel(block, panel);
  },
  removePanel({ panel }) {
    removePanel(panel);
  },
  // `preview` is a partial drawing still streaming in; it is shown but not kept.
  setDiagram({ panel: id, source, title, preview }) {
    const panel = panels.get(id);
    if (!panel) return;
    if (!preview) {
      panel.data.source = source;
      if (title !== undefined) panel.data.title = title;
      paintKind(panel);
      paintTitle(panel.block);
    }
    if (source) render(panel, source, { preview });
    else showBlank(panel);
  },
  setStatus({ panel: id, status, error }) {
    const panel = panels.get(id);
    if (panel) paintStatus(panel, status, error);
  },
  // Switching type shows what was already drawn for that type, if anything.
  setKind({ panel: id, kind, source, title }) {
    const panel = panels.get(id);
    if (!panel) return;
    Object.assign(panel.data, { kind, source: source || '', title: title || '' });
    paintKind(panel);
    paintTitle(panel.block);
    if (source) render(panel, source);
    else showBlank(panel);
  },
  zoom({ action }) {
    if (action === 'in') zoomCentered(view.k * 1.25);
    else if (action === 'out') zoomCentered(view.k / 1.25);
    else if (action === 'actual') zoomCentered(1);
    else if (action === 'fit') { autoFraming = false; fit(); }
  },
  focus({ id }) {
    const block = blocks.get(id);
    if (!block) return;
    select(id);
    reveal(block);
    block.editor.focus();
  },
  // Test hooks: replace a block's text, or press a key in its editor, as a person would.
  simulateTyping({ id, html }) {
    blocks.get(id)?.editor.setContent(html);
  },
  simulateKey({ id, key, shift = false, line = 0 }) {
    const editor = blocks.get(id)?.editor;
    if (!editor) return;
    const { view: pm } = editor;
    let position = 1;
    pm.state.doc.forEach((node, offset, index) => { if (index === line) position = offset + 1 + node.content.size; });
    pm.dispatch(pm.state.tr.setSelection(pm.state.selection.constructor.near(pm.state.doc.resolve(position))));
    pm.someProp('handleKeyDown', (handle) => handle(pm, new KeyboardEvent('keydown', { key, shiftKey: shift, bubbles: true })));
  },
};

window.Delineate = {
  receive(message) {
    handlers[message.type]?.(message);
  },
  // State for the end-to-end test hook.
  debugState() {
    return {
      view: { ...view },
      bounds: contentBounds(),
      window: [window.innerWidth, window.innerHeight],
      blocks: Array.from(blocks.values()).map((block) => ({
        id: block.data.id,
        left: block.el.getBoundingClientRect().left,
        top: block.el.getBoundingClientRect().top,
        lines: Array.from(block.el.querySelectorAll('.editor .line')).map((node) => ({
          level: Number(node.dataset.level), kind: node.dataset.kind, text: node.textContent,
        })),
        panels: block.panels.map((panel) => ({
          id: panel.data.id,
          kind: panel.data.kind,
          status: panel.data.status,
          drawn: Boolean(panel.stage.querySelector('svg')),
          label: panel.kindLabel.textContent,
        })),
      })),
    };
  },
  // Standalone SVG for export, with the card colour painted behind it.
  exportSVG(id) {
    const art = panels.get(id)?.stage.querySelector('svg');
    if (!art) return null;
    const copy = art.cloneNode(true);
    copy.setAttribute('xmlns', 'http://www.w3.org/2000/svg');
    copy.style.background = palette().surface;
    return {
      svg: new XMLSerializer().serializeToString(copy),
      width: Number(art.getAttribute('width')) || art.getBoundingClientRect().width / view.k,
      height: Number(art.getAttribute('height')) || art.getBoundingClientRect().height / view.k,
      background: palette().surface,
    };
  },
};

// Only the text editors get the system context menu.
document.addEventListener('contextmenu', (event) => {
  if (!event.target.closest?.('.editor')) event.preventDefault();
});

darkQuery.addEventListener('change', () => {
  configureMermaid();
  panels.forEach((panel) => { if (panel.data.source) render(panel, panel.data.source); });
});

mermaid.registerLayoutLoaders(elkLayouts);
configureMermaid();
applyView();
post({ type: 'ready' });
