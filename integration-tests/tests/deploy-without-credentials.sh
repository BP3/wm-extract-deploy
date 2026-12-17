#!/bin/sh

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
#
# Deploying to a secured cluster without credentials (#100). The deploy stack's Zeebe has authentication and TLS on.
# Without OAuth settings WMED opens a plaintext connection, which the TLS gateway closes before authentication is even
# checked. So WMED reports the gateway as UNAVAILABLE ("Socket closed") and exits with 3, as for a gateway it can't
# reach, rather than saying that credentials are missing. This pins that, rather than saying it's right.
#
# The test follows the template of the other tests:
#
#     _setup
#
#     Given
#     When
#     Then
#
#     _teardown
#
############################################################################

TESTNAME=`basename $0 .sh`
IMAGE_NAME=ghcr.io/bp3/wm-extract-deploy
IMAGE_REF=$1

# Stop at the first failing command
set -e

# Load reusable deploy functions
. $TESTSDIR/deploy-functions.sh

MODELS=files/invalid-model
WORK=$TESTSDIR/$TESTNAME/work
LOG=$TESTSDIR/$TESTNAME/deploy.log

_setup () {
  # Make sure everything is clean before we start
  if [ -d $TESTSDIR/$TESTNAME ]; then
    rm -rf $TESTSDIR/$TESTNAME
  fi
}

_teardown () {
  :
}

Given () {
  echo "$TESTNAME: Given"

  mkdir -p $WORK/models
  cp $MODELS/good.bpmn $WORK/models

  get_access_token
}

When () {
  echo "$TESTNAME: When"

  # run_wmed, not run_wmed_secured_deploy, so WMED gets no OAuth settings. The log stays out of the work folder, as in
  # image mode run_wmed copies the container's copy of the work folder back over it after the run
  rc=0
  run_wmed $WORK deploy > "$LOG" 2>&1 <<SETTINGS || rc=$?
NO_GIT=true
CLUSTER_HOST=localhost
MODEL_PATH=./models
SETTINGS
  cat "$LOG"
  echo "WMED exited with $rc"
}

Then () {
  echo "$TESTNAME: Then"

  # Exit code 3, with the gateway reported as unavailable
  assert_equals "$rc" "3"
  if ! grep -q -F "StatusCode.UNAVAILABLE" "$LOG"; then
    echo "Expected WMED's output to report the gateway as UNAVAILABLE"
    exit 1
  fi

  # Nothing was deployed
  get_latest_deployment_with_process "Process_Good"
  deployments=$(echo "$response" | jq '.hits.total.value')
  assert_equals "$deployments" "0"
}

############################################################################
# So, the actual test is

_setup

  Given
  When
  Then

_teardown
