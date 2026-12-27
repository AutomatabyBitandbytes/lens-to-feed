# Instagram Photo Curator

Turn a folder of photos into single posts and carousels, then edit them in a local Mac app. The analyzer and editor share **`project.json`**. Neither tool publishes to Instagram.

## Quick start

Run these commands from the repository root. Replace the example paths with your photo folder and a separate output folder.

```sh
./photo-curator --input $HOME/Images --project $HOME/Project --codex-location-fallback --progress

./photo-editor $HOME/Project
```

The analyzer creates the project folder if needed. The editor opens the results. Press **⌘S** to save changes directly to `project.json`.

| Tool | Requirements |
| --- | --- |
| Both | Apple Silicon Mac, macOS 15 or later, Xcode with the macOS 15 SDK or newer |
| Analyzer | Python 3.11+ with its standard library. Start Splash with a vision-capable model for captions and location inference. |
| Editor | Built-in AppKit and WebKit. Works offline without Splash or Python. Optional Apple Maps searches need a connection. |
| Optional cloud location lookup | A signed-in Codex CLI |

Both launchers compile their Swift components on first use and after Swift source changes. No manual build, pip install or npm install is needed.

## Import photos

Use the same command for the first import and every later batch. Both paths are required.

| Option | Effect |
| --- | --- |
| `--input DIR` | Scan JPEG, PNG, HEIC and HEIF files recursively. |
| `--project DIR` | Create or append to a project. |
| `--progress` | Print elapsed time, filenames, groups and location checks to stderr. |
| `--no-llm` | Skip new model requests. Apple Vision still scores and groups photos. |
| `--codex-location-fallback` | Allow Codex to inspect previews when GPS and local vision give no usable location. Incompatible with `--no-llm`. |

**Check the JSON summary** on stdout for new images, duplicates, posts, pending captions, pending Vision results and errors. A completed run can still contain pending work.

### What happens on another run?

- Only new photos are grouped together. Existing posts, manual edits and exclusions stay intact, including posts with pending captions. To try different settings on previously processed images, use a fresh output folder.
- Recorded paths are skipped without reopening them. Replacing a file in place does not trigger reanalysis. New paths are hashed to recognize renames and exact copies.
- The first occurrence of identical content is used for posts. Copies stay in the library with `excluded` and `duplicate_of`. Visually similar photos can still share a carousel.
- Changing input folders requires typing `yes` after reviewing both paths. Each image keeps its source directory, so different folders may contain the same filename. Missing files are reported for the current input folder.

## Fill missing post text and locations

After creating or rearranging posts in the editor, save with **⌘S**. Start Splash with a vision-capable model and run the following command against the saved project.

```sh
./photo-curator --project "$HOME/Project" --fill-missing --progress
```

The command skips posted posts entirely. It fills blank titles, captions, hashtag lists, and post locations independently. For example, a post with a handwritten caption and no hashtags keeps its caption. Clear a field and save first if you want it filled. Matching cached results can be reused.

The analyzer sends each incomplete post's previews, existing text, and saved location context to the configured local model. It keeps the cover, photo order, grouping, and populated locations intact. It needs `project.json` and the project's thumbnails. It skips source scanning and per-image location lookups. Omit `--input`, `--no-llm`, and `--codex-location-fallback` in this mode.

Check `updated_posts`, `locations_filled`, `remaining_incomplete`, and `errors` in the JSON summary. If a preview is missing or generation fails, other posts can still succeed. Fix the issue and rerun to retry incomplete posts. The analyzer backs up `project.json` before saving changes. Reopen the project in the editor to see the changes.

## Edit posts

Run `./photo-editor` for the file picker, or pass a project folder or its `project.json`. Save before running the analyzer and reopen afterward. The editor blocks saves if the project changed on disk.

| Goal | Action |
| --- | --- |
| Inspect photos | Sort by score, click a photo to enlarge it, or use **Compare** for a nearby match. Select two photos in **Library** to compare any pair. |
| Arrange a carousel | Drag thumbnails into order or onto another post. **Set cover** moves the selected photo first. |
| Change grouping | Create a post from the library, split out a photo, or merge posts. Merge retains the destination caption. |
| Set photos aside | **Remove** returns a photo to Unassigned. **Exclude** keeps it outside posts. Restore photos from Library. Empty posts disappear automatically. |
| Edit text | Change the title, caption, hashtags and location. Review text after changing group membership or location. |
| Use shortcuts | **⌘O** open, **⌘S** save, **⌘Z** undo, **⇧⌘Z** redo. Undo history lasts for the editing session. |

### Refresh previews after editing originals

After retouching or straightening photos at their original paths, click **Refresh previews**. The editor checks the SHA-256 checksum of every recorded file, including posted, unassigned, excluded, and duplicate photos. It skips unchanged photos with valid previews and repairs missing or corrupt previews. JPEGs remain orientation-corrected, in sRGB, with a maximum long edge of 1280 pixels.

For changed files, the editor updates `sha256` and `thumbnail` in `project.json` and carries forward cached Vision and location results. Files with identical contents share the same preview. A changed copy keeps its image ID, duplicate flags, and assignments. Unused previews and per-image cache entries are removed after the project is saved. Missing or unreadable files keep their previous records and previews.

The editor reloads the images automatically. Unsaved post edits, selection, filters, and undo history stay in place. Refresh backs up the project only when checksums change. Save a legacy project once before using this feature.

