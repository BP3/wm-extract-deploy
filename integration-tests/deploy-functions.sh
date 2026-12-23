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

CLIENT_ID=zeebe
CLIENT_SECRET=zecret
# The user deploy-basic-8.8-compose.yaml creates, for the stack with 8.8's own identity (CLUSTER_AUTH=basic)
CLUSTER_USER=wmed
CLUSTER_USER_PASSWORD=wmed-secret
OPERATE_HOST=localhost
OPERATE_PORT=8081
# Zeebe's Elasticsearch exporter writes a record for each deployment and each deployed form. On the 8.7 stack nothing
# else shows forms (Operate doesn't handle them, and Zeebe's /v2 query endpoints don't exist yet), so the tests read
# these records. They're the exporter's internal records, not a public API: move to the /v2 API with Camunda 8.8+.
ELASTIC_URL=http://localhost:9200

# Load reusable core functions
. $TESTSDIR/core-functions.sh

# How the tests authenticate to the deploy stack: test-runner.sh sets CLUSTER_AUTH from the compose file. With oidc
# (the 8.7 stack and the 8.8 one with Keycloak) WMED and the checks use a token from Keycloak; with basic (the 8.8 stack
# with its own identity) they use the cluster's user, and there's no Keycloak to ask
CLUSTER_AUTH=${CLUSTER_AUTH:-oidc}
if [ "$CLUSTER_AUTH" = "basic" ]; then
  get_access_token () {
    access_token=
  }
fi

# Usage: curl ... -H "`cluster_auth_header`" ...
# The Authorization header for Operate's v1 API and the REST API. With oidc, call get_access_token first
cluster_auth_header () {
  if [ "$CLUSTER_AUTH" = "basic" ]; then
    echo "Authorization: Basic `printf '%s' "$CLUSTER_USER:$CLUSTER_USER_PASSWORD" | base64`"
  else
    echo "Authorization: Bearer ${access_token}"
  fi
}

# Usage: run_wmed_secured_deploy <work dir> <<EOF
#          VAR=value
#          ...
#        EOF
# Runs WMED deploy, as run_wmed does, against the deploy stack's Zeebe, which has authentication and TLS on. It adds
# the settings a secured self-managed cluster needs to those on stdin, which come after them and so win, and copies
# the stack's certificate into the work dir for WMED to trust. Returns WMED's exit code. The credentials follow
# CLUSTER_AUTH: OAuth settings for Keycloak (oidc), or CLUSTER_USERNAME and CLUSTER_PASSWORD (basic, #146).
#
# It takes no mode, as the settings are for Zeebe and only deploy uses them (extract and deploy templates talk to Web
# Modeler). run_wmed stays without them, for the extract tests (the extract stack has no Zeebe) and for
# deploy-without-credentials.sh, which needs a deploy with none.
#
# Two of the settings are for the test stack only. GRPC_DEFAULT_SSL_ROOTS_FILE_PATH makes gRPC trust the self-signed
# certificate; a cluster with a certificate from a private CA would need it too. OAUTHLIB_INSECURE_TRANSPORT lets WMED
# get its token from Keycloak over http, which oauthlib otherwise refuses. The path is relative to the work dir, which
# is WMED's working directory in both image and local mode.
run_wmed_secured_deploy () {
  cp $TESTSDIR/tls/zeebe.crt "$1/zeebe-ca.pem"
  {
    echo CLUSTER_HOST=localhost
    echo GRPC_DEFAULT_SSL_ROOTS_FILE_PATH=zeebe-ca.pem
    if [ "$CLUSTER_AUTH" = "basic" ]; then
      cat <<SETTINGS
CLUSTER_USERNAME=$CLUSTER_USER
CLUSTER_PASSWORD=$CLUSTER_USER_PASSWORD
SETTINGS
    else
      cat <<SETTINGS
OAUTH2_CLIENT_ID=$CLIENT_ID
OAUTH2_CLIENT_SECRET=$CLIENT_SECRET
OAUTH2_TOKEN_URL=http://localhost:18080/auth/realms/camunda-platform/protocol/openid-connect/token
OAUTH2_AUDIENCE=zeebe-api
OAUTHLIB_INSECURE_TRANSPORT=1
SETTINGS
    fi
    cat
  } | run_wmed "$1" deploy
}

