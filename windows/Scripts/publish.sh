#!/bin/bash
# Publishes the Windows app as single self-contained executables:
#   dist/SideLyrics-<version>-win-x64.exe and dist/SideLyrics-<version>-win-arm64.exe
# Runs on macOS / Linux / Windows (Git Bash) with the .NET 8 SDK; the project sets
# EnableWindowsTargeting, so no Windows machine is needed to build.
set -euo pipefail
cd "$(dirname "$0")/.."
DOTNET="$(command -v dotnet || echo "$HOME/.dotnet/dotnet")"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
VERSION=$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' SideLyrics/SideLyrics.csproj)
mkdir -p dist
for rid in win-x64 win-arm64; do
  "$DOTNET" publish SideLyrics -c Release -r "$rid" -o "dist/$rid" --nologo -v quiet
  cp "dist/$rid/SideLyrics.exe" "dist/SideLyrics-$VERSION-$rid.exe"
  echo "dist/SideLyrics-$VERSION-$rid.exe"
done
