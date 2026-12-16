# Changelog

All notable changes to Ase. Each version's notes are also shown in the update window.

## 0.1.3 — 16 December 2026

- **Scan several drives at once.** Different drives now scan side by side instead of waiting in a queue (a second scan of the same drive still waits its turn).
- **Progress you can see from anywhere.** A card at the bottom of the sidebar shows each drive's step, progress and time left, with a total when more than one is scanning. Scanning drives get a progress ring in the sidebar, and the Dock icon shows a progress bar with a badge for how many drives are scanning. Each drive can be stopped on its own.
- Sidebar file counts and the Overview now update during long scans, not just at the end.
- **Fix:** when two scans overlapped, adding a new drive could fail silently and the scan could be attached to a different drive, removing that drive's files from the catalogue. Ase now checks every drive record before scanning and never reuses an id after a failed write.

## 0.1.2 — 16 December 2026

- **Use your catalogue on another Mac.** File ▸ Export Catalogue saves everything (drives, files, fingerprints, client tags and, if you like, thumbnails) as one `.asecatalog` file. Double-click it on another Mac to import. Importing merges drive by drive: whichever copy of a drive was scanned more recently wins, so nothing newer is overwritten.
- **Clients.** Tag folders with the clients they belong to (right-click ▸ Clients…); the tag covers everything inside. Clients show in the details pane and in a new Browse column, you can filter search by client, and the Overview shows space by client.
- **Client tags as CSV.** Export a folder list to match folders to clients (by hand or from your ClickUp list), then import client, drive and folder rows in bulk. Tags can be exported, edited and imported again.

## 0.1.1 — 16 December 2026

- **New Overview screen** (top of the sidebar, ⌘1): big totals for everything catalogued, plus space by type, drive, year and camera, hours of footage, and how much of your data is backed up on two drives versus only one.
- **New app icon.**
- **Flags files that couldn't get a thumbnail.** Images and video that Ase couldn't make a thumbnail for get an orange warning, with the reason (unsupported format such as RED RAW, needs ffmpeg, or damaged/still copying). Each drive's overview shows how many, with **Show Them**; the new thumbnail menu above search results finds them across every drive.
- **Add Missing Thumbnails:** one click on a plugged-in drive's overview makes thumbnails only for files without one, without re-listing the drive. The Scan window can also skip updating the file list, and can retry files that failed before (for example after installing ffmpeg).
- **Faster broad searches:** searches matching more than 10,000 files show “10,000+” instead of counting every match. Tested on a million-file catalogue: well under a second for any search.
- Documents with no preview (project files and the like) are no longer counted as failed thumbnails.

## 0.1.0 — 16 December 2026

First version.

- **Catalogue any drive.** Plug in a drive, pick it in the sidebar and Ase lists every file and folder on it, with sizes and dates. Search it later without plugging it back in.
- **Search across every drive** by any part of a file or folder name. Filter by type, drive and size; sort by name, size, date or drive. Thumbnail grid or list.
- **Thumbnails:** a small picture of each image and document, and a 2×2 grid of frames for each video.
- **Formats:** JPEG, HEIC, PNG, TIFF, PSD, camera RAW, H.264, HEVC, ProRes, MXF and PDF through macOS; Blackmagic RAW (.braw) built in; MKV, WebM, AVI and others through ffmpeg if it's installed. R3D files are listed and searchable (thumbnails later).
- **Media details:** resolution, length, frame rate, codec, camera model and shooting date.
- **Fingerprints and full hashes** (xxHash) to prove copies are identical.
- **Card Check:** checks a card or folder against the catalogue and shows, file by file, whether it's already on another drive: Verified, Very likely, Likely, Possible match or Not found. Export the list as CSV.
- **Scan in stages:** start with a quick file list, then come back for thumbnails and hashes. Ase only does what's missing, and only rescans files that changed.
- **Drive details:** a label, where it's kept and notes. Ase shows which drives are plugged in and offers to rescan a drive when it's reconnected.
- **Browse** a drive's folders as they were at the last scan.
- **Auto-updates** through Sparkle, plus a help site and this changelog.
