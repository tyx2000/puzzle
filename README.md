# Puzzle — a minimal native code editor[viewer]

A tiny AppKit code editor in Swift, styled after Zed, with real tree-sitter
syntax highlighting. **~3.9 MB app bundle, ~60 MB RAM.**

## Features
- **Workspace and themes** — flat panels and dividers separate the project
  sidebar from the editor. Paper Light is the default theme.
- **Tree ↔ tab sync** — the active tab's file gets a persistent background row in
  the tree; the tree also shows git-dirty coloring.
- **Status bar** — open a project, search or open Settings from the bottom left.
  Click the project name for files, the Git icon to pull, or the branch to
  open Git. The right shows the caret position, document
  details and a terminal toggle.
- **File tabs** — tabs sit flush beside the window controls and wrap as needed.
  Double-click a file tab or choose **Split Right** from its context menu to
  open it in a new column.
- **Project sidebar** — project tabs share one row beside the window controls.
  Hover over **…** for overflowed projects. Use either row to switch projects
  or close one with ×. Click the active tab to collapse the project.
  The file tree shows the project name above the files. The Changes heading
  shows the branch, Git user and change count. Drag the divider anywhere along
  its height to resize the panes. Each project remembers its sidebar width
  across restarts.
- **Project changes** — enter a message, commit and push from one row. Changed
  files show line counts when available. Hover a row to discard changes or open
  the source file. Hover a filename to see its full path.
- **Search panel** — results grouped per file (name + folder) with line numbers
  and the match highlighted; click a file to open it, a line to jump to it.
- **Git panel** — flat Changes / Branch / History tabs, automatically staged changed
  files with status codes, branch, full-width commit message editor + commit.
  History starts with a coloured Git graph: curved ancestry tracks, solid
  commit dots, hollow merge dots, and an outer ring for HEAD. It uses the theme's
  accent colours, keeps the first-parent track's colour, and connects
  through expanded files and paginated commits. Wide graphs scroll horizontally;
  expanded files retain their hover-only button for opening the current source.
- **Project history** — each commit takes one line. The author and timestamp
  adapt to the column width. Hover over a commit for a two-column
  list of its message, ID, author, email, date, branches and tags. Click the base branch divider to fold
  or reveal inherited commits.
- **Settings** — click the gear at the bottom left or press ⌘, to open Settings.
  The font picker scrolls within a maximum height of 320pt.
  Editor font:
  `buffer_font_family`, `buffer_font_size`, `buffer_font_weight`,
  `code_line_height`, `tab_size`. Panel/UI
  font: `ui_font_family`, `ui_font_size`, `ui_font_weight` (`ui_font_size` scales
  the whole tree/tab/panel type hierarchy), with `tree_line_height` controlling
  file-tree rows. Saving re-applies live; `//` comments are allowed.
- **Editor details** — active-line band and caret use the configured code-row
  height, with code, line numbers and inline blame vertically centered; no gutter separator, and clickable line-number
  code folding that shows a clickable range of hidden line numbers at the
  folded line's end. Matching brackets and tags can use an animated guide or
  a full-height character background. When indent guides are on, background
  matching also shades the active block's guide.
- **File tree** — lazy `NSOutlineView`, folders-first, git-dirty markers, and
  whatever Git ignores drawn dimmed.
- **Dock menu** — right-click the running app icon to open one of the ten most
  recently used valid project folders in a new Puzzle window.
- **Editor** — `NSTextView` (TextKit 1), multi-file tabs, undo, and ⌘S.
  Autosave runs when the editor loses focus, including when you switch tabs,
  panes, windows, or apps. Pausing while the editor stays focused keeps your
  changes in the buffer. Closing a tab saves it and can prompt when the file
  has also changed on disk.
- **External changes** — project files are monitored with FSEvents. A buffer
  with no unsaved edits follows the file; one with edits keeps them and reports
  the conflict, which is the one case saving stops to ask about.
- **Syntax highlighting** — vendored **tree-sitter** grammars for JSON, YAML,
  Bash, TypeScript/JS, and Markdown, with `#eq?`/`#match?`/`#any-of?` predicate
  evaluation and colours from the active theme. Adding a language is one entry in
  `SyntaxHighlighter.languages` + a bundled `highlights.scm`.
- **Find in file** — native incremental find bar (⌘F).
- **C completion** — `.c` and `.h` files use `clangd` from the app's PATH, with
  the active Xcode toolchain as a fallback. Use ↑↓ to choose a result, Tab or Return
  to insert it, and Esc to dismiss. The list stays open
  while editing the same prefix.
- **Find in folder** — project-wide search via ripgrep (built-in fallback).
- **Git** — branch beside the project name, dirty files marked in the tree,
  per-line gutter marks with revert, and a git panel (⌘3).
- **Empty editor** — choose **Open project** or browse up to 20 recent projects.
  Double-click a project to open it, or select several and choose **Open checked**.
  Hover over a row and click × to remove it from the recent list.

## Build
```bash
./build.sh
```
On first run this fetches the tree-sitter runtime and grammars, the Material
Icon Theme, and SwiftTerm into `vendor/` via `vendor/fetch.sh`. The build caches
the compiled libraries in `.obj/`, links them into the app, and bundles the
highlight queries plus the file-tree icons (`Tools/generate-file-icons.py`). Requires the Xcode
command-line tools; targets macOS 13+.

