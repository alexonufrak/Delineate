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
// The canvas runs underneath the glass sidebar, so things slide beneath it as you pan. This is
// how much of the left edge the sidebar covers; everything is framed in what is left.
let LEFT_INSET = 0;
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
  quadrant: 'Quadrant', wireframe: 'Mockup · Wireframe', lofi: 'Mockup · Lo-fi', hifi: 'Mockup · Hi-fi',
};

const MOCKUP_KINDS = new Set(['wireframe', 'lofi', 'hifi']);
const isMockup = (panel) => MOCKUP_KINDS.has(panel.data.kind);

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

// Shows a panel's source, whichever kind it is: Mermaid becomes SVG, a mockup runs in a frame.
function draw(panel, source, options) {
  if (isMockup(panel)) {
    if (!options?.preview) showMockup(panel, source);
    return;
  }
  render(panel, source, options);
}

let renderQueue = Promise.resolve();
let renderCount = 0;

// Mermaid lays a diagram out in the live document before handing back the SVG. Left to itself
// it does that at the top of the page, where the half-built diagram shows for a moment in the
// corner of the canvas. This gives it a place to work that is measurable but never painted.
const workshop = document.createElement('div');
workshop.setAttribute('aria-hidden', 'true');
workshop.style.cssText = 'position:fixed;left:-100000px;top:0;visibility:hidden;pointer-events:none;contain:layout style';
document.body.appendChild(workshop);

function renderOffscreen(text) {
  return mermaid.render(`mm${++renderCount}`, text, workshop);
}

function sweepStrays() {
  workshop.replaceChildren();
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
        ({ svg } = await renderOffscreen(text));
      } catch (error) {
        // ELK rejects a few graph shapes. The standard layout draws anything that parses.
        if (!flowchart) throw error;
        sweepStrays();
        ({ svg } = await renderOffscreen(prepared(source, { elk: false })));
      }
      if (flowchart && entryMisplaced(svg, plain)) {
        ({ svg } = await renderOffscreen(prepared(source, { elk: false })));
      }
      workshop.replaceChildren();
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
  fitThumb(panel);
  if (autoFraming) fit({ animate: false });
}

function showBlank(panel) {
  panel.renderToken += 1;
  panel.diagram.classList.add('blank');
  const note = document.createElement('div');
  note.className = 'blank-note';
  note.textContent = isMockup(panel)
    ? 'Your prototype builds itself here as you write.'
    : 'Your diagram draws itself here as you write.';
  panel.stage.replaceChildren(note);
}

// ---------------------------------------------------------------- mockups

// A mockup is a whole HTML document Claude wrote. It runs in a frame with no access to the
// canvas, the app, the network or storage: scripts only, an opaque origin, and a content policy
// that allows nothing from outside the document itself.
const FRAMES = { phone: [390, 780], tablet: [820, 1080], desktop: [1200, 760] };
const MOCKUP_POLICY = "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:";
const MOCKUP_LOAD_LIMIT = 6000;

function cleanHTML(source) {
  return String(source || '').trim().replace(/^```(?:html)?\s*\n?/i, '').replace(/\n?```\s*$/, '');
}

