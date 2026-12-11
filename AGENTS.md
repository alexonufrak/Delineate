# Delineate: rules for working on this project

Delineate is a native SwiftUI shell (sidebar, top bar, settings, zoom control) around one web
canvas (`Web/src`, bundled into `Delineate/Resources/canvas`). The rules below are the ones that
are easy to break without noticing. Keep them current: when a rule changes, change it here in
the same commit.

## Motion

The bar is "someone clearly cared", not "it has animations".

1. **Things travel, they don't swap.** If an element is the same thing before and after (a
   diagram becoming its thumbnail, a neighbour making room), it moves and resizes from the old
   state to the new one. Fading one thing out and another in is only for things that really
   are different. The model example is tucking a diagram into the stack (`fly` in `main.js`):
   the frame shrinks and travels while the drawing inside scales with it, and the real
   thumbnail takes over only once the two match.
2. **Springs, not curves.** Movement and resizing use springs with a little overshoot. Use the
   shared ones and don't invent durations inline.
   - Native: `Motion.settle` (place and size), `Motion.snap` (click and hover response),
     `Motion.smooth` (quiet fades), all in `ContentView.swift`.
   - Canvas: `SPRING` and `BOUNCE` in `main.js`, sampled into CSS `linear()` so they match.
3. **Everything that makes room glides.** When something is added, removed, tucked or opened,
   measure the neighbours first (`measureLayout`) and glide them to their new places (`glide`).
   Nothing jumps.
4. **Arrivals grow from where they were asked for; departures are quick.** New inputs and
   diagrams use `arrive` (about 450ms, bouncy). Removals use `depart` (about 170ms, ease-in).
   Leaving is always faster than arriving.
5. **Every press is acknowledged.** Buttons give under the pointer (CSS `button:active`,
   `PressableStyle` in SwiftUI). A toggle that changes state confirms it (`pop`, or a symbol
   bounce).
6. **Interruptible.** Before starting a move, finish whatever is still in flight on the same
   element, so positions are measured at rest. Never queue animations.
7. **Working states are quiet; finishing is the moment.** A diagram being drawn shows the ring
   spinner and a sweep along its top edge. A project working in the background shimmers its
   own name in the sidebar (`WorkingText`); there is no icon or spinner there. When Claude
   finishes a first drawing or a prototype, the completion wave plays on that diagram's card
   and nowhere else: a front sweeps down the card, bending what it passes like a lens and
   splitting its colours (`CompletionWave.metal`, `CompletionWaveView`), and the card's edges
   glow behind it and fade (`.halo` in the canvas page). The lens is drawn by the app over a
   still picture of the canvas, so it is dropped the moment the canvas moves (`canvasMoved`);
   anything that outlasts a gesture, like the glow, must be an element of the card itself so
   it pans, zooms and drags with it. An effect belongs to the thing it is about, so it starts on that
   card, never from the middle of the canvas or across unrelated diagrams. It never plays for an
   ordinary redraw while typing, and never while something is still in progress.
8. **Motion is cheap or it goes.** Animate `transform`, `opacity`, `translate` and `scale`.
   Layout properties are animated only on the single flying copy during a tuck. Full-window effects
   run on the GPU as a shader, never as a CSS or SVG filter.
9. **Reduce Motion is honoured everywhere.** `still()` on the canvas and `Motion.reduced`
   natively. With it on, changes are instant or a plain fade.
10. **Stagger groups.** Several things moving for the same reason leave 60ms apart
    (`STAGGER_MS`), never all at once and never slower than that.

## Liquid Glass

- Native chrome uses the system material: the sidebar, toolbar items, the zoom control, the
  notice banner and the settings cards (`glassEffect`). Don't draw a background behind the
  toolbar; its items float over the canvas.
- The canvas fills the whole window, under the toolbar and the sidebar, so the glass always has
  real content beneath it. The page is told the sidebar's width (`insets`) and keeps its own
  contents clear of it. Anything that positions things on the canvas must use `LEFT_INSET` and
  `TOP_INSET`.
- A SwiftUI shader cannot reach inside the web view. Effects that distort the canvas run on a
  snapshot of it laid exactly on top, opaque only where the effect is (see the completion wave).
- A web page cannot use the system's glass, and nothing on the canvas may blur what is behind
  it (see "Keeping the canvas sharp"). The input card and the canvas controls take the edge of
  glass, a bright top edge and a dark rim, on a solid or tinted fill. Diagrams stay solid so
  their content is legible.

### Keeping the canvas sharp

WebKit draws a layer once, at 100%, and stretches that picture to its size on screen. The world
is scaled, so one layered element anywhere inside it makes WebKit layer the whole world, and
every card and diagram goes soft at any zoom but 100%. It is most visible on a non-Retina display.

- At rest nothing inside `#world` may be a layer: no `backdrop-filter`, no `will-change`, and no
  running animation or transition of `opacity`, `transform`, `translate`, `scale`, `rotate` or
  `filter`.
- Hover fades, button presses and anything that runs while a diagram is being drawn animate the
  registered properties in `canvas.css` (`--fade`, `--size`, `--turn`, `--slide`, `--drop`,
  `--sweep`) and feed them into `opacity`, `scale` and so on. That repaints without a layer.
