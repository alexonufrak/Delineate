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

// Where a diagram's card is on screen, so the app can play its completion wave on exactly that card.
function frameOfCard(panel) {
  const rect = panel.diagram.getBoundingClientRect();
  const corner = (parseFloat(getComputedStyle(panel.diagram).borderTopLeftRadius) || 16) * view.k;
  return { frame: { x: rect.left, y: rect.top, width: rect.width, height: rect.height, corner } };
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
  tagLines(panel);
  fitThumb(panel);
  if (autoFraming) fit({ animate: false });
}

// ---------------------------------------------------------------- lines and nodes
//
// With each drawing the model says which line of the outline every labelled thing came from.
// Pointing at a node lights its line in the input, and pointing at a line lights what was drawn
// from it, so a wrong reading can be traced to the line that caused it.

const labelKey = (text) => String(text).replace(/<br\s*\/?>/gi, '').replace(/[\s"'`*_]/g, '').toLowerCase();

// Marks each labelled thing in a panel's drawing with the outline lines it came from.
function tagLines(panel) {
  const lines = new Map();
  (panel.data.links || []).forEach(({ line, label }) => {
    const key = labelKey(label);
    if (key) lines.set(key, [...(lines.get(key) || []), line]);
  });
  if (!lines.size) return;
  panel.stage.querySelectorAll('svg text, svg foreignObject').forEach((label) => {
    const from = lines.get(labelKey(label.textContent));
    if (!from) return;
    const thing = label.closest('g.node, g.cluster') || label.closest('g');
    if (!thing) return;
    const all = new Set([...(thing.dataset.lines || '').split(' ').filter(Boolean), ...from.map(String)]);
    thing.dataset.lines = [...all].join(' ');
  });
}

// Lights everything a block's diagrams drew from one outline line (or nothing, for null).
function lightThings(block, line) {
  block.panels.forEach((panel) => {
    panel.stage.querySelectorAll('[data-lines]').forEach((thing) => {
      thing.classList.toggle('lit', line != null && thing.dataset.lines.split(' ').includes(String(line)));
    });
  });
}

function linkLines(block) {
  const mount = block.el.querySelector('.editor-mount');
  let over = null;
  mount.addEventListener('pointermove', (event) => {
    const line = block.editor.lineAt(event.target);
    if (line === over) return;
    over = line;
    lightThings(block, line);
  });
  mount.addEventListener('pointerleave', () => { over = null; lightThings(block, null); });
}

function linkThings(panel) {
  panel.stage.addEventListener('pointerover', (event) => {
    const thing = event.target.closest?.('[data-lines]');
    panel.block.editor.light(thing ? thing.dataset.lines.split(' ').map(Number) : []);
    lightThings(panel.block, null);
    if (thing) thing.classList.add('lit');
  });
  panel.stage.addEventListener('pointerleave', () => {
    panel.block.editor.light([]);
    lightThings(panel.block, null);
  });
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
    + '},80)});'
    // The pointer a prototype wants, so the app can show it while the mouse is inside the frame.
    + 'var c="";function cur(e){var el=e.target;if(!el||el.nodeType!==1)return;var k=getComputedStyle(el).cursor;'
    + 'if(k==="auto"){k=el.closest("a[href],button,select,summary,label,[role=button],[role=tab],[role=link],[onclick],input[type=button],input[type=submit],input[type=reset],input[type=checkbox],input[type=radio],input[type=range]")?"pointer":(el.closest("input,textarea,[contenteditable]")?"text":"default")}'
    + 'if(k!==c){c=k;parent.postMessage({delineate:t,cursor:k},"*")}}'
    + 'addEventListener("mousemove",cur,true);addEventListener("mouseup",cur,true);'
    + 'document.addEventListener("mouseleave",function(){c=""});'
    + '})();</' + 'script>';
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
  if (typeof event.data?.cursor === 'string') {
    // Only a prototype that is switched on has the mouse; anything else is ignored.
    const live = [...document.querySelectorAll('.mock.live iframe')].some((frame) => frame.contentWindow === event.source);
    if (live) showCursor(event.data.cursor);
    return;
  }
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
// Two arrows meeting in the middle: shrink this diagram into the stack.
const TUCK = '<svg width="12" height="12" viewBox="0 0 12 12" fill="none"><path d="M1.6 1.6l3.1 3.1M4.9 2.2v2.7H2.2M10.4 10.4L7.3 7.3M7.1 9.8V7.1h2.7" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/></svg>';
const UNTUCK = '<svg width="12" height="12" viewBox="0 0 12 12" fill="none"><rect x="2.25" y="2.25" width="7.5" height="7.5" rx="2" stroke="currentColor" stroke-width="1.5"/></svg>';
const STACK = '<svg width="13" height="13" viewBox="0 0 13 13" fill="none"><path d="M6.5 1.6l5 2.6-5 2.6-5-2.6 5-2.6z" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"/><path d="M1.8 6.6l4.7 2.4 4.7-2.4M1.8 8.9l4.7 2.4 4.7-2.4" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></svg>';
const SPREAD = '<svg width="13" height="13" viewBox="0 0 13 13" fill="none"><rect x="1.4" y="2.4" width="4.2" height="8.2" rx="1.3" stroke="currentColor" stroke-width="1.4"/><rect x="7.4" y="2.4" width="4.2" height="8.2" rx="1.3" stroke="currentColor" stroke-width="1.4"/></svg>';
const PLUS = '<svg width="12" height="12" viewBox="0 0 12 12" fill="none"><path d="M6 1.5v9M1.5 6h9" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>';

// A control's short label, shown beside it after a moment's hover, and its full description
// for VoiceOver.
function tip(button, short, full = short) {
  button.dataset.tip = short;
  button.setAttribute('aria-label', full);
}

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
          <div class="actions">
            <button class="send-home" data-tip="Back to its place" aria-label="Send the input back to its place">${HOME}</button>
            <button class="more" data-tip="More" aria-label="More">${ELLIPSIS}</button>
          </div>
        </div>
        <div class="editor-mount"></div>
      </div>
    </div>
    <div class="stack"></div>
    <div class="panels"></div>
    <div class="tools">
      <button class="add-panel" data-tip="Add a diagram" aria-label="Add another diagram from this text">${PLUS}</button>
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
  linkLines(block);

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
        <button class="kind" aria-label="Diagram type"><span class="kind-label"></span>${CHEVRON}</button>
        <span class="pill-title"></span>
        <span class="status"></span>
        <span class="stale-note">Notes changed</span>
        <div class="actions">
          <button class="lock"></button>
          <button class="tuck" data-tip="Stack" aria-label="Tuck into the stack">${TUCK}</button>
          <button class="more" data-tip="More" aria-label="More">${ELLIPSIS}</button>
        </div>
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
  linkThings(panel);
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
  tip(panel.tuck, collapsed ? 'Open' : 'Stack', collapsed ? 'Open this diagram' : 'Tuck into the stack');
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

// ---------------------------------------------------------------- motion

// The rules these follow are written down in AGENTS.md ("Motion"). In short: things move from
// where they were to where they are going instead of fading out and in, they move on springs,
// and anything that can be interrupted settles first.
const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
const still = () => reduceMotion.matches;

// A damped spring sampled into a CSS `linear()` easing, so web animations move like SwiftUI's.
function spring(damping, stiffness = 10.5) {
  const damped = stiffness * Math.sqrt(1 - damping * damping);
  const points = [];
  for (let step = 0; step <= 48; step += 1) {
    const t = step / 48;
    const value = 1 - Math.exp(-damping * stiffness * t)
      * (Math.cos(damped * t) + ((damping * stiffness) / damped) * Math.sin(damped * t));
    points.push(step === 48 ? 1 : Number(value.toFixed(4)));
  }
  return `linear(${points.join(', ')})`;
}
const SPRING = spring(0.78); // settles with a hint of overshoot: moving and resizing
const BOUNCE = spring(0.55); // livelier: small things arriving
const MORPH_MS = 620;
const STAGGER_MS = 60;

const play = (el, frames, options) => el.animate(frames, { duration: MORPH_MS, easing: SPRING, fill: 'backwards', ...options });

// A small thing arriving: it grows into place with a bounce.
function arrive(el, { from = 'scale(0.9)', duration = 460, delay = 0 } = {}) {
  if (still()) return;
  play(el, [{ opacity: 0, transform: from }, { opacity: 1, offset: 0.4 }, { opacity: 1, transform: 'none' }], { duration, delay, easing: BOUNCE });
}

// A small thing leaving: it shrinks away quickly, then `done` removes it.
function depart(el, done) {
  if (still()) { done(); return; }
  el.style.pointerEvents = 'none';
  el.animate([{ opacity: 1, transform: 'none' }, { opacity: 0, transform: 'scale(0.92)' }], { duration: 170, easing: 'cubic-bezier(0.4, 0, 1, 1)', fill: 'forwards' })
    .finished.then(done, done);
}

// A quick pop that confirms a click landed.
function pop(el) {
  if (still()) return;
  el.animate([{ scale: 1 }, { scale: 1.28 }, { scale: 1 }], { duration: 320, easing: BOUNCE });
}

// Where everything in a block is, so whatever moves can glide from its old place to its new one.
function measureLayout(block) {
  const rects = new Map();
  block.panels.forEach((panel) => rects.set(panel.diagram, panel.diagram.getBoundingClientRect()));
  const tools = block.el.querySelector('.tools');
  rects.set(tools, tools.getBoundingClientRect());
  return rects;
}

function glide(block, before, skip = []) {
  if (still()) return;
  before.forEach((first, el) => {
    if (!el.isConnected || skip.includes(el)) return;
    const last = el.getBoundingClientRect();
    const dx = (first.left - last.left) / view.k;
    const dy = (first.top - last.top) / view.k;
    if (Math.abs(dx) > 0.5 || Math.abs(dy) > 0.5) play(el, [{ translate: `${dx}px ${dy}px` }, { translate: '0px 0px' }]);
  });
  play(block.rail, [{ opacity: 0 }, { opacity: 0, offset: 0.5 }, { opacity: 1 }], { easing: 'linear' });
}

// ---------------------------------------------------------------- tucking and opening, in motion

// Tucking a diagram is one continuous move, not a swap. The diagram's own frame shrinks and
// travels to its place in the stack while the drawing inside scales down with it, so what
// lands is exactly the thumbnail. Opening one plays the same move in reverse. Nothing fades
// out and back in: the moving copy is replaced by the real thing only once they match.
function changeCollapsed(block, candidates, collapsed, options = {}) {
  const changing = candidates.filter((panel) => Boolean(panel.data.collapsed) !== collapsed);
  if (!changing.length) return;
  morphCollapsed(block, changing, collapsed, options);
  // The input just changed size, so the canvas moves to take all of it in, in step with the
  // diagrams as they fly. Loading a saved canvas (report off) leaves the view where it was.
  if (options.report !== false && block.el.isConnected) frameBlock(block);
}

function morphCollapsed(block, changing, collapsed, { report = true } = {}) {
  const moving = !still() && block.el.isConnected;

  let before = null;
  const flights = new Map();
  if (moving) {
    // Settle anything still in flight, so positions are measured at rest and untilted.
    block.el.getAnimations({ subtree: true }).forEach((animation) => animation.finish());
    block.el.querySelectorAll('.ghost').forEach((ghost) => ghost.remove());
    block.el.classList.add('measuring');
    before = measureLayout(block);
    changing.forEach((panel) => flights.set(panel, { from: shapeOf(panel), art: copyOfArt(panel) }));
  }

  changing.forEach((panel) => {
    panel.data.collapsed = collapsed;
    seat(panel);
    if (report) post({ type: 'collapsed', id: block.data.id, panel: panel.data.id, collapsed });
  });
  paintTitle(block);
  drawRail(block);

  if (!moving) return;
  changing.forEach((panel) => { flights.get(panel).to = shapeOf(panel); });
  glide(block, before, changing.map((panel) => panel.diagram));
  block.el.classList.remove('measuring');
  changing.forEach((panel, index) => fly(block, panel, flights.get(panel), collapsed, index * STAGGER_MS));
}

// The frame of a diagram and of the drawing inside it, as they are on screen right now.
function shapeOf(panel) {
  const art = panel.stage.querySelector('.art');
  return {
    box: panel.diagram.getBoundingClientRect(),
    art: art ? art.getBoundingClientRect() : null,
    natural: art ? art.offsetWidth : 0,
    radius: parseFloat(getComputedStyle(panel.diagram).borderTopLeftRadius) || 16,
  };
}

function copyOfArt(panel) {
  const art = panel.stage.querySelector('.art');
  if (!art) return null;
  const copy = art.cloneNode(true);
  // A cloned frame would load the prototype a second time. A blank sheet stands in for it.
  copy.querySelectorAll('iframe').forEach((frame) => frame.replaceWith(Object.assign(document.createElement('div'), { className: 'ghost-sheet' })));
  copy.querySelectorAll('.mock-veil').forEach((veil) => veil.remove());
  copy.classList.remove('fresh');
  Object.assign(copy.style, { position: 'absolute', left: '0', top: '0', transform: '', transformOrigin: '0 0' });
  return copy;
}

function fly(block, panel, { from, to, art }, collapsed, delay) {
  const k = view.k;
  const origin = block.el.getBoundingClientRect();
  const local = (rect) => ({
    left: `${(rect.left - origin.left) / k}px`, top: `${(rect.top - origin.top) / k}px`,
    width: `${rect.width / k}px`, height: `${rect.height / k}px`,
  });

  const ghost = document.createElement('div');
  ghost.className = 'ghost';
  const label = document.createElement('div');
  label.className = 'ghost-label';
  label.textContent = panel.pillTitle.textContent;
  ghost.append(label);
  if (art) ghost.append(art);
  block.el.appendChild(ghost);

  const timing = { delay, fill: 'both' };
  const done = play(ghost, [
    { ...local(from.box), borderRadius: `${from.radius}px` },
    { ...local(to.box), borderRadius: `${to.radius}px` },
  ], timing);

  if (art && from.art && to.art && from.natural) {
    const place = (shape) => {
      const scale = shape.art.width / k / shape.natural;
      return `translate(${(shape.art.left - shape.box.left) / k}px, ${(shape.art.top - shape.box.top) / k}px) scale(${scale})`;
    };
    play(art, [{ transform: place(from) }, { transform: place(to) }], timing);
  }
  // The thumbnail's title strip is only there at the small end of the move.
  play(label, collapsed
    ? [{ opacity: 0 }, { opacity: 0, offset: 0.45 }, { opacity: 1 }]
    : [{ opacity: 1 }, { opacity: 0, offset: 0.3 }, { opacity: 0 }], { ...timing, easing: 'linear' });

  // The real diagram waits, invisible, in its new place until the moving copy has become it.
  const wait = panel.diagram.animate([{ opacity: 0 }, { opacity: 0 }], { duration: MORPH_MS + delay, fill: 'none' });
  const land = () => { wait.cancel(); ghost.remove(); };
  done.finished.then(land, land);
}

// ---------------------------------------------------------------- connectors

// Every diagram hangs off the input, never off the diagram before it: the first sits straight
// across from the card, and the rest branch from a line that runs over the top of the row.
const RAIL_Y = 22;
const CARD_WIDTH = 340;

function paintTools(block) {
  const anyOpen = block.panels.some((panel) => !panel.data.collapsed);
  block.stackAll.innerHTML = anyOpen ? STACK : SPREAD;
  tip(block.stackAll, anyOpen ? 'Stack all' : 'Open all', anyOpen ? 'Stack all diagrams' : 'Open all diagrams');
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
  const stacked = block.stack.children.length > 0;
  block.size = {
    width: block.el.offsetWidth, height: block.el.offsetHeight,
    cardWidth: block.home.offsetWidth, cardHeight: block.card.offsetHeight,
    // The stack of tucked diagrams travels with the input, so the input never covers it.
    stackLeft: stacked ? block.stack.offsetLeft - block.home.offsetLeft : 0,
    stackWidth: stacked ? block.stack.offsetWidth : 0,
  };
}

function updateFollow(block, { animate = false } = {}) {
  if (!block.size) return;
  const { width, height, cardWidth, cardHeight, stackLeft, stackWidth } = block.size;
  const unit = stackWidth ? stackLeft + stackWidth : cardWidth; // input plus its stack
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
  let x = clamp(wantX, width - 44 - unit * scale);
  let y = clamp(wantY, height - tall);
  if (x === 0 && y === 0) block.follow = true; // home is in view again
  if (!block.follow) { x = 0; y = 0; }
  const away = x > 0 || y > 0;
  if (!away) scale = 1;
  if (x === block.shift.x && y === block.shift.y && scale === block.shift.scale && !animate) return;
  block.shift = { x, y, scale };
  const transition = animate ? 'transform 0.32s cubic-bezier(0.2, 0.8, 0.2, 1)' : '';
  block.card.style.transition = transition;
  block.card.style.transform = away ? `translate(${x}px, ${y}px) scale(${scale})` : '';
  block.card.style.maxHeight = away ? `${room}px` : '';
  // The stack keeps its place beside the card: same move, scaled about the card's corner.
  block.stack.style.transition = transition;
  block.stack.style.transform = away ? `translate(${x + stackLeft * (scale - 1)}px, ${y}px) scale(${scale})` : '';
  block.stack.classList.toggle('away', away);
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
  panel.el.classList.toggle('mockup', isMockup(panel));
  const drawn = kind === 'auto' && panel.data.source ? drawnName(panel.data.source) : null;
  const label = kind !== 'auto' ? (KIND_NAMES[kind] || kind) : (drawn ? `Auto · ${drawn}` : 'Auto');
  if (panel.kindLabel.textContent === label) return;
  const first = !panel.kindLabel.textContent;
  panel.kindLabel.textContent = label;
  // A new name rolls in from below.
  if (!first && !still()) play(panel.kindLabel, [{ opacity: 0, translate: '0 5px' }, { opacity: 1, translate: '0 0' }], { duration: 300 });
}

// A locked diagram stays as it is while the text changes. If the text has moved on since, it
// says so, and unlocking brings it up to date.
function paintLock(panel) {
  const locked = Boolean(panel.data.locked);
  panel.el.classList.toggle('locked', locked);
  panel.el.classList.toggle('stale', locked && Boolean(panel.data.stale));
  if (panel.lock.dataset.locked !== undefined && panel.lock.dataset.locked !== String(locked)) pop(panel.lock);
  panel.lock.dataset.locked = String(locked);
  panel.lock.innerHTML = locked ? LOCK : UNLOCK;
  tip(panel.lock, locked ? 'Unlock' : 'Lock', locked
    ? 'Locked: this diagram ignores changes to the text. Click to unlock.'
    : 'Lock this diagram so changes to the text leave it alone');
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
    canvasMoved();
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

// ---------------------------------------------------------------- pointer

// The page says which pointer belongs under the mouse and the app shows it. The styles in
// canvas.css stay the single source of truth for which element gets which pointer; this only
// carries the answer across, because the app's own pointer handling sits over the web view.
const CURSORS = new Set(['default', 'pointer', 'text', 'grab', 'grabbing', 'col-resize', 'row-resize', 'zoom-in', 'zoom-out', 'not-allowed']);
let shownCursor = 'default';

function showCursor(name) {
  const cursor = CURSORS.has(name) ? name : 'default';
  if (cursor === shownCursor) return;
  shownCursor = cursor;
  post({ type: 'cursor', cursor });
}

function trackCursor(event) {
  const el = event.target instanceof Element ? event.target : null;
  // Inside a running prototype the frame reports for itself.
  if (!el || el.tagName === 'IFRAME') return;
  showCursor(getComputedStyle(el).cursor);
}

window.addEventListener('pointermove', trackCursor, { capture: true, passive: true });
// A press or release changes what is under the mouse (a grab becomes a grip) once its own
// handlers have run.
for (const type of ['pointerdown', 'pointerup']) {
  window.addEventListener(type, (event) => requestAnimationFrame(() => trackCursor(event)), { capture: true, passive: true });
}

// ---------------------------------------------------------------- pan and zoom

let viewTimer = null;

// The completion wave's lens is drawn by the app over a still picture of the canvas, so it is
// only right while the canvas holds still. `lensUntil` is when the current lens ends, and
// `glidingUntil` is when an animated move of the view will have settled.
let lensUntil = 0;
let glidingUntil = 0;

// Anything that moves a card on screen calls this, so the app drops the lens at once. The
// card's own halo is part of the card and simply moves with it.
function canvasMoved() {
  if (performance.now() >= lensUntil) return;
  lensUntil = 0;
  post({ type: 'waveMoved' });
}

// Lights the halo on a finished diagram's card, and tells the app where that card is so it
// can sweep the lens over it. No frame is given while the view is still gliding.
function beginWave(panel) {
  const old = panel.diagram.querySelector(':scope > .halo');
  if (old) old.remove();
  const halo = document.createElement('span');
  halo.className = 'halo';
  halo.addEventListener('animationend', () => halo.remove());
  panel.diagram.append(halo);
  if (performance.now() < glidingUntil || panel.data.collapsed) return null;
  lensUntil = performance.now() + 1400;
  return frameOfCard(panel).frame;
}

function applyView({ animate = false, ms = 320 } = {}) {
  canvasMoved();
  if (animate) glidingUntil = performance.now() + ms + 40;
  // A long move (framing an input as its diagrams fly) rides the same spring they do.
  const curve = ms > 400 ? SPRING : 'cubic-bezier(0.2, 0.8, 0.2, 1)';
  world.style.transition = animate ? `transform ${ms}ms ${curve}` : '';
  // The dot grid travels with the canvas instead of jumping to where it will end up.
  viewport.style.transition = animate ? `background-size ${ms}ms ${curve}, background-position ${ms}ms ${curve}` : '';
  world.style.transform = `translate(${view.x}px, ${view.y}px) scale(${view.k})`;
  const step = 24 * view.k * (view.k < 0.5 ? 2 : 1);
  viewport.style.backgroundSize = `${step}px ${step}px`;
  viewport.style.backgroundPosition = `${view.x}px ${view.y}px`;
  // On an animated zoom the following inputs ease along with the canvas instead of snapping.
  blocks.forEach((block) => updateFollow(block, { animate }));
  // Moving, the world is a layer the compositor can slide. See "Keeping the canvas sharp" in canvas.css.
  viewport.classList.add('moving');
  clearTimeout(viewTimer);
  const framed = autoFraming;
  viewTimer = setTimeout(() => {
    rest();
    post({ type: 'view', x: view.x - LEFT_INSET, y: view.y, k: view.k, auto: framed });
  }, animate ? ms + 80 : 140);
}

// The canvas has stopped. It goes back to being painted straight to the screen, on whole
// pixels, so text and hairlines are as sharp as the display allows at this zoom.
function rest() {
  const snap = (value) => Math.round(value * devicePixelRatio) / devicePixelRatio;
  view.x = snap(view.x);
  view.y = snap(view.y);
  world.style.transition = '';
  viewport.style.transition = '';
  world.style.transform = `translate(${view.x}px, ${view.y}px) scale(${view.k})`;
  viewport.style.backgroundPosition = `${view.x}px ${view.y}px`;
  viewport.classList.remove('moving');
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

// Moves the canvas so one input and everything drawn from it is in view: as large as fits,
// up to actual size, and centred. Used when an input changes size under the person's hands.
function frameBlock(block) {
  const width = block.el.offsetWidth;
  const height = block.el.offsetHeight;
  if (!width || !height) return;
  const pad = 48;
  const roomX = window.innerWidth - LEFT_INSET - pad * 2;
  const roomY = window.innerHeight - TOP_INSET - pad * 2;
  const k = Math.min(1, Math.max(MIN_ZOOM, Math.min(roomX / width, roomY / height)));
  autoFraming = false;
  view.k = k;
  view.x = LEFT_INSET + pad + Math.max(0, (roomX - width * k) / 2) - block.data.x * k;
  view.y = TOP_INSET + pad + Math.max(0, (roomY - height * k) / 2) - block.data.y * k;
  applyView({ animate: !still(), ms: MORPH_MS });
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

// A ring spreading from where the canvas was asked for something.
function ripple(x, y) {
  if (still()) return;
  const ring = document.createElement('div');
  ring.className = 'ripple';
  ring.style.left = `${x}px`;
  ring.style.top = `${y}px`;
  world.appendChild(ring);
  ring.animate([
    { opacity: 0.55, transform: 'translate(-50%, -50%) scale(0.2)' },
    { opacity: 0, transform: 'translate(-50%, -50%) scale(1)' },
  ], { duration: 620, easing: 'cubic-bezier(0.2, 0.7, 0.2, 1)' }).finished.then(() => ring.remove(), () => ring.remove());
}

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
    // A new input grows out of the spot it was asked for.
    arrive(block.el, { from: 'scale(0.86)' });
    ripple(data.x, data.y);
    if (focus) {
      select(data.id);
      reveal(block);
      block.editor.focus();
    }
  },
  removeBlock({ id }) {
    const block = blocks.get(id);
    if (block) depart(block.el, () => removeBlock(id));
  },
  addPanel({ id, panel: data }) {
    const block = blocks.get(id);
    if (!block) return;
    const before = block.el.isConnected ? measureLayout(block) : null;
    const panel = addPanel(block, data);
    drawRail(block);
    if (before) glide(block, before);
    arrive(panel.diagram, { from: 'translateX(-28px) scale(0.94)' });
  },
  removePanel({ panel: id }) {
    const panel = panels.get(id);
    if (!panel) return;
    depart(panel.diagram, () => {
      const { block } = panel;
      const before = measureLayout(block);
      removePanel(id);
      glide(block, before);
    });
  },
  // `preview` is a partial drawing still streaming in; it is shown but not kept.
  setDiagram({ panel: id, source, title, links, preview }) {
    const panel = panels.get(id);
    if (!panel) return;
    if (!preview) {
      panel.data.source = source;
      panel.data.links = links || [];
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
  setKind({ panel: id, kind, source, title, links }) {
    const panel = panels.get(id);
    if (!panel) return;
    Object.assign(panel.data, { kind, source: source || '', title: title || '', links: links || [] });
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
  // Starts the completion wave on a panel: lights its halo and returns its frame for the lens.
  beginWave(id) {
    const panel = panels.get(id);
    return panel ? beginWave(panel) : null;
  },
  // Whether the canvas has held still since the lens was asked for.
  waveHolds() { return performance.now() < lensUntil; },
  // Test hook: put the caret at the end of an input, press Return as the keyboard does, and
  // report where the caret ended up and whether that spot can be seen.
  async pressReturn(id, times = 1) {
    const block = blocks.get(id);
    if (!block) return null;
    const pm = block.editor.view;
    pm.focus();
    const end = pm.state.doc.content.size - 1;
    pm.dispatch(pm.state.tr.setSelection(pm.state.selection.constructor.near(pm.state.doc.resolve(end))));
    const before = pm.state.doc.childCount;
    for (let i = 0; i < times; i += 1) {
      pm.dom.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', bubbles: true, cancelable: true }));
      await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
    }
    const selection = window.getSelection();
    const anchor = selection.anchorNode;
    const lineEl = anchor?.nodeType === 1 ? anchor.closest('.line') : anchor?.parentElement?.closest('.line');
    const rect = (el) => { const r = el.getBoundingClientRect(); return [r.left, r.top, r.width, r.height].map(Math.round); };
    const caret = pm.coordsAtPos(pm.state.selection.head);
    const clip = block.card.getBoundingClientRect();
    return {
      before, after: pm.state.doc.childCount,
      focused: document.activeElement === pm.dom,
      head: pm.state.selection.head, size: pm.state.doc.content.size,
      anchor: anchor ? `${anchor.nodeName}@${selection.anchorOffset}` : null,
      anchorInLastLine: lineEl === pm.dom.lastElementChild,
      lineHTML: lineEl?.outerHTML ?? null,
      line: lineEl ? rect(lineEl) : null,
      caret: [caret.left, caret.top, caret.bottom].map(Math.round),
      card: rect(block.card), mount: rect(block.card.querySelector('.editor-mount')),
      scroll: [block.card.querySelector('.editor-mount').scrollTop, block.card.querySelector('.editor-mount').scrollHeight, block.card.querySelector('.editor-mount').clientHeight],
      away: block.home.classList.contains('away'),
      // Lines with nothing in front of them: WebKit draws no caret on those when they are empty.
      bare: Array.from(pm.dom.children).filter((el) => ['none', 'normal', '""'].includes(getComputedStyle(el, '::before').content)).length,
      autocorrect: pm.dom.getAttribute('autocorrect'),
      seen: caret.top >= clip.top - 1 && caret.bottom <= clip.bottom + 1 && caret.bottom <= window.innerHeight && caret.top >= TOP_INSET,
      zoom: view.k,
    };
  },
  // Test hook: every control in the canvas with the pointer its style gives it.
  cursorAudit() {
    const want = { button: 'pointer', '.editor': 'text', '.card-head': 'grab', '.panel:not(.collapsed) .diagram': 'grab', '.panel.collapsed .diagram': 'pointer', '.mock:not(.live) .mock-veil': 'pointer' };
    const wrong = [];
    let seen = 0;
    for (const [selector, cursor] of Object.entries(want)) {
      for (const el of document.querySelectorAll(selector)) {
        seen += 1;
        const got = getComputedStyle(el).cursor;
        if (got !== cursor) wrong.push(`${selector} ${el.className}: ${got}`);
      }
    }
    return { seen, wrong };
  },
  // Test hook: move the mouse onto the first element matching a selector.
  hover(selector) {
    const el = document.querySelector(selector);
    if (!el) return false;
    el.dispatchEvent(new PointerEvent('pointermove', { bubbles: true }));
    return true;
  },
  // Test hook: everything inside the world that WebKit would give a layer of its own right now.
  // At rest the list must be empty, or the whole canvas is drawn at 100% and stretched (see
  // "Keeping the canvas sharp" in canvas.css).
  layerAudit() {
    const name = (el, pseudo) => `${el.tagName.toLowerCase()}.${String(el.className.baseVal ?? el.className).trim().replace(/\s+/g, '.')}${pseudo || ''}`;
    const layered = [];
    if (viewport.classList.contains('moving')) layered.push('the canvas is still moving');
    for (const el of [world, ...world.querySelectorAll('*')]) {
      for (const pseudo of [null, '::before', '::after']) {
        const style = getComputedStyle(el, pseudo);
        if (pseudo && ['none', 'normal'].includes(style.content)) continue;
        const backdrop = style.backdropFilter || style.webkitBackdropFilter;
        if (backdrop && backdrop !== 'none') layered.push(`${name(el, pseudo)}: backdrop-filter`);
        if (style.willChange !== 'auto') layered.push(`${name(el, pseudo)}: will-change ${style.willChange}`);
      }
    }
    const fast = ['opacity', 'transform', 'translate', 'scale', 'rotate', 'filter', 'backdropFilter'];
    for (const animation of document.getAnimations()) {
      const target = animation.effect?.target;
      if (!target || !world.contains(target) || animation.playState !== 'running') continue;
      const moved = fast.filter((property) => animation.effect.getKeyframes().some((frame) => property in frame));
      if (moved.length) layered.push(`${name(target, animation.effect.pseudoElement)}: animating ${moved.join(', ')}`);
    }
    return layered;
  },
  // Test hook: the card frame the completion wave would use for a panel.
  cardFrame(id) {
    const panel = panels.get(id);
    return panel ? frameOfCard(panel).frame : null;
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
      leftInset: LEFT_INSET,
      zoom: Math.round(view.k * 100) / 100,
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

// The lens is a still picture laid over the canvas, so typing under it would not show. A key
// press drops it, the way a move does.
document.addEventListener('keydown', canvasMoved, true);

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
