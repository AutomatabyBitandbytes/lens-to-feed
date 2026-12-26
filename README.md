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

## Project files

| Path | Contents |
| --- | --- |
| `project.json` | All photo records, posts, assignments, locations, scores and captions. This is the file to use for downstream tools. |
| `project.json.bak` | Previous saved version. |
| `project.toml` | Analyzer settings for this project. |
| `thumbnails/` | JPEG previews used by the editor and analyzer. Keep this folder beside the project file. |
| `cache/` | SQLite results and Apple Vision feature prints. |
| `review.html` | Static snapshot from the last analyzer run. Open the editor to see later edits. |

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

**Location.** Apple reverse geocoding can send rounded GPS coordinates to Apple. Set `geocode = false` to disable it, even when using `--no-llm`. If GPS lookup fails, local vision can identify a landmark or sign. The optional Codex fallback sends an individual preview of up to 1280 pixels to the cloud and can consume account usage, including when Splash is unavailable. For Instagram, the featured landmark can be the location even if the camera was elsewhere. The editor displays a manual name first, then a landmark, city, region or country. Saved manual edits use `location.name`. Unchanged structured location details and per-image model evidence remain in the project file. Existing photos are not reprocessed.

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
| `editor/` | Swift desktop app and local web interface |
| `skills/photo-curator/` | OpenClaw instructions and launcher |
| `tests/` | Analyzer and editor checks |
| `.build/` | Generated binaries and compiler cache |

```sh
python3 -m unittest discover -s tests -v
tests/editor/run.sh
```

Analyzer tests simulate native and model responses. Editor tests use JavaScriptCore and temporary files. Pass a project JSON path to `tests/editor/run.sh` to test a copy of an existing project. For a live check, import a small sample into a fresh project and open the editor.
