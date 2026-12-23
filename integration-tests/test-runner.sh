#!/bin/sh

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

if [ "$TESTSDIR" = "" ]; then
  TESTSDIR=`dirname $0`
fi
# Usage: test-runner.sh <image tag> <compose file>
# With WMED_RUN=local the tests run WMED from this checkout instead of the image, and the image tag isn't used
# (see run_wmed in core-functions.sh). Adding WMED_COVERAGE=true measures the coverage of WMED's Python code, and
# reports it at the end. The data accumulates in integration-tests/coverage/ across runs, so running both suites gives
# their combined coverage; delete that folder to start again.
IMAGE_NAME=ghcr.io/bp3/wm-extract-deploy
IMAGE_REF=$1
composeFile=$2

# The Camunda 8.8 stacks' compose files (*-8.8-compose.yaml) read their versions from .env-8.8, the 8.7 ones from .env
case $composeFile in
  *-8.8-compose.yaml) envFile=.env-8.8 ;;
  *) envFile=.env ;;
esac

# How the deploy tests authenticate to the cluster: with a token from Keycloak (oidc), or, on the 8.8 stack with its
# own identity (deploy-basic-8.8-compose.yaml), with a username and password (basic). Passed on to the tests, whose
# helpers (deploy-functions.sh) read it
case $composeFile in
  deploy-basic*-compose.yaml) CLUSTER_AUTH=basic ;;
  *) CLUSTER_AUTH=oidc ;;
esac
export CLUSTER_AUTH

if [ "$WMED_COVERAGE" = "true" ] && [ "${WMED_RUN:-image}" != "local" ]; then
  echo "WMED_COVERAGE=true only works with WMED_RUN=local"
  exit 1
fi
WMED_COVERAGE_DIR=`cd $TESTSDIR && pwd`/coverage
export WMED_COVERAGE_DIR

if [ "${WMED_RUN:-image}" = "local" ]; then
  echo "Running WMED from this checkout (WMED_RUN=local), not from an image"
  if [ "$WMED_COVERAGE" = "true" ]; then
    mkdir -p "$WMED_COVERAGE_DIR"
  fi
else
  # Want to make sure that we have the image we are supposed to be working with
  image=`docker images --format "{{.ID}} \t{{.Repository}} \t{{.Tag}}" --filter=reference="$IMAGE_NAME:$IMAGE_REF" | wc -l`
  if [ $(( image )) -ne 1 ]; then
    echo "Image $IMAGE_NAME:$IMAGE_REF not found, so pull it from registry"
    if ! docker pull $IMAGE_NAME:$IMAGE_REF; then
      echo "Image $IMAGE_NAME:$IMAGE_REF not found in registry, so exit!"
      exit 1
    fi
  else
    echo "Docker image $IMAGE_NAME:$IMAGE_REF found"
  fi
fi

testStatus='Success'
docker_tty_opts=-i

# How long to wait for the compose stack's services to respond before giving up
STACK_WAIT_SECONDS=${STACK_WAIT_SECONDS:-300}
TOKEN_URL=http://localhost:18080/auth/realms/camunda-platform/protocol/openid-connect/token

# Usage: get_token <client id> <client secret>
# Prints an access token from Keycloak, and fails if there isn't one yet
get_token () {
  curl -s -X POST $TOKEN_URL \
    --data-urlencode "client_id=$1" --data-urlencode "client_secret=$2" \
    --data-urlencode 'grant_type=client_credentials' | jq -re '.access_token'
}

# Usage: cluster_auth_header
# Prints the Authorization header for the deploy stack's REST and Operate APIs, as CLUSTER_AUTH says, and fails if
# there's no token yet. The basic user is the one deploy-basic-8.8-compose.yaml creates
cluster_auth_header () {
  if [ "$CLUSTER_AUTH" = "basic" ]; then
    echo "Authorization: Basic `printf '%s' 'wmed:wmed-secret' | base64`"
  else
    token=`get_token zeebe zecret` || return 1
    echo "Authorization: Bearer $token"
  fi
}

# Zeebe reports ready before its gateway knows a leader for each partition, and a deploy in that gap is rejected with
# "partition 1 is currently INACTIVE with no leader". So also wait until the gateway's topology (REST, which needs a
# token, as the deploy stack's Zeebe has authentication on) shows a healthy leader for every partition
zeebe_ready () {
  curl -sf http://localhost:9600/actuator/health/readiness > /dev/null &&
  auth=`cluster_auth_header` &&
  curl -sf -H "$auth" http://localhost:8088/v2/topology | jq -e '
    .partitionsCount as $count
    | [.brokers[].partitions[] | select(.role == "leader" and .health == "healthy") | .partitionId] | unique
    | $count > 0 and length == $count'
}

operate_ready () {
  auth=`cluster_auth_header` || return 1
  curl -sf -H "$auth" -H "Content-Type: application/json" --data '{}' \
    -X POST http://localhost:8081/v1/process-definitions/search
}

web_modeler_ready () {
  token=`get_token wmed wmed` || return 1
  curl -sf -H "Authorization: Bearer $token" http://localhost:8070/api/v1/info
}

