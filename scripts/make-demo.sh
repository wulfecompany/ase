#!/bin/bash
# Builds a made-up catalogue for screenshots and help docs: three pretend drives of client work.
#   scripts/make-demo.sh <scratch folder>
# Then open Ase with ASE_DATA_DIR=<scratch folder>/data. Needs ffmpeg (brew install ffmpeg).
set -euo pipefail
ROOT="${1:?usage: scripts/make-demo.sh <scratch folder>}"
cd "$(dirname "$0")/.."
rm -rf "$ROOT"
mkdir -p "$ROOT/drives" "$ROOT/data"
D="$ROOT/drives"
SAMPLE_BRAW="/Applications/Blackmagic RAW/Blackmagic RAW SDK/Media/sample.braw"

palette=("0x0EA5E9:0x6366F1" "0xF97316:0xDB2777" "0x10B981:0x0EA5E9" "0xFACC15:0xF97316" "0x8B5CF6:0xEC4899"
         "0x14B8A6:0x84CC16" "0xEF4444:0xF59E0B" "0x3B82F6:0x22D3EE" "0xA855F7:0x6366F1" "0x84CC16:0x10B981")
n=0
still() { # still <file>
  local c=${palette[$((n % 10))]}; n=$((n+1))
  ffmpeg -v error -y -f lavfi -i "gradients=s=1800x1200:c0=${c%%:*}:c1=${c##*:}:x0=0:y0=0:x1=1800:y1=1200:seed=$n:n=3" \
    -frames:v 1 -q:v 3 "$1"
}
clip() { # clip <file> [codec args...]
  local f="$1"; shift
  local c=${palette[$((n % 10))]}; n=$((n+1))
  ffmpeg -v error -y -f lavfi -i "gradients=s=1280x720:c0=${c%%:*}:c1=${c##*:}:seed=$n:n=4:speed=0.04:rate=25" -t 3 "$@" "$f"
}
big() { mkfile -n "$2" "$1"; } # sparse placeholder with a realistic size

# Drive 1: client archive
A="$D/ARCHIVE_01"
mkdir -p "$A/Clients/Harbour Coffee/2025 Summer Campaign/Footage" "$A/Clients/Harbour Coffee/2025 Summer Campaign/Stills" \
         "$A/Clients/Harbour Coffee/2025 Summer Campaign/Deliverables" "$A/Clients/Kestrel Brewing/Launch Video/Footage" \
         "$A/Clients/Kestrel Brewing/Launch Video/Graphics" "$A/Clients/Northside Physio/Brand Shoot/Selects"
for i in 1 2 3; do cp "$SAMPLE_BRAW" "$A/Clients/Harbour Coffee/2025 Summer Campaign/Footage/A00${i}_C00${i}_0612.braw"; done
for i in 01 02 03 04 05 06; do still "$A/Clients/Harbour Coffee/2025 Summer Campaign/Stills/HC_Summer_$i.jpg"; done
clip "$A/Clients/Harbour Coffee/2025 Summer Campaign/Deliverables/Harbour Summer 30s 16x9.mp4" -c:v libx264 -pix_fmt yuv420p
clip "$A/Clients/Harbour Coffee/2025 Summer Campaign/Deliverables/Harbour Summer 15s 9x16.mp4" -c:v libx264 -pix_fmt yuv420p -vf "crop=406:720"
clip "$A/Clients/Kestrel Brewing/Launch Video/Footage/KB_interview_cam_A.mov" -c:v prores_ks -profile:v 2
clip "$A/Clients/Kestrel Brewing/Launch Video/Footage/KB_broll_taps.mov" -c:v prores_ks -profile:v 2
still "$A/Clients/Kestrel Brewing/Launch Video/Graphics/Kestrel logo lockup.png"
for i in 1 2 3 4; do still "$A/Clients/Northside Physio/Brand Shoot/Selects/NSP_Brand_00$i.jpg"; done
big "$A/Clients/Kestrel Brewing/Launch Video/Footage/A001_C014_RAW.R3D" 4g
big "$A/Clients/Harbour Coffee/2025 Summer Campaign/Harbour Summer.drp" 18m

# Drive 2: shoot SSD (shares some files with the archive)
B="$D/SHOOT_SSD_2"
mkdir -p "$B/2025-06-12 Harbour Coffee/BRAW" "$B/2025-06-12 Harbour Coffee/Audio" "$B/2025-11-03 Summit Church Christmas/Sony A7S III"
cp "$A/Clients/Harbour Coffee/2025 Summer Campaign/Footage/"*.braw "$B/2025-06-12 Harbour Coffee/BRAW/"
ffmpeg -v error -y -f lavfi -i "sine=frequency=220:duration=4" "$B/2025-06-12 Harbour Coffee/Audio/ZOOM0001.WAV"
for i in 0101 0102 0103; do clip "$B/2025-11-03 Summit Church Christmas/Sony A7S III/C$i.MP4" -c:v libx264 -pix_fmt yuv420p; done
big "$B/2025-11-03 Summit Church Christmas/Sony A7S III/C0104.MP4" 6g

# Drive 3: old projects
C="$D/WULFE_OLD_PROJECTS"
mkdir -p "$C/2023/Riverbend Dental/Website Photos" "$C/2023/Riverbend Dental/Ads" "$C/2024/Kestrel Brewing/Social"
for i in 01 02 03 04 05; do still "$C/2023/Riverbend Dental/Website Photos/RD_$i.jpg"; done
clip "$C/2023/Riverbend Dental/Ads/Riverbend 6s bumper.mp4" -c:v libx264 -pix_fmt yuv420p
for i in 1 2 3; do still "$C/2024/Kestrel Brewing/Social/KB_post_$i.jpg"; done
cp "$A/Clients/Kestrel Brewing/Launch Video/Graphics/Kestrel logo lockup.png" "$C/2024/Kestrel Brewing/Social/"
big "$C/2023/Riverbend Dental/Riverbend archive.zip" 12g


# A camera card to check: two clips already backed up, one renamed copy, one new clip.
K="$ROOT/card/PRIVATE/M4ROOT/CLIP"
mkdir -p "$K"
cp "$B/2025-11-03 Summit Church Christmas/Sony A7S III/C0101.MP4" "$K/C0101.MP4"
cp "$B/2025-11-03 Summit Church Christmas/Sony A7S III/C0102.MP4" "$K/C0102.MP4"
cp "$B/2025-11-03 Summit Church Christmas/Sony A7S III/C0103.MP4" "$K/C0003.MP4"
cp "$A/Clients/Harbour Coffee/2025 Summer Campaign/Stills/HC_Summer_01.jpg" "$K/../THMBNL_0001.JPG"
clip "$K/C0105.MP4" -c:v libx264 -pix_fmt yuv420p
echo "Demo card ready in $ROOT/card"