- Short one-off motion (a diagram arriving, the stack opening, the completion halo) may use
  transform and opacity; the canvas is soft only while it plays.
- While the view moves, `#viewport.moving` makes the world a layer on purpose so a pan is
  cheap. `rest()` takes it off and puts the view on whole pixels.
- A mockup's own page can still force a layer (an animation or a scrolling region inside it).
  That softens the canvas while it lasts and cannot be prevented from outside the frame.
- `takeSnapshot` redraws the page and always looks sharp. Check sharpness with a capture of
  the real screen, and `window.Delineate.layerAudit()` for anything layered at rest.

### Controls on a card

Every control on a card follows the same rules (`canvas.css`, "Controls on a card"):

- A card's actions share one capsule (`.actions`); the type chip is a capsule of its own; the
  add and stack-all buttons are round and float beside the last diagram. Do not add a
  loose icon button to a card, put it in the capsule.
- Controls are always visible, quiet at rest and full once the card has the pointer, is
  selected, or holds keyboard focus. Nothing is hidden until hover.
- The target is larger than the mark, and keyboard focus draws a ring (`:focus-visible`).
- Each has a short label (`data-tip`, set with `tip()`) that appears after a moment's hover,
  and a full description in `aria-label`. Do not use `title`.
- An input that has floated away from its place is solid, so its text stays readable over
  whatever is drawn underneath.

## How the outline is read

- Not every line is a node. The drawing rules (`DiagramPrompt.swift`) let a line be background,
  keep indentation as the person's levels, and treat a line starting with `//` (and anything
  indented under it) as a direction about the drawing that is followed and never drawn. The
  editor shows those lines dimmed (`asides` in `editor.js`). Keep the two in step.
- The model sees the outline with numbered lines (`DiagramPrompt.numbered`) and answers with
  `lines`: which line each labelled thing came from. They are stored on the `Rendition` as
  `links` and sent to the canvas with every drawing.
- The canvas matches each link to the drawing by its label (`tagLines` in `main.js`), so it
  works for any Mermaid type. Pointing at a node lights its line; pointing at a line lights what
  was drawn from it. `outlineLines` in `editor.js` must count lines exactly as `outlineText`
  writes them, since that is what the numbers refer to.

## The outline editor

Every line in an input carries a `::before` marker; on a plain line it is a zero-width space.
WebKit does not draw the caret on an empty line that holds nothing but its line break, so a
line style must never remove the marker. The editor also turns the system's autocorrect and
autocapitalise off: they rewrite the first word of each line, and a correction that lands on
Return takes the caret off the new line. Spell checking stays on.

A snapshot of the web view never shows the caret, and the caret is only drawn while the window
is key. To check it, capture the screen with the test copy in front.

## Cursors

A cursor says what will happen: a pointing hand on anything that acts when clicked (every
`button`, a thumbnail in the stack, `pointerStyle(.link)` natively), an I-beam in the editor, an
open hand on what can be dragged (an input's header, a diagram), a closed hand while dragging or
panning, and the column-resize cursor on the sidebar's edge.

In the canvas, `canvas.css` decides the cursor and nothing else does. The page reports the
computed cursor under the mouse (`trackCursor`, and the shim inside a running prototype), and
the app shows it with `pointerStyle` (`CanvasPointer`), because SwiftUI owns the pointer over
the whole window. So a new canvas control only needs the right `cursor` in CSS; a new native
control needs its own `pointerStyle`. The scripted run audits both halves.

## Layout rules on the canvas

- An input and its diagrams move as one block. Don't add a way to detach them.
- Connectors run from the input to each diagram, never from one diagram to the next.
- The input follows the view only inside its own block, is never larger on screen than it is at
  100% zoom, and never covers its own stack (the stack travels with it).
- Mermaid must never lay anything out where it can be seen (`renderOffscreen`, and the
  `body > svg` rule in `canvas.css`).

- When an input changes size under the person's hands (its diagrams are stacked or opened, one
  or all), the canvas moves to take the whole input in (`frameBlock`): as large as fits, up to
  actual size, centred, on the same spring as the diagrams in flight. Loading a saved canvas
  never moves the view.

## Is Claude Code ready

- `Readiness` asks three things (found, recent enough, signed in). It is advice and never a
  gate: a draw is always attempted. Only a definite finding is a problem. An install that
  doesn't answer a question leaves it unknown, and unknown raises nothing.
- "Recent enough" is not a version number. It is whether `claude --help` lists every option
  `ClaudeRunner.arguments(for:)` passes; `requiredOptions` is read from that function. Adding
  an option to a draw raises the bar by itself. Don't hardcode a minimum version.
- One problem at a time, in the order a person would fix them. The setup card (`SetupCard`)
  shows it and Settings lists all three (`Readiness.lines`). The wording for both lives in
  `Readiness.swift`, so they agree.
- The card is for what the check can see; the banner is for what it can't. A draw that fails
  for want of Claude Code runs the check again and reopens the card, even one that was closed.
  Only when the check finds nothing wrong does the banner carry the CLI's own message. A
  drawing that arrives closes the card, since it proves the check wrong.
