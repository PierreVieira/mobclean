#!/bin/bash
# Draws the app icon's PNGs from the logo (Mobclean/Views/AppLogo.swift) into the asset catalog.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -parse-as-library -o "$tmp/app-icon" Mobclean/Views/AppLogo.swift scripts/app-icon.swift
"$tmp/app-icon" Mobclean/Assets.xcassets/AppIcon.appiconset
