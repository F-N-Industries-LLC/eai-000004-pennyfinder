#!/bin/zsh
# Usage: frame.sh <raw screenshot> <out png> <width> <height> <title html> <sub>
# Draws a store screenshot: caption on a green ground with the raw simulator screenshot below it.
set -e
here="${0:A:h}"
q=$(python3 -I -c 'import sys,urllib.parse as u; print(u.urlencode({"img":"file://"+sys.argv[1],"title":sys.argv[2],"sub":sys.argv[3]}))' "${1:A}" "$5" "$6")
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --hide-scrollbars --allow-file-access-from-files --force-device-scale-factor=1 --window-size=$3,$4 --screenshot="${2:A}" "file://$here/frame.html?$q" >/dev/null 2>&1
sips -g pixelWidth -g pixelHeight "$2" | tail -2 | tr '\n' ' '; echo
