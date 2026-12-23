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

# Usage: integration-tests/check-sbom.sh <image>
# Checks the image's 'sbom' mode (#151): it prints SPDX JSON, and nothing else, that lists the pip packages pinned in
# requirements.txt at their versions, and the Alpine packages the Dockerfile adds. Needs no compose stack. Run from
# the repository root.

image=$1
if [ -z "$image" ]; then
  echo "Usage: $0 <image>"
  exit 1
fi

sbom=`mktemp`
trap 'rm -f $sbom' EXIT
if ! docker run --rm "$image" sbom > $sbom; then
  echo "The image's sbom mode failed:"
  cat $sbom
  exit 1
fi

if ! jq -e '.spdxVersion | startswith("SPDX-")' $sbom > /dev/null; then
  echo "The sbom mode didn't print an SPDX JSON document"
  exit 1
fi

failed=false
# Usage: expect_package <name> [version]
expect_package () {
  if jq -e --arg name "$1" --arg version "${2:-}" \
      'any(.packages[]; (.name | ascii_downcase) == ($name | ascii_downcase) and ($version == "" or .versionInfo == $version))' \
      $sbom > /dev/null; then
    echo "SBOM lists $1 ${2:-}"
  else
    echo "SBOM doesn't list $1 ${2:-}"
    failed=true
  fi
}

# The pinned pip packages, at their pinned versions
for requirement in `grep -E '^[A-Za-z0-9_.-]+==' requirements.txt`; do
  expect_package "${requirement%%==*}" "${requirement#*==}"
done
# The Alpine packages the Dockerfile adds, and Python itself
expect_package git
expect_package openssh
expect_package python

if [ "$failed" = "true" ]; then
  exit 1
fi
echo "SBOM has `jq '.packages | length' $sbom` packages"
