<p align="center"><img src="docs/images/icon.png" width="128" alt=""></p>

# Ase

**The all-seeing eye for your hard drives.** A Mac app that catalogues every drive you plug in, so you can search all of them later, even when they're unplugged. Built for a marketing agency with a cupboard full of drives and cards.

- **Search every drive** by file or folder name, with thumbnails (2×2 frame grids for video, BRAW included), sizes, codecs, cameras and dates.
- **Card Check:** plug in a camera card and see which files are already on another drive, verified by hash.
- **Scan in stages:** quick file list first; thumbnails, fingerprints and full hashes later.
- Knows which drives are plugged in, where each drive is kept, and where every copy of a file lives.

**[Download](https://github.com/wulfecompany/ase/releases/latest)** · **[Help](https://wulfecompany.github.io/ase/)** · **[What's new](https://wulfecompany.github.io/ase/changelog.html)**

![Ase searching three drives](docs/images/search.png)

Requires macOS 14 or later (Intel or Apple silicon).

## Building

Needs only the Xcode Command Line Tools (Swift 6), plus:

- the [Blackmagic RAW SDK](https://www.blackmagicdesign.com/developer/product/camera) installed in `/Applications/Blackmagic RAW` for BRAW support (its library is copied into the app; without it Ase builds without BRAW);
- optionally `ffmpeg` (`brew install ffmpeg`) at runtime for MKV, WebM and AVI.

```bash
./build.sh            # build/Ase.app
./build.sh --install  # also copy to ~/Applications and launch
```

Headless self-test (catalogues a folder as a pretend drive with every option, then card-checks it):

```bash
swift build && ASE_DATA_DIR=/tmp/ase-test .build/debug/Ase --selftest /path/to/folder
```

## Releasing

1. Add a `## x.y.z — date` section to the top of `CHANGELOG.md` and commit.
2. `scripts/release.sh x.y.z`

That bumps the version, builds, signs the zip with the Sparkle key in the login keychain, writes `appcast.xml` with the changelog notes, rebuilds `docs/changelog.html`, tags, uploads the GitHub release and pushes. Installed copies pick it up on their next daily check.

Help screenshots: `scripts/make-demo.sh /tmp/ase-demo`, then `ASE_DATA_DIR=/tmp/ase-demo/data .build/debug/Ase --make-demo-catalogue /tmp/ase-demo/drives`, then `scripts/screenshots.sh /tmp/ase-demo`.

## How it works

| File | What it does |
|---|---|
| `Catalog.swift` | SQLite catalogue: drives, files, full-text (trigram) search |
| `Scanner.swift` | The scan: file list → media details & thumbnails → fingerprints/hashes; incremental rescans |
| `Media.swift` | Details and thumbnails via ImageIO, AVFoundation, Quick Look, BRAW SDK, ffmpeg |
| `Hasher.swift` | xxHash XXH3-128 fingerprints (size + 3 × 1 MB samples) and full hashes |
| `CardCheck.swift` | Matches a folder's files against the catalogue by size, name, fingerprint and hash |
| `Sources/CBRAW` | C bridge to the Blackmagic RAW SDK |

The catalogue is in `~/Library/Application Support/Ase` (`ASE_DATA_DIR` overrides it). Logs: `~/Library/Logs/Ase/Ase.log`.

See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) for Sparkle, xxHash and the Blackmagic RAW SDK. Ase is MIT licensed.