Refresh assumes the subject has stayed the same. It runs locally and preserves scores, grouping, locations, and generated text. Later `--fill-missing` runs can reuse a matching cached response for the same ordered image IDs, model, and prompt. New requests use the updated previews. For a completely different photo, import it at a new path.

## Publication status

The editor opens in **Not posted**. Use **Posted** to review published posts or **All** to see both groups. Each filter shows a live count. Sorting and filtering affect only the view. Saving keeps all posts.

Posted posts are read-only. You can preview them, browse their carousels, and compare photos. Their photos stay assigned and cannot be moved, excluded, or reused in another post. The editor has no publication toggle.

Each entry in `project.json` → `posts` has a boolean `posted` field. New posts start with `false`. Older projects treat a missing field as `false`. After successful publication, the external tool should update the corresponding post by its stable `id` to set `"posted": true`.

For safe updates, acquire an exclusive `flock` on the project folder's `.lock` file, reread the current JSON, and update only that post's flag. Back up the previous file to `project.json.bak`, then atomically replace `project.json` before releasing the lock. Save editor changes before publishing and reopen afterward. The editor blocks stale saves.

## Project files

| Path | Contents |
| --- | --- |
| `project.json` | All photo records, posts, assignments, locations, scores and captions. This is the file to use for downstream tools. |
| `project.json.bak` | Previous saved version. |
| `project.toml` | Analyzer settings for this project. |
| `thumbnails/` | JPEG previews used by the editor and analyzer. Keep this folder beside the project file. |
| `cache/` | SQLite results and Apple Vision feature prints. |

Every entry in `posts` includes ordered image IDs, absolute paths and order in `images`, caption, hashtags, location and average score. The top-level `images` array tracks the full library. Unassigned and excluded photos remain available for editing. There is no separate approval or export step.

**Older projects** open from `analysis.json`. A matching `draft.json` supplies saved edits. The old partial export `posts.json` is ignored. Save in the editor or run the analyzer to create `project.json`. Both tools then use that file exclusively and leave the old files untouched.

## Settings and privacy

Edit `project.toml` in the output folder. To customize the first import, create that folder and file in advance with only the settings you want to override.

```toml
endpoint = "http://127.0.0.1:8000/v1"
model = "auto"
geocode = true
max_images = 10
similarity_distance = 0.62
near_duplicate_distance = 0.13
hashtags = 5
style = "Natural English, personal travel and lifestyle storytelling, short, minimal emoji"
```

**Scoring and grouping.** Apple Vision scores individual photos. A post's score is the mean of its members' scores, rounded to one decimal, or blank if any score is missing. Feature print distances, capture time, GPS proximity and folder context determine groups. Lower `similarity_distance` for tighter groups. The default thresholds are starting points. Check `nearest_match` and `candidate_group` in the project file when tuning them.

**Captions.** With `model = "auto"`, the analyzer uses the first model listed by Splash. It sends the entire group as JPEG previews capped at 768 pixels on the longest edge. The model can order the photos and write one shared caption and hashtag set. If it splits the group, the analyzer keeps the group intact and marks the caption pending.

**Post location.** During import, the local model chooses a representative location alongside the caption. It can select a featured landmark or a broader place such as a city shared by several photos. The choice must be supported by a saved image location. Without a supported choice the post location stays blank and counts toward `remaining_incomplete` during a rerun.

Posts created in the editor start with a blank location. Enter one manually or save and run `--fill-missing`. The command also handles posts missing only a location. To reconsider an old automatic choice, clear the post location in the editor and save first.

**Image location.** Apple reverse geocoding can send rounded GPS coordinates to Apple. Set `geocode = false` to disable it, even when using `--no-llm`. If GPS lookup fails, local vision can identify a landmark or sign. The optional Codex fallback sends an individual preview of up to 1280 pixels to the cloud and can consume account usage, including when Splash is unavailable. For Instagram, the featured landmark can be the location even if the camera was elsewhere. The editor displays a manual name first, then a landmark, city, region or country. Saved manual edits use `location.name`. Unchanged structured location details and per-image model evidence remain in the project file. Existing photos are not reprocessed.

Original photos stay untouched. Project files can contain absolute paths, GPS coordinates and capture times. Cached results and thumbnails can remain after an original is removed.

## OpenClaw

Install the analyzer skill into the default workspace:

```sh
./install-skill.sh
```

For a custom workspace, pass the absolute path of its skills directory. The installer refuses to overwrite an existing skill. Keep this repository in place because the installed launcher links back to it. Start a new OpenClaw session with host shell access and specify the input and project folders.

## Development

| Path | Purpose |
| --- | --- |
| `analyzer/` | Python pipeline and native Swift image processing |
| `shared/Preview.swift` | JPEG rendering shared by both launchers |
| `editor/` | Swift desktop app and local web interface |
| `skills/photo-curator/` | OpenClaw instructions and launcher |
| `tests/` | Analyzer and editor checks |
| `.build/` | Generated binaries and compiler cache |

```sh
python3 -m unittest discover -s tests -v
tests/editor/run.sh
```

Analyzer tests simulate native and model responses. Editor tests use JavaScriptCore and temporary files. Pass a project JSON path to `tests/editor/run.sh` to test a copy of an existing project. For a live check, import a small sample into a fresh project and open the editor.