## Install
```bash
./build.sh release        # optimised build
./Tools/install.sh        # copy to /Applications + install the `pz` command
```
`install.sh` falls back to `~/Applications` when `/Applications` is not
writable, and puts `pz` in the first writable directory on your login shell's
PATH. Installing is optional — the app also runs straight out of
`build.noindex/`. The suffix keeps Spotlight out of that folder, so a build is
not listed as a second Puzzle beside the installed one (Settings → General →
Storage → Applications).

## Run
```bash
open build.noindex/Puzzle.app                      # pick a folder on launch
open build.noindex/Puzzle.app --args /path/to/repo # open a project
open build.noindex/Puzzle.app --args /path/to/repo a.ts b.json   # open files as tabs
```
Ad-hoc signed (not notarized). If Gatekeeper blocks it, right-click → Open, or
`xattr -dr com.apple.quarantine build.noindex/Puzzle.app`.

On first launch, Puzzle automatically installs or refreshes the bundled `pz`
command in the first writable directory on your login shell's `PATH`. It never
overwrites an unrelated command with the same name.

## Shortcuts
⌘N new window · ⌘O open folder · ⌘P quick open · ⌘S save · ⌘, settings ·
⌘F find in file · ⌥⌘F find and replace · ⇧⌘F find in folder · ⌘L go to line ·
⌘1 files · ⌘2 search · ⌘3 git · ⌘B show sidebar ·
⇧⌘] next tab · ⇧⌘[ previous tab · ⌘W close tab · ⇧⌘W close window ·
⇧⌘T reopen closed tab.

- **Editor columns** — `⌘\` splits the active file to the right, with its own
  file tabs, caret and folds. Edits to one file appear in every column showing
  it. Drag a divider to resize, use ⌘⌥⇧←/→ to focus another column, or use
  **View → Merge Editor Column** to move its tabs to a neighbour.
- **Lines** — ⌥↑/↓ move selected lines, ⇧⌫ delete selected lines, ⌘D duplicate
  lines, ⇧Return insert below, ⇧⌘Return insert above, ⌘/ toggle comment,
  Tab or ⌘] indent, and ⇧Tab or ⌘[ outdent.
- **Navigation** — F12 go to definition, ⌥⌘←/→ go back or forward, and
  `⇧⌘\` go to the matching bracket.
- **Folding and wrapping** — ⌥⌘[ toggle the current fold, ⌥⌘0 fold all,
  ⌥⌘] unfold all, and ⌥Z toggle soft wrapping in the current pane. Fold by
  nesting level from **View → Code Folding**.
- **Multiple selections** — ⇧⌘D select the next occurrence, ⌥click add a
  cursor, ⌥⌘↑/↓ add a cursor above or below, and Esc clear extra cursors.
- **Formatting and completion** — ⇧⌥F format the current buffer and
  ⌃⇧Space open code completion. Format Document updates the buffer for
  review before saving.

In the Git lists (changes and history), ↑↓ move through the rows and ↩ does
what a click does: opens a diff, or opens and closes a commit.

## Layout
```
Sources/            Swift (Theme, workspace, tabs, tree, search, git, highlighter)
Sources/ts_bridge.h C bridging header for the tree-sitter API
Queries/            supplemental highlight queries (TS/JS ecma)
Tools/makeicon.swift masks Tools/appicon.jpg into AppIcon.icns
vendor/             tree-sitter runtime + grammars (fetched)
build.sh            compiles C + Swift, builds the icon, bundles queries, signs
```

## settings.json
Puzzle stores preferences in `~/.config/puzzle/settings.json`. The selected theme
supplies the interface and syntax colours. Legacy `theme_overrides` values are
ignored, and saved `raft-light` and `raft-dark` selections resolve to `paper-light`.

| key | default | controls |
|---|---|---|
| `theme` | `"paper-light"` | colour theme for the window and editor |
| `buffer_font_family` | `"Monaco"` | code font in the editor |
| `buffer_font_size` | `12` | code font size (6–72) |
| `buffer_font_weight` | `400` | code weight; 600+ renders bold |
| `code_line_height` | `27` | exact code-row height in points (8–200) |
| `tab_size` | `4` | tab width in characters (1–16) |
| `auto_save` | `true` | auto-save modified files on focus loss, tab switch, or close |
| `show_inline_blame` | `true` | show inline Git blame on the active line |
| `zebra_stripes` | `true` | alternate faint row bands in the editor |
| `indent_markers` | `"none"` | indentation markers (`"guides"`, `"dots"`, or `"none"`) |
| `bracket_match_style` | `"guide"` | show matching brackets and tags with a guide, background, or none |
| `bracket_match_background` | `"#92C900"` | custom `#RRGGBB` colour for background matching |
| `ui_font_family` | `"Monaco"` | font for tree / tabs / panels |
| `ui_font_size` | `12` | base UI size; scales the whole panel hierarchy (8–32) |
| `ui_font_weight` | `400` | UI weight; 600+ renders bold |
| `tree_line_height` | `22` | exact file-tree row height in points (8–200) |

## Notes / limits
- `NSTextView` is great for normal source files; multi-hundred-MB files are the
  wall that pushed Zed to a custom GPU renderer. Highlighting is skipped above
  ~500 KB to stay responsive.
- Highlighting reparses incrementally: an edit is handed to `ts_tree_edit` and
  the previous tree is reused, so a keystroke costs the changed range rather
  than the whole document. The parse is still debounced.
