#!/bin/sh -e

############################################################################
#
# Licensed Materials - Property of BP3
#
# Web Modeler Extract Deploy (WMED)
#
# Copyright © BP3 Global Inc. 2026. All Rights Reserved.
# This software is subject to copyright protection under
# the laws of the United States and other countries.
#
############################################################################

# Checks whether the image's base, python:X.Y.Z-alpineA.B in the Dockerfile, needs reviewing (#135).
#
# Renovate keeps the -alpineA.B suffix of the tag and never changes it, so it can't tell us when a newer Alpine is
# available, or when our Alpine stops getting new Python builds. This script asks Docker Hub, and prints a report in
# Markdown when there is something to review:
#
#   - a newer Alpine for our Python minor version
#   - a newer patch of our Python minor version that isn't built on our Alpine, so we're missing patch releases
#   - a newer Python minor version
#
# It prints nothing when the base is current, and fails if it can't read the Dockerfile or Docker Hub.
# The monthly workflow .github/workflows/check-base-image.yaml opens an issue with the report.
#
# Usage: tools/check-base-image.sh [Dockerfile]
#
# Needs curl and jq. Docker Hub's tags API needs no credentials.

DOCKERFILE=${1:-Dockerfile}
TAGS_URL="https://hub.docker.com/v2/repositories/library/python/tags?page_size=100&name=-alpine3."

current=$(sed -n 's/^FROM python:\([0-9][0-9.]*-alpine[0-9.]*\).*/\1/p' "$DOCKERFILE" | head -n 1)
if [ -z "$current" ]; then
  echo "Didn't find a 'FROM python:X.Y.Z-alpineA.B' line in $DOCKERFILE" >&2
  exit 1
fi

# Every python tag with an Alpine version in it, one per line. Docker Hub returns 100 at a time
tags=$(mktemp)
trap 'rm -f "$tags"' EXIT
url=$TAGS_URL
while [ -n "$url" ] && [ "$url" != "null" ]; do
  page=$(curl -sSf --retry 3 "$url")
  echo "$page" | jq -r '.results[].name' >> "$tags"
  url=$(echo "$page" | jq -r '.next')
done

# Only full releases, X.Y.Z-alpineA.B: not 3.15-alpine3.23, and not pre-releases such as 3.16.0a1-alpine3.23
jq -R -s -r --arg current "$current" '
  def parse: capture("^(?<py>[0-9]+\\.[0-9]+\\.[0-9]+)-alpine(?<alpine>[0-9]+\\.[0-9]+)$")
    | {tag: ., py: (.py | split(".") | map(tonumber)), alpine: (.alpine | split(".") | map(tonumber))};
  def v: map(tostring) | join(".");
  def tag(py; alpine): "python:\(py | v)-alpine\(alpine | v)";

  (split("\n") | map(select(length > 0) | parse? ) | unique_by(.tag)) as $all
  | ($current | parse) as $cur
  | ($all | map(select(.py[0:2] == $cur.py[0:2]))) as $minor
  | ($minor | map(.py) | max) as $newestPatch
  | ($minor | map(.alpine) | max) as $newestAlpineForMinor
  | ($minor | map(select(.alpine == $cur.alpine) | .py) | max) as $newestPatchOnOurs
  | ($all | map(.py[0:2]) | max) as $newestMinor
  | ($all | map(select(.py[0:2] == $newestMinor)) | map(.py) | max) as $newestMinorPatch
  | ($all | map(select(.py == $newestMinorPatch) | .alpine) | max) as $newestMinorAlpine
  | [
      (if $newestAlpineForMinor > $cur.alpine then
        "- **A newer Alpine for Python \($cur.py[0:2] | v):** Alpine \($newestAlpineForMinor | v), as `\(tag($newestPatch; $newestAlpineForMinor))`."
      else empty end),
      (if $newestPatch > $cur.py and ($newestPatchOnOurs == null or $newestPatchOnOurs < $newestPatch) then
        "- **Alpine \($cur.alpine | v) is missing Python patch releases:** the newest Python \($cur.py[0:2] | v) is \($newestPatch | v), but on Alpine \($cur.alpine | v) it stops at \($newestPatchOnOurs // $cur.py | v). Renovate only offers patches on our Alpine."
      else empty end),
      (if $newestMinor > $cur.py[0:2] then
        "- **A newer Python:** \($newestMinorPatch | v), newest on Alpine \($newestMinorAlpine | v), as `\(tag($newestMinorPatch; $newestMinorAlpine))`."
      else empty end)
    ] as $findings
  | if ($findings | length) == 0 then empty else
      ([
        "The Dockerfile is on `python:\($current)`. Renovate keeps the `-alpine\($cur.alpine | v)` suffix and never changes it, so it can'\''t offer these:",
        "",
        ($findings[]),
        "",
        "To review: choose the tag to move to, change the `FROM` line in the `Dockerfile` in a pull request, and let the integration tests check it. CI'\''s unit tests and coverage job use the same Python minor version, read from the `Dockerfile`.",
        "",
        "Opened by `.github/workflows/check-base-image.yaml`, which runs `tools/check-base-image.sh` monthly. It updates this issue while it'\''s open, and opens a new one once it'\''s closed and there'\''s something new to review."
      ] | join("\n"))
    end
' "$tags"
