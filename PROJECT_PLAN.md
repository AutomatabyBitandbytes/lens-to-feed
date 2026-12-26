# Instagram Photo Curator — v3
## 1. Analyzer (current release)
A local macOS CLI and OpenClaw skill scan a folder recursively for JPEG, HEIC and HEIF. Target 500 initial photos and fewer than 100 additions per run. Preserve originals, apply orientation to previews, extract time and GPS, identify content by SHA-256, cache per-content analysis in SQLite and resume interrupted work. Retain separate occurrences of duplicate files. Report unreadable and missing files.
Updates append new posts only. Cluster newly imported images together and preserve all previous posts regardless of status. Use photo-curator --input DIR --project DIR every time. Require yes before changing input directories and store each image’s source directory.
## 2. Analysis
Use Apple Vision aesthetics alone. Display round((raw + 1) × 50), retain utility and raw values. No score cutoff. Compare Vision feature prints, group by visual distance with capture time, geographic and folder hints. Flag near duplicates. Test SigLIP 2 only if grouping is unsatisfactory. Use local Splash/Qwen to sequence each group and suggest covers. Each candidate produces one post. Record exact copies with duplicate_of and excluded=true, and include each unique image once. Default carousel limit 10. Preserve computational drafts if inference fails.
## 3. Location and writing
Prefer EXIF GPS reverse geocoding, then confident visible landmarks or signage via Qwen, otherwise leave blank for editing. Track source and confidence. Generate one natural English personal travel/lifestyle caption and five relevant hashtags per post, prioritizing supported locations. Avoid invented experiences and repetitive openings. No automatic cloud LLM fallback.
## 4. Shared project
Both tools read and atomically save project.json with a one-version backup and file locking. Legacy analysis.json and draft.json are imported on first use. All posts are included automatically. Use the posts array with ordered paths, captions, locations and hashtags for future OpenClaw integration. Preserve all image metadata and unassigned or excluded records. No approval or separate export.
## 5. Post Editor
Local Swift and WebKit app with library, enlarged comparison, sorting, duplicate flags, coverage totals, location correction, drag ordering, covers, create/delete/merge/split, exclude/restore, captions and hashtag editing, undo and redo. Save with ⌘S. Publishing and scheduling are out of scope.
## 6. Validation
Test initial analysis, appends, duplicate recognition, legacy imports, post and library round trips and concurrent change handling. Run the Python tests and tests/editor/run.sh.