- The card is not modal and has no keyboard shortcuts: a default button would take Return
  from the editor underneath.
- The card is one thing that changes size (rule 1 of Motion): the old message fades first,
  the card shrinks in place, the new message fades in. Whoever shows the card animates the
  state, so its place in the window moves with its size.
- The check runs at launch, when the app comes back to the front with a problem outstanding,
  when the location in Settings changes, and on the failed draw above. `AppModel.probe` is
  replaceable: the unit tests and the scripted run stage answers through it, and
  `DELINEATE_READINESS` does the same to look at each state.

## Updates

- The app says a newer version exists and opens its page. It never downloads, installs or
  replaces anything. Builds are not notarized, so an updater that swapped the app in place
  would be the wrong thing to build until they are.
- `UpdateCheck` asks GitHub for the latest release of `UpdateCheck.repository` and compares
  version numbers part by part. Like the readiness check it is advice: an answer that can't be
  fetched or read (offline, a rate limit, a draft, a tag that isn't a version) says nothing
  and leaves the last good answer in place.
- The page that gets opened is built from the repository and a tag that has been checked to
  be only digits, dots and a "v". Never open an address taken from the answer.
- The model never asks by itself. The window asks when it opens and when the app comes back
  to the front (`ContentView`), and `checkForUpdate` keeps that to once a day, or once an hour
  after no answer. So a test that builds an `AppModel` stays off the network, and stages what
  GitHub says through `AppModel.releases`. `DELINEATE_UPDATE` does the same for a look at it.
- The sidebar note is for an update the person has not waved away (`updateNotice`); Settings
  always shows the finding (`update`). The note is a tinted patch, not glass, because the
  sidebar under it is already glass. Its arrow gives way before its words in a narrow sidebar.
- The request sends nothing about the person. Keep it that way: no identifiers, no counts,
  no cookies. The switch in Settings turns the unprompted check off; Check Now still works.

## Mockups

Prototype HTML is written by Claude and is untrusted. It runs in a sandboxed frame with a
content policy, cannot navigate, and cannot reach the app bridge (`CanvasBridge` accepts messages
from the main frame only). Keep all four.

## Licensing

- Delineate's own code is under FSL-1.1-MIT (`LICENSE.md`): free for any use except selling a
  competing product, and MIT two years after each version is published. It is
  source-available, not open source; don't describe it as open source anywhere.
- The project stays under one copyright so it can be relicensed or sold later. Don't copy in
  outside code, and don't merge an outside contribution without a signed agreement that
  allows relicensing.
- `THIRD-PARTY-NOTICES.txt` beside the bundle is written by `Web/notices.mjs` on every
  `npm run build`, from what esbuild actually bundled. Never edit it by hand. It ships inside
  the app, as does `LICENSE.md`.
- After adding or updating a web dependency, read the licence counts the build prints. MIT,
  ISC, BSD and Apache-2.0 are fine. Anything else (GPL, AGPL, a non-commercial or
  source-available licence) needs a decision before it is bundled. A package that offers a
  choice of licences gets an entry in `ELECTED` in `notices.mjs`.

## Releasing

- A version is released by pushing a tag. Set `MARKETING_VERSION` and raise
  `CURRENT_PROJECT_VERSION` in `project.yml`, run `xcodegen generate`, add a `## <version>`
  entry to `CHANGELOG.md`, commit and push, then `git tag v<version>` and push the tag.
  `.github/workflows/release.yml` tests, builds, zips and publishes it. The run stops if the
  tag is not `v` plus the app's version, or if the changelog has no entry for it.
- Write the changelog entry for the person using the app, not for whoever reads the code. It
  becomes the "What's new" at the top of the release page, and that page is where the update
  note in the app sends people.
- Running that workflow by hand (`gh workflow run release.yml`) does the same build and keeps
  the zip with the run without publishing. Use it to try a change to the workflow before tagging.
- The workflow pins the Xcode it builds with. Keep it in step with the Xcode the app is
  developed with, so a release is the same build that was tried by hand.
- The asset is always named `Delineate.zip`, because the README links to
  `releases/latest/download/Delineate.zip`. Don't put the version in the file name.
- Builds are ad-hoc signed and not notarized, so a downloaded copy needs "Open Anyway" once.
  The install steps people read on a release come from `.github/release-notes.md`, below the
  changelog entry; keep them and the README's Download section saying the same thing.

## Checking your work

- Building needs Xcode's Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`).
- `xcodebuild ... test` runs the unit tests.
- `DELINEATE_SCRIPT=<path>` runs the real app through its main paths with live Claude calls and
  writes pass/fail checks. Add a check for any behaviour you add. Launch test runs with
  `open -g` so they don't appear over someone's work, and always with `DELINEATE_DATA_DIR`.
- `DELINEATE_MOTION=tuck:300` (or `open:`, `wave:`) captures an animation part-way through;
  `wave:` also writes one rendered frame of the completion wave beside the snapshot.
  Look at a mid-flight frame before calling an animation done.