function frameOf(html) {
  const name = (html.match(/<html[^>]*\bdata-frame\s*=\s*["']?(phone|tablet|desktop)/i) || [])[1];
  return FRAMES[name?.toLowerCase()] ? name.toLowerCase() : 'desktop';
}

// Reports back from inside the frame: that the page loaded, or the first error it threw while
// loading. This is the mockup's equivalent of Mermaid's parser.
function mockupShim(token) {
  return `<script>(function(){var t=${JSON.stringify(token)},done=false;`
    + 'function say(m){if(done)return;done=true;m.delineate=t;parent.postMessage(m,"*")}'
    + 'addEventListener("error",function(e){say({error:String(e.message||"Script error")})});'
    + 'addEventListener("unhandledrejection",function(e){say({error:String(e.reason&&e.reason.message||e.reason||"Unhandled rejection")})});'
    + 'addEventListener("load",function(){setTimeout(function(){'
    + 'var b=document.body;if(!b||(!b.children.length&&!b.textContent.trim()))say({error:"The page rendered nothing."});else say({loaded:true})'
    + '},80)});})();</' + 'script>';
}

function mockupDocument(html, token) {
  const inject = `<meta http-equiv="Content-Security-Policy" content="${MOCKUP_POLICY}">${mockupShim(token)}`;
  // Inside the head, so the doctype stays first and the page keeps standards mode.
  if (/<head[^>]*>/i.test(html)) return html.replace(/<head[^>]*>/i, (tag) => tag + inject);
  if (/<html[^>]*>/i.test(html)) return html.replace(/<html[^>]*>/i, (tag) => `${tag}<head>${inject}</head>`);
  return `<!doctype html><html><head>${inject}</head><body>${html}</body></html>`;
}

const mockupReports = new Map(); // token -> finish(ok, error)

window.addEventListener('message', (event) => {
  const token = event.data?.delineate;
  const finish = mockupReports.get(token);
  if (!finish) return;
  finish(event.source, !event.data.error, event.data.error);
});

function showMockup(panel, source) {
  const renderToken = ++panel.renderToken;
  const html = cleanHTML(source);
  if (!html) return;
  const name = frameOf(html);
  const [width, height] = FRAMES[name];
  const token = `${panel.data.id}:${renderToken}:${Math.random().toString(36).slice(2)}`;

  const holder = document.createElement('div');
  holder.className = `art mock ${name}`;
  holder.style.width = `${width}px`;
  holder.style.height = `${height}px`;
  const frame = document.createElement('iframe');
  frame.setAttribute('sandbox', 'allow-scripts');
  frame.setAttribute('title', 'Prototype');
  frame.srcdoc = mockupDocument(html, token);
  const veil = document.createElement('button');
  veil.className = 'mock-veil';
  veil.innerHTML = '<span>Click to interact</span>';
  veil.addEventListener('click', () => { if (!panel.block.dragged) setLive(panel); });
  holder.append(frame, veil);

  const report = (ok, error) => post({ type: 'rendered', id: panel.block.data.id, panel: panel.data.id, ok, error });
  const timer = setTimeout(() => settle(frame.contentWindow, true), MOCKUP_LOAD_LIMIT);
  function settle(sender, ok, error) {
    if (sender !== frame.contentWindow) return; // not from this frame
    clearTimeout(timer);
    mockupReports.delete(token);
    if (renderToken === panel.renderToken) report(ok, error);
  }
  mockupReports.set(token, settle);

  if (panel.diagram.classList.contains('blank')) holder.classList.add('fresh');
  panel.diagram.classList.remove('blank');
  panel.stage.replaceChildren(holder);
  fitThumb(panel);
  if (autoFraming) fit({ animate: false });
}

// A live frame takes every click and scroll that lands on it, which would trap the canvas.
// So a prototype is a picture until it is clicked, and goes back to one on a click elsewhere.
let livePanel = null;

function setLive(panel) {
  if (livePanel === panel) return;
  livePanel?.stage.querySelector('.mock')?.classList.remove('live');
  livePanel = panel;
  panel?.stage.querySelector('.mock')?.classList.add('live');
}

document.addEventListener('pointerdown', (event) => {
  if (livePanel && !event.target.closest?.('.mock.live')) setLive(null);
}, true);

// ---------------------------------------------------------------- blocks and panels

const CHEVRON = '<svg width="8" height="5" viewBox="0 0 8 5" fill="none"><path d="M1 1l3 3 3-3" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/></svg>';
const ELLIPSIS = '<svg width="14" height="4" viewBox="0 0 14 4" fill="currentColor"><circle cx="2" cy="2" r="1.5"/><circle cx="7" cy="2" r="1.5"/><circle cx="12" cy="2" r="1.5"/></svg>';
const HOME = '<svg width="13" height="12" viewBox="0 0 13 12" fill="none"><path d="M5 2.5L1.5 6 5 9.5M2 6h6.5a3 3 0 013 3v1" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/></svg>';
const LOCK = '<svg width="12" height="13" viewBox="0 0 12 13" fill="none"><rect x="2" y="5.75" width="8" height="5.75" rx="1.6" stroke="currentColor" stroke-width="1.4"/><path d="M4 5.5V4a2 2 0 014 0v1.5" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg>';
const UNLOCK = '<svg width="12" height="13" viewBox="0 0 12 13" fill="none"><rect x="2" y="5.75" width="8" height="5.75" rx="1.6" stroke="currentColor" stroke-width="1.4"/><path d="M4 5.5V4a2 2 0 013.8-.9" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg>';
const TUCK = '<svg width="12" height="12" viewBox="0 0 12 12" fill="none"><path d="M2.5 6h7" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>';
const UNTUCK = '<svg width="12" height="12" viewBox="0 0 12 12" fill="none"><rect x="2.25" y="2.25" width="7.5" height="7.5" rx="2" stroke="currentColor" stroke-width="1.5"/></svg>';
const STACK = '<svg width="13" height="13" viewBox="0 0 13 13" fill="none"><path d="M6.5 1.6l5 2.6-5 2.6-5-2.6 5-2.6z" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"/><path d="M1.8 6.6l4.7 2.4 4.7-2.4M1.8 8.9l4.7 2.4 4.7-2.4" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></svg>';
const SPREAD = '<svg width="13" height="13" viewBox="0 0 13 13" fill="none"><rect x="1.4" y="2.4" width="4.2" height="8.2" rx="1.3" stroke="currentColor" stroke-width="1.4"/><rect x="7.4" y="2.4" width="4.2" height="8.2" rx="1.3" stroke="currentColor" stroke-width="1.4"/></svg>';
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
    <svg class="rail"></svg>
    <div class="card-home">
      <div class="card">
        <div class="card-head">
          <span class="title"></span>
          <button class="send-home" title="Send the input back to its place">${HOME}</button>
          <button class="more" title="More">${ELLIPSIS}</button>
        </div>
        <div class="editor-mount"></div>
      </div>
    </div>
    <div class="stack"></div>
    <div class="panels"></div>
    <div class="tools">
      <button class="add-panel" title="Add another diagram from this text">${PLUS}</button>
      <button class="stack-all"></button>
    </div>`;

  const block = {
    data: { id: data.id, x: data.x, y: data.y },
    el,
    title: el.querySelector('.title'),
    row: el.querySelector('.panels'),
    stack: el.querySelector('.stack'),
    rail: el.querySelector('.rail'),
    home: el.querySelector('.card-home'),
    card: el.querySelector('.card'),
    panels: [],
    editor: null,
    follow: true, // the input keeps up with the view while its diagrams are on screen
    shift: { x: 0, y: 0, scale: 1 },
    size: null,
  };
  blocks.set(data.id, block);
  // Diagrams change size as they are drawn; the connectors and the following input track that.
  block.observer = new ResizeObserver(() => {
    measure(block);
    drawRail(block);
    updateFollow(block);
    block.panels.forEach((panel) => { if (panel.data.collapsed) fitThumb(panel); });
  });
  block.observer.observe(el);
  block.observer.observe(block.card);

  block.editor = createEditor(el.querySelector('.editor-mount'), {
    html: data.html,
    onChange: (html, text) => post({ type: 'text', id: data.id, html, text }),
    onFocus: () => { autoFraming = false; },
  });

  el.addEventListener('pointerdown', () => { autoFraming = false; select(data.id); }, true);
  el.querySelector('.card-head .more').addEventListener('click', (event) => {
    post({ type: 'blockMenu', id: data.id, ...anchorBelow(event.currentTarget) });
  });
  el.querySelector('.send-home').addEventListener('click', () => {
    block.follow = false;
    updateFollow(block, { animate: true });
  });
  block.stackAll = el.querySelector('.stack-all');
  block.stackAll.addEventListener('click', () => {
    // Stacks every open diagram; once they are all stacked, the same button opens them all.
    changeCollapsed(block, block.panels, block.panels.some((panel) => !panel.data.collapsed));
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
  block.panels.forEach((panel) => {
    panel.renderToken += 1;
    panels.delete(panel.data.id);
    if (livePanel === panel) livePanel = null;
  });
  block.observer.disconnect();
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
    <div class="diagram">
      <div class="diagram-head">
        <button class="kind" title="Diagram type"><span class="kind-label"></span>${CHEVRON}</button>
        <span class="pill-title"></span>
        <span class="status"></span>
        <span class="stale-note">Notes changed</span>
        <button class="lock"></button>
        <button class="tuck" title="Tuck into the stack">${TUCK}</button>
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
    pillTitle: el.querySelector('.pill-title'),
    tuck: el.querySelector('.tuck'),
    lock: el.querySelector('.lock'),
    status: el.querySelector('.status'),
    renderToken: 0,
  };
  panels.set(data.id, panel);
  block.panels.push(panel);
  seat(panel);
  panel.tuck.addEventListener('click', (event) => {
    // Stop here: the same click reaching the diagram would count as a click on the new
    // thumbnail and open it straight back up.
    event.stopPropagation();
    setCollapsed(panel, !panel.data.collapsed);
  });
  // A tucked diagram is a thumbnail; clicking it opens it again.
  panel.diagram.addEventListener('click', (event) => {
    if (panel.data.collapsed && !block.dragged && !event.target.closest('button')) setCollapsed(panel, false);
  });

  const ids = { id: block.data.id, panel: data.id };
  el.querySelector('.kind').addEventListener('click', (event) => {
    post({ type: 'kindMenu', ...ids, ...anchorBelow(event.currentTarget) });
  });
  el.querySelector('.more').addEventListener('click', (event) => {
    post({ type: 'panelMenu', ...ids, ...anchorBelow(event.currentTarget) });
  });
  panel.diagram.addEventListener('pointerdown', (event) => startDrag(block, event));

  panel.lock.addEventListener('click', (event) => {
    event.stopPropagation();
    post({ type: 'lock', ...ids, locked: !panel.data.locked });
  });
  paintKind(panel);
  paintLock(panel);
  paintStatus(panel, data.status || 'idle', data.error);
  if (data.source) draw(panel, data.source);
  else showBlank(panel);
  return panel;
}

function removePanel(id) {
  const panel = panels.get(id);
  if (!panel) return;
  if (livePanel === panel) livePanel = null;
  panel.renderToken += 1;
  panel.el.remove();
  panels.delete(id);
  panel.block.panels = panel.block.panels.filter((other) => other !== panel);
  paintTitle(panel.block);
  drawRail(panel.block);
}

// Puts a panel where it belongs: in the row of open diagrams, or in the stack of tucked ones,
// keeping the order the diagrams were added in. Only this panel moves, because moving a
// prototype's frame restarts it.
function seat(panel) {
  const { block } = panel;
  const collapsed = Boolean(panel.data.collapsed);
  const after = block.panels.slice(block.panels.indexOf(panel) + 1)
    .find((other) => Boolean(other.data.collapsed) === collapsed && other.el.parentNode);
  (collapsed ? block.stack : block.row).insertBefore(panel.el, after ? after.el : null);
  panel.el.classList.toggle('collapsed', collapsed);
  panel.tuck.innerHTML = collapsed ? UNTUCK : TUCK;
  panel.tuck.title = collapsed ? 'Open this diagram' : 'Tuck into the stack';
  if (livePanel === panel) setLive(null);
  fitThumb(panel);
}

// A tucked diagram is the diagram itself, shrunk to a thumbnail, so the stack is a pile of
// miniatures you can recognise at a glance rather than a list of names.
const THUMB = { width: 200, height: 112, pad: 8 };

function fitThumb(panel) {
  const art = panel.stage.querySelector('.art');
  if (!art) return;
  if (!panel.data.collapsed) {
    Object.assign(art.style, { position: '', left: '', top: '', transform: '', transformOrigin: '' });
    return;
  }
  art.classList.remove('fresh');
  art.style.position = 'absolute';
  art.style.transform = '';
  const width = art.offsetWidth;
  const height = art.offsetHeight;
  if (!width || !height) return;
  const scale = Math.min((THUMB.width - THUMB.pad * 2) / width, (THUMB.height - THUMB.pad * 2) / height, 1);
  Object.assign(art.style, {
    left: `${(THUMB.width - width * scale) / 2}px`,
    top: `${(THUMB.height - height * scale) / 2}px`,
    transformOrigin: '0 0',
    transform: `scale(${scale})`,
  });
}

function setCollapsed(panel, collapsed, options) {
  changeCollapsed(panel.block, [panel], collapsed, options);
}

// ---------------------------------------------------------------- tucking and opening, in motion

// Tucking a diagram doesn't swap a big card for a small one. The diagram itself flies to the
// stack, shrinking as it goes, and lands as its thumbnail; opening one grows it back out of
// the pile. Everything it leaves behind or pushes aside glides to its new place.
const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
const SPRING = 'cubic-bezier(0.22, 1.16, 0.36, 1)';
const GLIDE = 'cubic-bezier(0.3, 0, 0.15, 1)';
const MORPH_MS = 480;
const STAGGER_MS = 55;

function changeCollapsed(block, candidates, collapsed, { report = true } = {}) {
  const changing = candidates.filter((panel) => Boolean(panel.data.collapsed) !== collapsed);
  if (!changing.length) return;
  const moving = !reduceMotion.matches && block.el.isConnected;

  let before = null;
  const ghosts = new Map();
  if (moving) {
    // Settle anything still in flight, so positions are measured at rest.
    block.el.getAnimations({ subtree: true }).forEach((animation) => animation.finish());
    block.el.querySelectorAll('.ghost').forEach((ghost) => ghost.remove());
    before = measureLayout(block);
    if (collapsed) changing.forEach((panel) => ghosts.set(panel, ghostOf(panel, block, before.get(panel.diagram))));
  }

  changing.forEach((panel) => {
    panel.data.collapsed = collapsed;
    seat(panel);
    if (report) post({ type: 'collapsed', id: block.data.id, panel: panel.data.id, collapsed });
  });
  paintTitle(block);
  drawRail(block);
  if (moving) morph(block, changing, collapsed, before, ghosts);
}

function measureLayout(block) {
  const rects = new Map();
  block.panels.forEach((panel) => rects.set(panel.diagram, panel.diagram.getBoundingClientRect()));
  const tools = block.el.querySelector('.tools');
  rects.set(tools, tools.getBoundingClientRect());
  return rects;
}

// A stand-in for a diagram at the size and place it has right now. It is what flies to the
// stack, so the real element can already be sitting there as a thumbnail.
function ghostOf(panel, block, rect) {
  const origin = block.el.getBoundingClientRect();
  const ghost = panel.diagram.cloneNode(true);
  ghost.classList.add('ghost');
  // A cloned frame would load the prototype a second time. A blank sheet stands in for it.
  ghost.querySelectorAll('iframe').forEach((frame) => frame.replaceWith(Object.assign(document.createElement('div'), { className: 'ghost-sheet' })));
  // Ids stay: Mermaid scopes each diagram's colours to its SVG's id.
  Object.assign(ghost.style, {
    left: `${(rect.left - origin.left) / view.k}px`,
    top: `${(rect.top - origin.top) / view.k}px`,
    width: `${rect.width / view.k}px`,
    height: `${rect.height / view.k}px`,
  });
  block.el.appendChild(ghost);
  return ghost;
}

function morph(block, changing, collapsed, before, ghosts) {
  const k = view.k;
  const play = (el, frames, options) => el.animate(frames, { duration: MORPH_MS, fill: 'backwards', ...options });

  before.forEach((first, el) => {
    if (!el.isConnected) return;
    const last = el.getBoundingClientRect();
    const dx = (first.left - last.left) / k;
    const dy = (first.top - last.top) / k;
    const panel = changing.find((candidate) => candidate.diagram === el);

    if (!panel) {
      // A neighbour: glide from where it was to where it is now.
      if (Math.abs(dx) > 0.5 || Math.abs(dy) > 0.5) {
        play(el, [{ transform: `translate(${dx}px, ${dy}px)` }, { transform: 'none' }], { easing: SPRING });
      }
      return;
    }

    const delay = changing.indexOf(panel) * STAGGER_MS;
    if (collapsed) {
      // The full diagram flies to the pile and shrinks to the thumbnail's width, thinning out
      // as it arrives, while the thumbnail pops in underneath it.
      const ghost = ghosts.get(panel);
      const scale = last.width / first.width;
      play(ghost, [
        { transform: 'none', opacity: 1 },
        { opacity: 1, offset: 0.6 },
        { transform: `translate(${-dx}px, ${-dy}px) scale(${scale})`, opacity: 0 },
      ], { delay, easing: GLIDE, fill: 'both' }).finished.then(() => ghost.remove(), () => ghost.remove());
      play(el, [
        { opacity: 0, transform: 'scale(0.8)' },
        { opacity: 0, transform: 'scale(0.8)', offset: 0.5 },
        { opacity: 1, transform: 'none' },
      ], { delay, duration: MORPH_MS + 160, easing: SPRING });
    } else {
      // The diagram grows out of its thumbnail's spot, with a little overshoot as it lands.
      const scale = first.width / last.width;
      play(el, [
        { transform: `translate(${dx}px, ${dy}px) scale(${scale})`, opacity: 0.5 },
        { opacity: 1, offset: 0.35 },
        { transform: 'none', opacity: 1 },
      ], { delay, duration: MORPH_MS + 60, easing: SPRING });
    }
  });

  // The connectors are redrawn for the new layout; they fade in once things have landed.
  play(block.rail, [{ opacity: 0 }, { opacity: 0, offset: 0.55 }, { opacity: 1 }], { duration: MORPH_MS + 120 });
}

// ---------------------------------------------------------------- connectors

// Every diagram hangs off the input, never off the diagram before it: the first sits straight
// across from the card, and the rest branch from a line that runs over the top of the row.
const RAIL_Y = 22;
const CARD_WIDTH = 340;

function paintTools(block) {
  const anyOpen = block.panels.some((panel) => !panel.data.collapsed);
  block.stackAll.innerHTML = anyOpen ? STACK : SPREAD;
  block.stackAll.title = anyOpen ? 'Stack all diagrams' : 'Open all diagrams';
}

function drawRail(block) {
  paintTools(block);
  const items = [];
  if (block.stack.children.length) {
    items.push({ x: block.stack.offsetLeft, working: block.panels.some((p) => p.data.collapsed && p.data.status === 'working') });
  }
  block.panels.filter((p) => !p.data.collapsed).forEach((p) => {
    items.push({ x: p.el.offsetLeft, working: p.data.status === 'working' });
  });
  if (!items.length) { block.rail.replaceChildren(); return; }

  const dot = (x, y, working) => `<circle cx="${x}" cy="${y}" r="3"${working ? ' class="working"' : ''}/>`;
  let path = `M${CARD_WIDTH} ${RAIL_Y}H${items[0].x}`;
  let dots = dot(items[0].x, RAIL_Y, items[0].working);
  if (items.length > 1) {
    const trunk = CARD_WIDTH + 14;
    const top = -14;
    const r = 8;
    const drops = items.slice(1).map((item) => ({ ...item, x: item.x + 28 }));
    const last = drops[drops.length - 1].x;
    path += `M${trunk} ${RAIL_Y}V${top + r}Q${trunk} ${top} ${trunk + r} ${top}H${last - r}Q${last} ${top} ${last} ${top + r}V0`;
    drops.slice(0, -1).forEach((drop) => { path += `M${drop.x} ${top}V0`; });
    drops.forEach((drop) => { dots += dot(drop.x, 0, drop.working); });
  }
  block.rail.innerHTML = `<path d="${path}"/>${dots}`;
}

// ---------------------------------------------------------------- the following input

// A row of diagrams can be far wider than the window, which would leave the text that drives
// them off screen. So the input behaves like a sticky header for its own block: while any of
// the block is in view, the card rides along the leading edge of the window, and it stops at
// the block's far edge, so it never follows you to a different input. "Send back" parks it at
// home until home comes back into view.
function measure(block) {
  block.size = {
    width: block.el.offsetWidth, height: block.el.offsetHeight,
    cardWidth: block.home.offsetWidth, cardHeight: block.card.offsetHeight,
  };
}

function updateFollow(block, { animate = false } = {}) {
  if (!block.size) return;
  const { width, height, cardWidth, cardHeight } = block.size;
  const margin = 16 / view.k;
  const clamp = (value, max) => Math.min(Math.max(value, 0), Math.max(0, max));
  const wantX = (LEFT_INSET - view.x) / view.k + margin - block.data.x;
  const wantY = (TOP_INSET - view.y) / view.k + margin - block.data.y;

  // Zoomed in, a following input would grow with the diagrams and bury them. Once it leaves
  // home it eases down to the size it has at 100%, and never gets bigger on screen than that.
  const travelled = Math.hypot(clamp(wantX, width), clamp(wantY, height)) * view.k;
  const cap = view.k > 1 ? 1 / view.k : 1;
  let scale = block.follow ? 1 + (cap - 1) * Math.min(1, travelled / 120) : 1;

  const room = (window.innerHeight - TOP_INSET - 32) / view.k / scale; // in the card's own units
  const tall = Math.min(cardHeight, room) * scale;
  let x = clamp(wantX, width - 44 - cardWidth * scale);
  let y = clamp(wantY, height - tall);
  if (x === 0 && y === 0) block.follow = true; // home is in view again
  if (!block.follow) { x = 0; y = 0; }
  const away = x > 0 || y > 0;
  if (!away) scale = 1;
  if (x === block.shift.x && y === block.shift.y && scale === block.shift.scale && !animate) return;
  block.shift = { x, y, scale };
  block.card.style.transition = animate ? 'transform 0.32s cubic-bezier(0.2, 0.8, 0.2, 1)' : '';
  block.card.style.transform = away ? `translate(${x}px, ${y}px) scale(${scale})` : '';
  block.card.style.maxHeight = away ? `${room}px` : '';
  block.home.classList.toggle('away', away);
  block.home.classList.toggle('floating', x > 0); // over the diagrams, not just down its own column
}

function place(block) {
  block.el.style.left = `${block.data.x}px`;
  block.el.style.top = `${block.data.y}px`;
  updateFollow(block);
}

// The card is named after its first diagram.
function paintTitle(block) {
  const title = (block.panels[0]?.data.title || '').trim();
  block.title.textContent = title || 'Untitled';
  block.title.classList.toggle('untitled', !title);
  block.panels.forEach((panel) => {
    panel.pillTitle.textContent = (panel.data.title || '').trim() || KIND_NAMES[panel.data.kind] || 'Diagram';
  });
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

// A locked diagram stays as it is while the text changes. If the text has moved on since, it
// says so, and unlocking brings it up to date.
function paintLock(panel) {
  const locked = Boolean(panel.data.locked);
  panel.el.classList.toggle('locked', locked);
  panel.el.classList.toggle('stale', locked && Boolean(panel.data.stale));
  panel.lock.innerHTML = locked ? LOCK : UNLOCK;
  panel.lock.title = locked
    ? 'Locked: this diagram ignores changes to the text. Click to unlock.'
    : 'Lock this diagram so changes to the text leave it alone';
}

function paintStatus(panel, status, error) {
  const changed = panel.data.status !== status;
  panel.data.status = status;
  if (changed) drawRail(panel.block);
  panel.el.classList.toggle('working', status === 'working');
  panel.status.className = `status${status === 'error' ? ' error' : ''}`;
  panel.status.replaceChildren();
  if (status === 'working') {
    panel.status.innerHTML = `<span class="spinner"></span>${isMockup(panel) ? 'Building' : 'Drawing'}`;
  } else if (status === 'error') {
    const label = document.createElement('span');
    label.textContent = isMockup(panel) ? "Couldn't build this" : "Couldn't draw this";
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
    // The click that ends a drag must not also switch a prototype on.
    block.dragged = moved;
    setTimeout(() => { block.dragged = false; }, 0);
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
  // On an animated zoom the following inputs ease along with the canvas instead of snapping.
  blocks.forEach((block) => updateFollow(block, { animate }));
  clearTimeout(viewTimer);
  const framed = autoFraming;
  viewTimer = setTimeout(() => post({ type: 'view', x: view.x - LEFT_INSET, y: view.y, k: view.k, auto: framed }), 140);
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
  zoomAt((window.innerWidth + LEFT_INSET) / 2, (window.innerHeight + TOP_INSET) / 2, nextK, { animate: true });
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
    Object.assign(view, { x: LEFT_INSET, y: 0, k: 1 });
    applyView({ animate });
    return;
  }
  const pad = 48;
  const width = window.innerWidth - LEFT_INSET - pad * 2;
  const height = window.innerHeight - TOP_INSET - pad * 2;
  const k = Math.min(1, Math.max(MIN_ZOOM, Math.min(width / (bounds.x1 - bounds.x0), height / (bounds.y1 - bounds.y0))));
  view.k = k;
  view.x = LEFT_INSET + pad + (width - (bounds.x1 - bounds.x0) * k) / 2 - bounds.x0 * k;
  view.y = TOP_INSET + pad + Math.max(0, (height - (bounds.y1 - bounds.y0) * k) / 2) - bounds.y0 * k;
  applyView({ animate });
}

function reveal(block) {
  const rect = block.el.getBoundingClientRect();
  const margin = 32;
  let dx = 0;
  let dy = 0;
  if (rect.left < LEFT_INSET + margin) dx = LEFT_INSET + margin - rect.left;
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
  // A following input can be taller than the window; its text scrolls in place.
  const scroller = !event.ctrlKey && !event.metaKey && event.target.closest?.('.card-home.away .editor-mount');
  if (scroller && scroller.scrollHeight > scroller.clientHeight) return;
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
    return { x: Math.round((LEFT_INSET + 72 - view.x) / view.k), y: Math.round((TOP_INSET + 40 - view.y) / view.k) };
  }
  return { x: bounds.x0, y: bounds.y1 + 56 };
}

// Test hook: counts anything Mermaid puts directly on the page that would actually be painted.
let strayCount = 0;
const strayKinds = {};
new MutationObserver((records) => {
  records.forEach((record) => record.addedNodes.forEach((node) => {
    if (node !== workshop && node.nodeType === 1 && /^(d?mm\d|svg$)/i.test(node.id || node.tagName) && node.isConnected && getComputedStyle(node).visibility !== 'hidden') { strayCount += 1; strayKinds[`${node.tagName}#${node.id}|${node.getAttribute('style') || ''}`.slice(0, 120)] = 1; }
  }));
}).observe(document.body, { childList: true });

