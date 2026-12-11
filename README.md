# Delineate

A Mac app that turns what you write into diagrams, live. Type an outline of steps and paths (or loose prose, a schedule, a list of entities) into an input on the canvas, pause, and a diagram draws itself beside the text. Keep writing and it redraws.

- The sidebar lists projects. Each project is one canvas.
- A canvas holds any number of inputs. Double-click empty space, or press ⇧⌘N, to add one.
- Each input can feed several diagrams. Press + beside a diagram to add another view of the same text, for example a flowchart next to a sequence diagram.
- The type menu sits on each diagram: Auto lets Claude choose, or pick Flowchart, Sequence, State, Entity Relationship, Class, Mind Map, Timeline, Gantt, Journey, or Quadrant. Every type drawn is kept, so switching back to one is instant and only a type that is missing or out of date for the current text is sent to Claude.
- The ⋯ menu on a diagram redraws, copies it as an image or as Mermaid source, exports PNG or SVG, and removes it.
- Scroll to pan, pinch or ⌘-scroll to zoom, drag an input by its header or any of its diagrams to move it.

## Download

**[Download Delineate.zip](https://github.com/alexonufrak/Delineate/releases/latest/download/Delineate.zip)** for the newest version. Earlier ones are on the [releases page](https://github.com/alexonufrak/Delineate/releases).

You need macOS 26 or later and [Claude Code](https://code.claude.com/docs/en/setup), installed and signed in. Delineate checks for it at launch and tells you what to fix if something is missing.

1. Unzip the download and move Delineate to your Applications folder.
2. Open it. macOS stops it the first time, because this build is not notarized by Apple. Close the warning.
3. Open System Settings, go to Privacy & Security, scroll down and click **Open Anyway**, then confirm with **Open**.

If you would rather use Terminal, this replaces steps 2 and 3: `xattr -dr com.apple.quarantine /Applications/Delineate.app`.

Delineate tells you when a newer version is out: a note appears at the bottom of the sidebar, and clicking it opens that version's download page. To update, download it and replace the app in Applications. Your projects are kept. macOS asks for step 3 again after each download.

## Working with several diagrams

- **Connectors fan out from the input.** The first diagram sits straight across from the input and every other one hangs from a line that runs over the top of the row, so no diagram reads as the source of the next.
- **The input follows you inside its own block.** A row of diagrams can be much wider than the window. While any of that block is on screen, the input card rides along the leading edge of the view, the way a sticky header does, and it stops at the block's far edge so it never follows you to another input. The arrow in its header sends it back to its place until that place is in view again. A faint outline marks where it lives.
- **Diagrams tuck into a stack.** The – button on a diagram shrinks it to a live thumbnail in a pile beside the input. The pile overlaps like a deck and fans out under the pointer; click a thumbnail to open it again. "Stack Diagrams" and "Open All Diagrams" in the input's ⋯ menu do the whole row at once. The choice is saved with the project.
- The input and all its diagrams still move as one: drag the input's header or any diagram.

## Settings, sidebar and motion

- **Settings** open inside the main window, over the blurred canvas: the gear at the bottom of the sidebar, or ⌘,. Model, effort, how long to wait before redrawing, light or dark, whether Claude Code is ready (found, recent enough, signed in), with a field for its location if it lives somewhere unusual, and whether a newer version of Delineate is out. Done, Escape or picking a project closes them.
- **Sidebar.** Drag its edge to resize; the edge lights up under the pointer. A project that is being drawn shimmers its name.
- **Completion wave.** When Claude finishes a first drawing or a prototype, a wave of colour sweeps down that diagram's card, bending and colour-splitting what it passes, and its edges glow for a moment. It can be turned off in Settings.
- **Motion and glass** follow the rules in `AGENTS.md`.

## Mockups

The type menu on a diagram ends with **Mockup**, which has three levels: Wireframe, Lo-fi and Hi-fi. A mockup is an interactive HTML prototype Claude writes from the same text, shown in a phone, tablet or desktop frame that Claude picks to suit the notes.

- A prototype is a still picture until you click it, so panning and zooming the canvas keep working over it. Click it to use it, and click anywhere else to let go.
- Each level is cached like any other type, so switching between levels already built for the current text costs nothing.
- The ⋯ menu restarts the prototype, opens it in your browser, copies the HTML, or exports it as a file.
- Auto only ever picks a Mermaid diagram. A mockup is always an explicit choice.
- A hi-fi prototype takes roughly 40 seconds to build; it appears whole rather than streaming in.

The prototype runs in a sandboxed frame (`showMockup` in `main.js`): scripts only, an opaque origin, a content policy that allows nothing outside the document, no navigation (`CanvasBridge`), and no access to the app bridge. The page reports whether it loaded or threw, and a load error goes back to Claude once for a repair, the same way a Mermaid parse error does. "Open in Browser" runs the page as an ordinary local file, outside that sandbox.

## Writing

The input is an outliner. Every line has its own indent level, whether or not it has a bullet.

| Key | Does |
| --- | --- |
| Tab, Shift-Tab (or ⌘], ⌘[) | Indent or outdent the current line, or every selected line |
| `- ` or `1. ` at the start of a line | Turn the line into a bullet or a numbered step |
| Return | New line at the same level and style. On an empty line it steps back out |
| Delete at the start of a line | Remove the bullet, then the indent |
| ⇧⌘8, ⇧⌘7 | Toggle bullet, toggle number |
| ⌘B, ⌘I, ⌘U | Bold, italic, underline |

Pasted text keeps its indentation and list markers.

## Requirements

- macOS 26 or later (the interface uses Liquid Glass).
- Xcode, only to build it yourself. It is built and tested with Xcode 27.2.
- [Claude Code](https://code.claude.com) installed and signed in (`claude auth login`). Delineate uses your existing Claude subscription through the CLI, so there is no API key to manage.

### The readiness check

There is no setup screen. At launch Delineate asks Claude Code three things: is it on this Mac, is it recent enough, and is it signed in. When all three pass, nothing is shown.

When one fails, a card over the canvas names that one thing and gives the Terminal command that fixes it (`curl -fsSL https://claude.ai/install.sh | bash`, `claude update` or `claude auth login`). Delineate checks again each time it comes back to the front, and the card closes itself once the check passes. The card can be closed with the problem still there; it returns if a draw then fails for that reason. Settings lists all three checks with what was found.

"Recent enough" is not a version number: Delineate reads `claude --help` and looks for every option a draw passes, so an install is too old exactly when it lacks one of them.

### Updates

Delineate never downloads or installs anything by itself. When its window opens, and about once a day after that for a copy that is left open, it asks GitHub for the newest release of this repository and compares version numbers. If a newer one is out, a note appears above the gear in the sidebar. Clicking the note opens that release's page; the cross hides it until the version after. Settings shows the same finding, with a Check Now button and a switch that turns the automatic check off.

The question is one unauthenticated request to GitHub's public API. It carries no cookies and nothing about you, your projects or your Claude account. If it gets no answer, nothing is shown.

## Build and run

The app includes a Metal shader, so Xcode's Metal Toolchain must be installed once: `xcodebuild -downloadComponent MetalToolchain`.


```sh
open Delineate.xcodeproj        # then Run
# or
xcodebuild -project Delineate.xcodeproj -scheme Delineate -configuration Release -derivedDataPath build build
open build/Build/Products/Release/Delineate.app
```

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). Run `xcodegen generate` after adding or removing source files.

Run the tests with `xcodebuild -project Delineate.xcodeproj -scheme Delineate -derivedDataPath build test`.

Releases are built by GitHub, not by hand: pushing a version tag runs `.github/workflows/release.yml`, which tests, builds and publishes the zip, with that version's entry in `CHANGELOG.md` as the release notes. The steps are under "Releasing" in `AGENTS.md`.

## How it works

```
 typing ─► input card (web canvas) ─► AppModel ─► claude --print ─► Mermaid source ─► canvas renders SVG
              plain outline            0.65s pause    Opus 5.5         streamed, validated
```

1. **Canvas** (`Web/src`, bundled into `Delineate/Resources/canvas`). One `WKWebView` draws the whole canvas: pan and zoom, the input cards, and the diagrams. The editor (`editor.js`) is a ProseMirror document made of flat lines that each carry an indent level, which is flattened to a plain outline before it leaves the page.
2. **Generation** (`AppModel.swift`, `ClaudeRunner.swift`, `DiagramPrompt.swift`). After a short pause in typing, the app runs `claude --print` once per diagram type shown beside the input, with a JSON schema, no tools, and no user settings, and reads the answer as a stream. A newer edit cancels the run in flight. The previous diagram is sent along so an edit revises the picture instead of redrawing it from nothing.
3. **Rendering** (`main.js`). Mermaid 12 draws the SVG. Flowcharts use the ELK layout engine, with the standard layout as a fallback when ELK fails or buries the first step. A first drawing streams in line by line. If the final source does not parse, the parser's error goes back to Claude once for a repair, and the last good diagram stays on screen meanwhile.
4. **Storage** (`ProjectStore.swift`). One JSON file per project in `~/Library/Application Support/Delineate/Projects`. Deleted projects go to the Trash.

The model, effort level, and the path to `claude` are in Settings (⌘,).

## Changing the canvas

```sh
cd Web
npm install
npm run build     # writes bundle.js, index.html, canvas.css and THIRD-PARTY-NOTICES.txt into Delineate/Resources/canvas
```

The built bundle is checked in, so the app builds without Node.

## Testing the real app from a script

`DELINEATE_READINESS=notInstalled` (or `outdated`, `notSignedIn`, `ready`) stages what the readiness check finds, to look at the setup card on a Mac where Claude Code is fine. `DELINEATE_UPDATE=9.0.0` stages that as the newest published version, to look at the update note.

Debug builds read a few environment variables (see `DebugHooks.swift`) that type into an input, wait, and write a PNG of the canvas plus a JSON status file:

```sh
open -n build/Build/Products/Debug/Delineate.app \
  --env DELINEATE_DATA_DIR=/tmp/delineate-test \
  --env DELINEATE_DEMO_HTML='login flow<ul><li>enter email</li><li>if unknown, sign up</li></ul>' \
  --env DELINEATE_SNAPSHOT=/tmp/delineate-test/shot.png \
  --env DELINEATE_SNAPSHOT_AFTER=15 --env DELINEATE_QUIT=1
```

## License

Delineate is source-available under the [Functional Source License, Version 1.1, MIT Future License](LICENSE.md) (FSL-1.1-MIT).

- You may use it, change it and share it for any purpose, including at work, except to offer it to others as a commercial product or service that competes with Delineate.
- Each version also becomes available under the MIT license two years after it is published.
- The license does not cover the Delineate name or icon.

The canvas bundles open source packages (Mermaid, ProseMirror, the ELK layout engine and what they depend on). Their licenses are in [THIRD-PARTY-NOTICES.txt](Delineate/Resources/canvas/THIRD-PARTY-NOTICES.txt), which ships inside the app and is regenerated on every canvas build.

## Contributing

Issues and ideas are welcome. Pull requests are not being accepted for now, so that the project stays under a single copyright.
