# Photo Curator

This repository contains a macOS photo importer and a local post editor. Both
write the same project. Keep original photos untouched. Publishing and scheduling
are outside the scope of these tools.

## Development and checks

Run commands from the repository root. The full app targets Apple Silicon,
macOS 15+, and Xcode with the macOS 15+ SDK. The analyzer uses Python 3.11+
and the standard library. The launchers compile Swift into `.build/` on demand.
WebKit loads the editor assets directly. No package install is needed.

| Change | Check |
| --- | --- |
| Analyzer or CLI | `python3 -m unittest discover -s tests -v` |
| Editor or persistence | `tests/editor/run.sh` |
| Shared project format | Run both suites and cover the round trip in both |

`tests/test_curator.py` mocks native and model responses. The editor harness
compiles `Project.swift` and runs JavaScriptCore with a stub DOM and WebKit
bridge. Pass a project JSON path to `tests/editor/run.sh` to exercise a copy.

For Vision, native window, or browser interaction changes, also check the
affected flow on a Mac with disposable photos and a fresh project. For a
network-free import, create the project directory with `geocode = false` in
`project.toml` before running `./photo-curator --input "$photos" --project "$project" --no-llm`.
Open it with `./photo-editor "$project"`, save an edit, and reopen to verify it.

## Shared project contract

- Treat `project.json` (schema `1.0`) as authoritative. Only fall back to
  `analysis.json` and a matching `draft.json` when it is absent. Leave legacy
  files intact. Use the editor to review posts.
- For schema changes, trace `load_project`, `validate`, and `finalize` in
  `analyzer/curator.py`, `Collection` construction and `data()` in `editor/model.js`,
  and `Project` loading and writing in `editor/Project.swift`. The editor rebuilds
  post objects on save, so new fields need explicit round-trip coverage.
- Each image ID belongs to one nonempty post, the unassigned list, or the
  excluded library. Preserve all image records and metadata. Derive post
  `images` from ordered `image_ids` using each image's source directory and
  relative filename. Paths are absolute, order starts at 1, and the cover is first.
- Keep both writers on the same nonblocking `.lock`, with atomic replacement
  and one `project.json.bak`. Preserve the editor's check for changes on disk
  since opening, including during legacy migration.
- Default missing or new `posts[].posted` to false. Only the external publisher
  changes publication status. It must use the shared lock and reread the
  project before updating by post ID. Skip posted posts in `--fill-missing`.
  Preserve published records on editor saves regardless of the visible filter.
  Block moves both into and out of posted posts, including via the library.

## Analyzer and OpenClaw

- `scan` skips known paths within a source directory. Use SHA-256 for content
  identity, retaining IDs on rename and recording exact copies as excluded
  with `duplicate_of`. Group only new unique photos. Preserve existing posts,
  manual edits, exclusions, and pending work on append.
- `./photo-curator --project "$project" --fill-missing` works from saved posts
  and thumbnails alone. Share generation with imports, but merge only blank
  text fields and blank post locations. Ignore model ordering. Keep completed reruns free of model
  calls and project writes. Cover this mode in `tests/test_fill_missing.py`.
- Keep `analyzer/Vision.swift` output compatible with Python's `native()` JSON
  reader. The CLI writes its JSON summary to stdout and progress, prompts,
  and fatal errors to stderr. Keep `skills/photo-curator/SKILL.md` and
  `README.md` in sync with CLI changes. Never auto-confirm a source change.
- Validate model output with `check_parts`. Each candidate yields one post
  containing every member once. On inference failure keep the group intact
  with a pending caption. Keep Splash on loopback and cloud preview sharing
  opt-in via `--codex-location-fallback`. Apple geocoding is independent of
  `--no-llm`.

- Let the local model choose post locations from the saved image locations.
  Keep a blank location when the model cannot make a supported choice.
  Do not infer a default from photo order in the analyzer or editor.

## Editor

- Route edits through `Collection.change()` in `editor/model.js` for validation,
  rollback, and undo/redo. Preserve structured locations when the displayed
  name stays unchanged. Store manual replacements in `location.name`.
- Keep rendering and interactions in `editor/app.js`. Match bridge actions
  with handlers in `editor/main.swift`. Escape project and model text before
  interpolating HTML. Serve previews through versioned
  `photo://preview/<sha256>?id=…&v=…` URLs using validated image ID lookups.
- Keep JPEG generation in `shared/Preview.swift`. Refresh the whole library
  under the project lock, without saving editor state or rerunning analysis.
  Compare each original's SHA-256 and repair missing or invalid JPEGs.
  On checksum changes, migrate feature prints and SQLite entries before
  updating image hashes and thumbnail paths in the saved project. Remove old
  cache entries only after saving, and only for unreferenced digests.
  Keep post generation keys based on ordered image IDs, model, and prompt.