// ---------------------------------------------------------------- bridge

const handlers = {
  // The sidebar opened, closed or was resized. What is on screen stays where it is relative
  // to the visible canvas.
  insets({ left }) {
    const delta = left - LEFT_INSET;
    if (!delta) return;
    LEFT_INSET = left;
    hint.style.marginLeft = `${left / 2}px`;
    if (autoFraming) { fit({ animate: false }); return; }
    const framed = autoFraming;
    view.x += delta;
    applyView();
    autoFraming = framed;
  },
  load({ project }) {
    Array.from(blocks.keys()).forEach(removeBlock);
    selectedId = null;
    project.blocks.forEach(addBlock);
    hint.hidden = blocks.size > 0;
    autoFraming = !project.view;
    if (project.view) {
      // Saved views are measured from the edge of the visible canvas, not of the window.
      Object.assign(view, project.view, { x: project.view.x + LEFT_INSET });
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
    if (source) draw(panel, source, { preview });
    else if (!preview) showBlank(panel);
  },
  setLocked({ panel: id, locked, stale }) {
    const panel = panels.get(id);
    if (!panel) return;
    Object.assign(panel.data, { locked, stale });
    paintLock(panel);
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
    paintStatus(panel, panel.data.status || 'idle');
    if (source) draw(panel, source);
    else showBlank(panel);
  },
  simulateCollapse({ panel: id, collapsed }) {
    const panel = panels.get(id);
    if (panel) setCollapsed(panel, collapsed);
  },
  // Tucks every diagram of an input into its stack, or opens them all.
  collapseAll({ id, collapsed }) {
    const block = blocks.get(id);
    if (block) changeCollapsed(block, block.panels, collapsed);
  },
  restartMockup({ panel: id }) {
    const panel = panels.get(id);
    if (panel && isMockup(panel) && panel.data.source) showMockup(panel, panel.data.source);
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
  // Where a copy of this block should go: right under it, or under everything if that is taken.
  spotBelow(id) {
    const block = blocks.get(id);
    if (!block) return nextSpot();
    const spot = { x: block.data.x, y: block.data.y + block.el.offsetHeight + 56 };
    const size = { width: block.el.offsetWidth, height: block.el.offsetHeight };
    const taken = Array.from(blocks.values()).some(({ data, el }) => (
      data.x < spot.x + size.width && data.x + el.offsetWidth > spot.x
      && data.y < spot.y + size.height && data.y + el.offsetHeight > spot.y
    ));
    return taken ? nextSpot() : spot;
  },
  // Test hook: pan as a person would, by a number of screen points.
  debugPan(dx, dy) {
    autoFraming = false;
    view.x += dx;
    view.y += dy;
    applyView();
  },
  // State for the end-to-end test hook.
  debugState() {
    return {
      view: { ...view },
      bounds: contentBounds(),
      window: [window.innerWidth, window.innerHeight],
      inset: LEFT_INSET,
      everStray: strayCount,
      // What a measuring element Mermaid drops on the page would look like right now.
      looseSVG: (() => {
        const probe = document.body.appendChild(document.createElementNS('http://www.w3.org/2000/svg', 'svg'));
        const style = getComputedStyle(probe);
        const result = `${style.visibility} ${style.position} ${Math.round(probe.getBoundingClientRect().left)}`;
        probe.remove();
        return result;
      })(),
      strayKinds: Object.keys(strayKinds).slice(0, 12),
      blocks: Array.from(blocks.values()).map((block) => ({
        id: block.data.id,
        left: block.el.getBoundingClientRect().left,
        top: block.el.getBoundingClientRect().top,
        card: { width: block.card.getBoundingClientRect().width, left: block.card.getBoundingClientRect().left, top: block.card.getBoundingClientRect().top, floating: block.home.classList.contains('floating') },
        right: block.el.getBoundingClientRect().right,
        rail: block.rail.querySelectorAll('circle').length,
        lines: Array.from(block.el.querySelectorAll('.editor .line')).map((node) => ({
          level: Number(node.dataset.level), kind: node.dataset.kind, text: node.textContent,
        })),
        panels: block.panels.map((panel) => ({
          id: panel.data.id,
          kind: panel.data.kind,
          status: panel.data.status,
          collapsed: Boolean(panel.data.collapsed),
          locked: Boolean(panel.data.locked),
          stale: panel.el.classList.contains('stale'),
          inStack: panel.el.parentNode === block.stack,
          left: panel.el.getBoundingClientRect().left,
          drawn: Boolean(panel.stage.querySelector('svg, iframe')),
          frame: panel.stage.querySelector('.mock')?.className || null,
          label: panel.kindLabel.textContent,
        })),
      })),
    };
  },
  // Standalone SVG for export, with the card colour painted behind it.
  exportSVG(id) {
    const art = panels.get(id)?.stage.querySelector(':scope > .art > svg');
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
  // Mockups carry their own colours, and redrawing one would throw away where the person is in it.
  panels.forEach((panel) => { if (panel.data.source && !isMockup(panel)) render(panel, panel.data.source); });
});

mermaid.registerLayoutLoaders(elkLayouts);
configureMermaid();
applyView();
post({ type: 'ready' });
