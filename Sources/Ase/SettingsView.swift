import AppKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            FormatSettings().tabItem { Label("Formats", systemImage: "film") }
            UpdateSettings().tabItem { Label("Updates", systemImage: "arrow.down.circle") }
        }
        .frame(width: 560)
        .padding(20)
    }
}

struct GeneralSettings: View {
    @AppStorage("autoRescan") private var autoRescan = false
    @AppStorage("thumbnailSize") private var thumbnailSize = 360
    @AppStorage("skippedFolders") private var skipped = "CacheClip, node_modules, .Trashes, $RECYCLE.BIN, System Volume Information"

    var body: some View {
        Form {
            Toggle("Rescan catalogued drives for changes when they're plugged in", isOn: $autoRescan)
            Text("Only the file list and media details: thumbnails and hashes are added for new files the next time you ask for them.")
                .font(.caption).foregroundStyle(.secondary)

            Picker("Thumbnail size", selection: $thumbnailSize) {
                Text("Small (240 px, ~10 KB each)").tag(240)
                Text("Medium (360 px, ~20 KB each)").tag(360)
                Text("Large (520 px, ~40 KB each)").tag(520)
            }

            TextField("Skip folders named", text: $skipped, axis: .vertical).lineLimit(2...4)
            Text("Comma-separated. Hidden files and folders (starting with a dot) are always skipped.")
                .font(.caption).foregroundStyle(.secondary)

            LabeledContent("Catalogue") {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([AppPaths.database]) }
            }
            Text("Back up the whole \"Ase\" folder to keep your catalogue safe. It holds the file lists and thumbnails.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct FormatSettings: View {
    @AppStorage("ffmpegFolder") private var ffmpegFolder = ""
    @State private var ffmpeg = ExternalTools.ffmpeg
    @State private var braw = BRAW.isAvailable

    var body: some View {
        Form {
            Section("Built in") {
                Text("Photos (JPEG, HEIC, PNG, TIFF, PSD, camera RAW), video (H.264, HEVC, ProRes, MXF, AVCHD) and documents use macOS itself.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Blackmagic RAW (.braw)") {
                status(braw, braw ? "Ready: BRAW thumbnails and clip details are on." :
                        "Not found. Install DaVinci Resolve or Blackmagic RAW Player, then reopen Ase.")
            }
            Section("RED (.r3d)") {
                status(false, "R3D files are listed and searchable. Thumbnails need RED's SDK, coming in a later version.")
            }
            Section("ffmpeg (optional)") {
                status(ffmpeg != nil, ffmpeg.map { "Found at \($0.path). Used for MKV, WebM, AVI and other formats macOS can't open." } ??
                       "Not installed. Only needed for MKV, WebM, AVI and similar. Install it with Homebrew: brew install ffmpeg")
                TextField("Look in folder", text: $ffmpegFolder, prompt: Text("/opt/homebrew/bin"))
                    .onSubmit { ffmpeg = ExternalTools.ffmpeg }
            }
        }
        .onAppear { ffmpeg = ExternalTools.ffmpeg }
    }

    private func status(_ ok: Bool, _ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "minus.circle").foregroundStyle(ok ? .green : .secondary)
        }
    }
}

struct UpdateSettings: View {
    @EnvironmentObject var updater: Updater

    var body: some View {
        Form {
            LabeledContent("Version", value: updater.currentVersion)
            Toggle("Check for updates automatically", isOn: Binding(get: { updater.automaticallyChecks },
                                                                    set: { updater.automaticallyChecks = $0 }))
            Toggle("Download and install updates automatically", isOn: Binding(get: { updater.automaticallyDownloads },
                                                                               set: { updater.automaticallyDownloads = $0 }))
            LabeledContent("Last checked", value: Format.relative(updater.lastCheck))
            HStack {
                Button("Check Now") { updater.checkForUpdates() }.disabled(!updater.canCheckForUpdates)
                Button("What's New") { NSWorkspace.shared.open(Links.changelog) }
            }
        }
    }
}
