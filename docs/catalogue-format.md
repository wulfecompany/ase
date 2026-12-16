# Ase catalogue format

How Ase stores its catalogue, for anyone (or any tool, Claude included) that wants to read or edit it outside the app.

## Where it lives

`~/Library/Application Support/Ase/`:

- `catalogue.sqlite`: the catalogue, a SQLite 3 database (WAL mode, so `catalogue.sqlite-wal` and `-shm` may sit beside it).
- `Thumbnails/<drive id>/<file id mod 256, 2 hex digits>/<file id>.jpg`: one JPEG per file that has a thumbnail.

**Quit Ase before editing the database directly.** Reading it while Ase runs is fine. For edits that don't need Ase closed, use the CSV files below.

## Moving it between Macs: `.asecatalog`

`File ▸ Export Catalogue…` writes a zip (renamed `.asecatalog`) containing one folder, `Ase Catalogue/`, with:

- `catalogue.sqlite`: a clean copy of the database (made with `VACUUM INTO`).
- `manifest.json`: `format` (1), `app` version, `exported` time, the drive names, the file count, and whether thumbnails are included.
- `Thumbnails/`: present only if thumbnails were included; same layout as above.

To read one: `ditto -x -k file.asecatalog somewhere/` and open `somewhere/Ase Catalogue/catalogue.sqlite`.

Importing merges drive by drive, matching drives by `volume_id`:

- A drive the Mac doesn't have is added.
- A drive both have: whichever has the later `last_scanned` wins. Its files are replaced as a whole and thumbnails follow them.
- Client tags from the file are added for every matching drive, whichever copy won. Importing never removes tags.

## Tables

All dates are seconds since 1970 (UTC). Paths are relative to the drive's root, use `/`, and have no leading or trailing slash; the drive's root folder itself is `''`.

### `drives`

| column | meaning |
|---|---|
| `id` | internal id (differs between Macs) |
| `volume_id` | the drive's identity: its volume UUID, or `name:<name>\|<capacity>` for drives without one. Stable across renames, not across reformats |
| `name` | volume name |
| `label`, `location`, `notes` | what you typed on the drive's page |
| `capacity`, `free_space` | bytes, at the last scan |
| `format` | file system, e.g. `ExFAT` |
| `added_at`, `last_scanned`, `last_seen` | dates |

### `files`

One row per file **and** folder (`is_dir` = 1). Folder `size` is the total of everything inside it.

| column | meaning |
|---|---|
| `id`, `drive_id` | internal ids |
| `path`, `parent`, `name`, `ext` | where it is (`parent` is the containing folder's path) |
| `kind` | 0 other, 1 image, 2 video, 3 audio, 4 document, 6 folder |
| `size`, `created`, `modified` | bytes, dates |
| `width`, `height`, `duration`, `fps`, `codec`, `camera`, `taken` | media details, if read |
| `info_done` | 1 once media details were read |
| `thumb` | 0 not tried, 1 made, 2 failed (`thumb_error` says why), 3 no preview (documents) |
| `fingerprint` | quick fingerprint: `q` + XXH3-128 of the size and three 1 MB samples (files ≤ 3 MB are hashed whole) |
| `full_hash` | XXH3-128 of the whole file, hex |
| `hashed_at`, `seen` | bookkeeping |

`files_fts` is a full-text index of `name` and `path` (trigram), kept up to date by triggers. Don't write to it directly.

### `clients`

| column | meaning |
|---|---|
| `id` | internal id |
| `name` | unique, case-insensitive |
| `external_id` | the client's id elsewhere, e.g. ClickUp (optional) |
| `source` | where it came from: `manual`, `csv`, `clickup`… |

### `folder_clients`

A client tag on a folder. It applies to the folder and everything inside it. `path` = `''` tags the whole drive.

| column | meaning |
|---|---|
| `drive_id`, `path` | the folder |
| `client_id` | the client |
| `source` | who added the tag |

Tags are stored by path, not file id, so they survive rescans and imports.

## CSV files

UTF-8, comma-separated, first row is the header, fields with commas or quotes are quoted with `"` (and `"` doubled).

### Folder list (`File ▸ Export Folder List (CSV)…`)

For working out which folder is which client. Folders up to four levels deep.

```
drive,drive_volume_id,folder,depth,size,size_bytes,clients
Archive 01 · Clients,6F1C…,Clients/Harbour Coffee,2,40 MB,39961663,Harbour Coffee
```

`clients` lists every client that already applies (tagged on the folder or above it), separated by `; `.

### Client tags (`File ▸ Export/Import Client Tags (CSV)…`)

```
client,client_id,drive,drive_volume_id,folder,source
Harbour Coffee,86cx1abc,Archive 01 · Clients,6F1C…,Clients/Harbour Coffee,clickup
```

On import only `client`, `drive` and `folder` are required; columns can be in any order.

- `drive` may be the drive's label, volume name or volume id; `drive_volume_id`, if given, wins.
- `folder` must be an existing folder on that drive (leading or trailing `/` is ignored). An empty `folder` tags the whole drive.
- New clients are created. An existing client gets `client_id` filled in if it had none.
- By default tags are added. With **Replace all existing client tags**, every existing tag is cleared first, so the file becomes the complete list.
- Rows that don't match a drive or folder are skipped, and listed after the import.

## Matching clients from ClickUp (with Claude)

1. Export the folder list (or a whole `.asecatalog`) from the Mac with the catalogue.
2. Ask Claude to compare it with the client list in ClickUp and write a client-tags CSV, with `source` = `clickup` and `client_id` = the ClickUp id.
3. Check the CSV, then import it with `File ▸ Import Client Tags (CSV)…`.