# Usage: wait_for <description> <command> [args...]
# Runs the command every 5 seconds until it succeeds, or fails after STACK_WAIT_SECONDS
wait_for () {
  description=$1
  shift
  waited=0
  until "$@" > /dev/null 2>&1; do
    if [ $waited -ge $STACK_WAIT_SECONDS ]; then
      echo "Timed out after ${STACK_WAIT_SECONDS}s waiting for $description"
      return 1
    fi
    sleep 5
    waited=$((waited + 5))
  done
  echo "$description is ready (after ${waited}s)"
}

# Usage: wait_for_stack <compose file>
# Waits until the services the tests use respond, rather than sleeping for a fixed time
# The deploy stacks answer on the same ports. Those with OIDC have the same Keycloak realm and client; the one with
# basic authentication has no Keycloak
wait_for_stack () {
  case $1 in
    deploy*-compose.yaml)
      if [ "$CLUSTER_AUTH" = "oidc" ]; then
        wait_for "Keycloak (zeebe client)" get_token zeebe zecret || return 1
      fi
      wait_for "Zeebe" zeebe_ready &&
      wait_for "Operate" operate_ready
      ;;
    *)
      wait_for "Keycloak (wmed client)" get_token wmed wmed &&
      wait_for "Web Modeler REST API" curl -sf http://localhost:8091/health/readiness &&
      wait_for "Web Modeler API" web_modeler_ready
      ;;
  esac
}

# Usage: stack_down <compose file>
# Stops the stack and removes its volumes, so no test sees the deployments, processes or exporter records of an earlier
# test or run (#117). Each test starts on an empty stack, as on CI's fresh runners.
stack_down () {
  docker compose --env-file $envFile -f $1 down -v
}

#
# This function will run a single test. It runs the actual test in a new shell.
# Each test enables "set -e" itself, and we also pass -e here as a backstop for any test that forgets to.
# So if it fails for any reason then it will cause the shell to terminate and
# return back here where we can run 'docker compose down' to tidy everything up
# Longer-term it probably makes sense to make this function accept an array of tests
# which can all be run in the same docker compose session
#

run_test () {
  # The Compose plugin ('docker compose'), not the standalone 'docker-compose' command, which current GitHub runners
  # don't have: on Ubuntu 26.04 the docker-compose package only provides the plugin
  # Start from an empty stack, even if one was left running or a run was interrupted before its teardown
  stack_down $1
  docker compose --env-file $envFile -f $1 up -d
  echo "Waiting for the compose stack to be ready (up to ${STACK_WAIT_SECONDS}s for each service) ..."
  if ! wait_for_stack $1; then
    echo "Test '$2' not run: the compose stack wasn't ready"
    testStatus='Failure'
    stack_down $1
    return
  fi

  echo "Running test $2"

  TESTSDIR=$TESTSDIR DOCKER_TTY_OPTS=$docker_tty_opts /bin/sh -e -x $TESTSDIR/tests/$2 $IMAGE_REF

  rc=$?
  if [ $rc -ne 0 ]; then
    echo "Test '$2' completed with an error (exit code '$rc')"
    testStatus='Failure'
  else
    echo "Test '$2' completed successfully (exit code '$rc')"
  fi

  # Kind of want a "finally" section to execute this in - it always has to happen
  stack_down $1
}

# The tests run on each version's stack: extract*.sh on extract-compose.yaml (8.7), deploy*.sh on deploy-compose.yaml
# (8.7), deploy-8.8-compose.yaml (8.8 with OIDC) and deploy-basic-8.8-compose.yaml (8.8 with its own identity)
if [ $composeFile = "extract-compose.yaml" ]; then
  # A for loop rather than 'ls | while read': the piped loop runs in a subshell, so testStatus set by run_test was lost
  for tst in `'ls' -1S $TESTSDIR/tests/extract*.sh`; do
    next_tst=`basename $tst`
    run_test $composeFile $next_tst
  done

fi

if [ $composeFile = "deploy-compose.yaml" ] || [ $composeFile = "deploy-8.8-compose.yaml" ] ||
   [ $composeFile = "deploy-basic-8.8-compose.yaml" ]; then
  # A for loop rather than 'ls | while read': the piped loop runs in a subshell, so testStatus set by run_test was lost
  for tst in `'ls' -1S $TESTSDIR/tests/deploy*.sh`; do
    next_tst=`basename $tst`
    run_test $composeFile $next_tst
  done
fi

# Combine this run's coverage data with any from earlier runs, and report it
if [ "$WMED_COVERAGE" = "true" ]; then
  coverage_cfg=$TESTSDIR/coverage.cfg
  python -m coverage combine --append --quiet --rcfile=$coverage_cfg &&
    echo "Coverage of WMED's Python code (all runs since $WMED_COVERAGE_DIR was created):" &&
    python -m coverage report --rcfile=$coverage_cfg &&
    python -m coverage html --quiet --rcfile=$coverage_cfg &&
    echo "HTML report: $WMED_COVERAGE_DIR/html/index.html"
fi

# See if ANY of the tests failed
if [ "$testStatus" = "Success" ]; then
  rc=0
else
  rc=1
fi

exit $rc
