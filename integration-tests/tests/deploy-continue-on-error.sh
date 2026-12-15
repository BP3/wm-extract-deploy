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
# What CONTINUE_ON_ERROR does today (#100). docs/direction.md plans to replace it, so this pins its current
# behaviour until the replacement modes exist, rather than saying it's right:
#
#   - WMED deploys each file in its own deployment, instead of all of them in one.
#   - A file that Zeebe rejects is logged, and the other files are still deployed: a partial deploy.
#   - WMED exits with 0, even though a file failed.
#
# deploy-failures.sh deploys the same files without CONTINUE_ON_ERROR, where nothing is deployed and WMED exits with 3.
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

  #   good.bpmn     a valid process, Process_Good
  #   broken.bpmn   a service task without a job type, which Zeebe rejects
  mkdir -p $WORK/models
  cp $MODELS/good.bpmn $MODELS/broken.bpmn $WORK/models

  get_access_token
}

When () {
  echo "$TESTNAME: When"

  # The log stays out of the work folder, as in image mode run_wmed copies the container's copy of the work folder
  # back over it after the run. LOG_LEVEL is left at its default (ERROR), to show what a user sees by default
  rc=0
  run_wmed $WORK deploy > "$LOG" 2>&1 <<EOF || rc=$?
NO_GIT=true
CLUSTER_HOST=localhost
MODEL_PATH=./models
CONTINUE_ON_ERROR=true
EOF
  cat "$LOG"
  echo "WMED exited with $rc"
}

Then () {
  echo "$TESTNAME: Then"

  # WMED exits with 0, although a file failed
  assert_success "$rc" "WMED deploy with CONTINUE_ON_ERROR"

  # The rejected file is logged, by name
  if ! grep -q -F "broken.bpmn COULD NOT BE DEPLOYED" "$LOG"; then
    echo "Expected WMED to log that broken.bpmn could not be deployed"
    exit 1
  fi

  # The valid file was deployed anyway, at version 1, in a deployment of its own: it holds Process_Good and nothing
  # else. Without CONTINUE_ON_ERROR, the two files would go in one deployment and Zeebe would reject both
  wait_for_deployment_with_process "Process_Good" 0
  processes=$(echo "$response" | jq -c '[.hits.hits[0]._source.value.processesMetadata[].bpmnProcessId]')
  assert_equals "$processes" '["Process_Good"]'
  wait_for_process_definition "Process_Good" 1

  # The broken process wasn't deployed
  get_latest_deployment_with_process "Process_Broken"
  broken=$(echo "$response" | jq '.hits.total.value')
  assert_equals "$broken" "0"
}

############################################################################
# So, the actual test is

_setup

  Given
  When
  Then

_teardown
