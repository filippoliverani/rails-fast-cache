#!/bin/sh
# Renders public/card.png, the share card, from card.html. Run by hand when the card's words change
# and commit the PNG: Chrome is not on Workers Builds, so the build never runs this.
set -eu
cd "$(dirname "$0")"
"${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}" --headless --disable-gpu --hide-scrollbars --force-device-scale-factor=1 --window-size=1200,630 --screenshot="$PWD/public/card.png" "file://$PWD/card.html"