search_process_definitions_by_bpmn_id () {
  id=$1
  body="{\"filter\": {\"bpmnProcessId\": \"$id\" }, \"size\": 1, \"sort\": [{\"field\": \"version\", \"order\": \"DESC\" }] }"

  response=$(curl -s -H "$APP_JSON_HDR" -H "`cluster_auth_header`" \
        --data "$body" \
          -X POST http://$OPERATE_HOST:$OPERATE_PORT/v1/process-definitions/search)
}

# Usage: wait_for_process_definition <bpmnProcessId> <version>
# Operate only shows a deployment once it has imported it from Zeebe (about 6 seconds after the deploy when tested),
# so keep searching until the latest version is the one expected, or fail after OPERATE_WAIT_SECONDS.
# Leaves the last search result in $response, as search_process_definitions_by_bpmn_id does.
wait_for_process_definition () {
  wait_id=$1
  wait_version=$2
  wait_limit=${OPERATE_WAIT_SECONDS:-60}
  waited=0

  while true; do
    search_process_definitions_by_bpmn_id "$wait_id"
    if [ "$(echo "$response" | jq '.items[0].version')" = "$wait_version" ]; then
      echo "Process '$wait_id' version $wait_version found in Operate after ${waited}s"
      return 0
    fi
    if [ $waited -ge $wait_limit ]; then
      echo "Process '$wait_id' version $wait_version not found in Operate after ${wait_limit}s. Last response: $response"
      exit 1
    fi
    sleep 2
    waited=$((waited + 2))
  done
}

get_process_definition_xml_by_key() {
  key=$1

  response=$(curl -s -H "$APP_JSON_HDR" -H "`cluster_auth_header`" \
            -X GET http://$OPERATE_HOST:$OPERATE_PORT/v1/process-definitions/$key/xml)
}

search_decision_definitions_by_decision_id () {
  id=$1
  body="{\"filter\": {\"decisionId\": \"$id\" }, \"size\": 1, \"sort\": [{\"field\": \"version\", \"order\": \"DESC\" }] }"

  response=$(curl -s -H "$APP_JSON_HDR" -H "`cluster_auth_header`" \
        --data "$body" \
          -X POST http://$OPERATE_HOST:$OPERATE_PORT/v1/decision-definitions/search)
}

# Usage: wait_for_decision_definition <decisionId> <version>
# As wait_for_process_definition, for a DMN decision. Leaves the last search result in $response.
wait_for_decision_definition () {
  wait_id=$1
  wait_version=$2
  wait_limit=${OPERATE_WAIT_SECONDS:-60}
  waited=0

  while true; do
    search_decision_definitions_by_decision_id "$wait_id"
    if [ "$(echo "$response" | jq '.items[0].version')" = "$wait_version" ]; then
      echo "Decision '$wait_id' version $wait_version found in Operate after ${waited}s"
      return 0
    fi
    if [ $waited -ge $wait_limit ]; then
      echo "Decision '$wait_id' version $wait_version not found in Operate after ${wait_limit}s. Last response: $response"
      exit 1
    fi
    sleep 2
    waited=$((waited + 2))
  done
}

# Usage: get_drd_xml_by_key <decisionRequirementsKey>
# The deployed DMN file (its decision requirements graph) as Operate returns it, in $response
get_drd_xml_by_key () {
  key=$1

  response=$(curl -s -H "$APP_JSON_HDR" -H "`cluster_auth_header`" \
            -X GET http://$OPERATE_HOST:$OPERATE_PORT/v1/drd/$key/xml)
}

# Usage: search_forms_by_form_id <formId>
# The exporter's record for the latest deployed version of the form, in $response
search_forms_by_form_id () {
  id=$1
  body="{\"query\": {\"bool\": {\"filter\": [{\"term\": {\"intent\": \"CREATED\"}}, {\"term\": {\"value.formId\": \"$id\"}}]}}, \"size\": 1, \"sort\": [{\"value.version\": \"desc\"}] }"

  response=$(curl -s -H "$APP_JSON_HDR" --data "$body" -X POST "$ELASTIC_URL/zeebe-record_form_*/_search")
}

# Usage: wait_for_form <formId> <version>
# As wait_for_process_definition, for a form, which the exporter shows a few seconds after the deploy. Leaves the
# last search result in $response; the form's content is in .hits.hits[0]._source.value.resource, in base64.
wait_for_form () {
  wait_id=$1
  wait_version=$2
  wait_limit=${OPERATE_WAIT_SECONDS:-60}
  waited=0

  while true; do
    search_forms_by_form_id "$wait_id"
    if [ "$(echo "$response" | jq '.hits.hits[0]._source.value.version')" = "$wait_version" ]; then
      echo "Form '$wait_id' version $wait_version found in Elasticsearch after ${waited}s"
      return 0
    fi
    if [ $waited -ge $wait_limit ]; then
      echo "Form '$wait_id' version $wait_version not found in Elasticsearch after ${wait_limit}s. Last response: $response"
      exit 1
    fi
    sleep 2
    waited=$((waited + 2))
  done
}

# Usage: get_latest_deployment_with_process <bpmnProcessId>
# The exporter's record for the latest deployment that included the process, in $response. Its value lists what was
# deployed: processesMetadata, decisionsMetadata, decisionRequirementsMetadata and formMetadata, each with
# resourceName, version and duplicate.
get_latest_deployment_with_process () {
  id=$1
  body="{\"query\": {\"bool\": {\"filter\": [{\"term\": {\"intent\": \"CREATED\"}}, {\"term\": {\"value.processesMetadata.bpmnProcessId\": \"$id\"}}]}}, \"size\": 1, \"sort\": [{\"key\": \"desc\"}] }"

  response=$(curl -s -H "$APP_JSON_HDR" --data "$body" -X POST "$ELASTIC_URL/zeebe-record_deployment_*/_search")
}

# Usage: latest_deployment_key_with_process <bpmnProcessId>
# Prints the key of the latest deployment that included the process, or 0 if there is none. A test notes this before
# deploying and then waits for a newer deployment, so it can only pass on its own deployment, even on a stack that
# wasn't empty (test-runner.sh starts each test on an empty one).
latest_deployment_key_with_process () {
  get_latest_deployment_with_process "$1"
  echo "$response" | jq '.hits.hits[0]._source.key // 0'
}

# Usage: wait_for_deployment_with_process <bpmnProcessId> <key before the deploy>
# Waits until the exporter shows a deployment that included the process and is newer than the given key, so the checks
# are on this test's deployment, not an earlier one. Leaves its record in $response.
wait_for_deployment_with_process () {
  wait_id=$1
  wait_after=$2
  wait_limit=${OPERATE_WAIT_SECONDS:-60}
  waited=0

  while true; do
    get_latest_deployment_with_process "$wait_id"
    if [ "$(echo "$response" | jq --argjson after "$wait_after" '(.hits.hits[0]._source.key // 0) > $after')" = "true" ]; then
      echo "Deployment with process '$wait_id' found in Elasticsearch after ${waited}s"
      return 0
    fi
    if [ $waited -ge $wait_limit ]; then
      echo "No deployment with process '$wait_id' newer than key $wait_after after ${wait_limit}s. Last response: $response"
      exit 1
    fi
    sleep 2
    waited=$((waited + 2))
  done
}
