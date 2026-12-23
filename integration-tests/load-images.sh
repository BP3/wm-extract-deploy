#!/bin/sh -e

############################################################################
#
# Licensed Materials - Property of BP3
#
# Web Modeler Extract Deploy (WMED)
#
# Copyright © BP3 Global Inc. 2025. All Rights Reserved.
# This software is subject to copyright protection under
# the laws of the United States and other countries.
#
############################################################################

# Usage: pull_images <env file> <compose file>...
# Pulls the images the compose files use, with the versions in the env file. Each env file is read in a subshell, as
# .env and .env-8.8 set the same variables to different versions
pull_images () (
  envFile=$1
  shift
  echo "Loading environment variables from $envFile"
  . ./$envFile

  cat "$@" | grep -v '^ *#' | grep 'image:' | sort -u | while read imageLine; do
    imgRef=`echo $imageLine | cut -d' ' -f2`
    # Use eval to de-reference the version EnvVar
    image=`eval echo "$imgRef"`
    echo "Pulling: $image"
    docker pull $image
  done
)

# Usage: integration-tests/load-images.sh [compose file]...
# Pulls the images of the compose files given, or of every compose file. CI's integration jobs each run one stack, so
# each pulls only that stack's images.
if [ $# -gt 0 ]; then
  files="$*"
else
  files=`ls *-compose.yaml`
fi

# The 8.7 compose files read their versions from .env, the Camunda 8.8 ones (*-8.8-compose.yaml) from .env-8.8
compose_87=`for f in $files; do echo $f; done | grep -v -- '-8\.8-compose\.yaml$' || true`
compose_88=`for f in $files; do echo $f; done | grep -- '-8\.8-compose\.yaml$' || true`
if [ -n "$compose_87" ]; then
  pull_images .env $compose_87
fi
if [ -n "$compose_88" ]; then
  pull_images .env-8.8 $compose_88
fi
