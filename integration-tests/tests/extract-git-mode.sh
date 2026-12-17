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

############################################################################
#
# Extract in git mode commits and pushes what it extracted into MODEL_PATH, in subfolders too, and deletes files that
# were extracted before and are gone from Web Modeler, in subfolders too. It leaves the repository's own files outside
# MODEL_PATH alone.
#
# In 2.3.3 the shell expanded the git rm and git add patterns. With a model directly in MODEL_PATH, a model deleted
# in a subfolder stayed in git; and git add matched files in the current folder rather than MODEL_PATH, so here it
# would have committed other.bpmn again and none of the extracted files.
#
# The push goes to a bare repository in the work dir. WMED builds an https URL from the CICD_* settings, so a git
# config file (GIT_CONFIG_GLOBAL, which WMED's setupGit also writes to) points that URL at the bare repository.
#
############################################################################

TESTNAME=`basename $0 .sh`
IMAGE_NAME=ghcr.io/bp3/wm-extract-deploy
IMAGE_REF=$1

# Stop at the first failing command
set -e

# Load reusable extract functions
. $TESTSDIR/extract-functions.sh

WORK=$TESTSDIR/$TESTNAME
REPO_URL=https://gitlab-ci-token:test-token@gitlab.com/test/models.git

_setup () {
  # Make sure everything is clean before we start
  if [ -d $WORK ]; then
    rm -rf $WORK
  fi

  get_network_id
  echo "Network Id: $network_id"
}

_teardown () {
  :
}

# Git on the host, with the test's identity, and without the user's own git config
host_git () {
  GIT_CONFIG_GLOBAL=/dev/null git -c user.name=Test -c user.email=test@example.com -c commit.gpgsign=false "$@"
}

Given () {
  echo "$TESTNAME: Given"

  get_access_token

  # In Web Modeler:
  #   process.bpmn
  #   Folder1/process1.bpmn
  create_project "Project"
  create_file process $project_id files/process.bpmn bpmn
  create_folder Folder1 $project_id
  create_file process1 $project_id files/process.bpmn bpmn $folder_id

  # The repository, as an earlier extract left it, with files of its own outside MODEL_PATH (models):
  #   README.md, other.bpmn                            the repository's own, to be left alone
  #   models/old.bpmn, models/Folder1/old.bpmn         extracted before, and since deleted in Web Modeler
  mkdir -p $WORK/models/Folder1
  echo "# The repository's own README" > $WORK/README.md
  cp files/process.bpmn $WORK/other.bpmn
  cp files/process.bpmn $WORK/models/old.bpmn
  cp files/process.bpmn $WORK/models/Folder1/old.bpmn
  host_git -C $WORK init -q -b main
  host_git -C $WORK add -A
  host_git -C $WORK commit -q -m "Before the extract"

  # The remote, and the config that sends WMED's push there. The remote isn't part of the repository
  host_git init -q --bare $WORK/remote.git
  echo "remote.git" >> $WORK/.git/info/exclude
  echo "gitconfig" >> $WORK/.git/info/exclude
  host_git -C $WORK push -q ./remote.git main
  printf '[url "remote.git"]\n\tinsteadOf = %s\n' "$REPO_URL" > $WORK/gitconfig

  # WMED runs as another user in the image, so let it write to the repository
  chmod -R a+rwX $WORK
}

When () {
  echo "$TESTNAME: When"

  rc=0
  run_wmed $WORK extract <<EOF || rc=$?
GIT_CONFIG_GLOBAL=gitconfig
CICD_ACCESS_TOKEN=test-token
CICD_REPOSITORY_PATH=test/models
GIT_USERNAME=WMED
GIT_USER_EMAIL=wmed@example.com
OAUTH2_CLIENT_ID=wmed
OAUTH2_CLIENT_SECRET=wmed
OAUTH2_TOKEN_URL=http://localhost:18080/auth/realms/camunda-platform/protocol/openid-connect/token
CAMUNDA_WM_PROJECT=$project_id
CAMUNDA_WM_HOST=localhost:8070
MODEL_PATH=models
LOG_LEVEL=DEBUG
EOF
}

Then () {
  echo "$TESTNAME: Then"

  assert_success "$rc" "WMED extract"

  # What was pushed: the extracted files, in the subfolder too, and config.yml; the earlier extract's deleted files
  # gone, in the subfolder too; the repository's own files still there
  pushed=$(host_git --git-dir=$WORK/remote.git ls-tree -r --name-only main | sort | tr '\n' ' ')
  assert_equals "$pushed" "README.md config.yml models/Folder1/process1.bpmn models/process.bpmn other.bpmn "

  # The repository's own files are unchanged
  assert_equals "$(host_git --git-dir=$WORK/remote.git show main:README.md)" "# The repository's own README"
  host_git --git-dir=$WORK/remote.git show main:other.bpmn > $WORK/pushed-other.bpmn
  assert_same_file $WORK/pushed-other.bpmn files/process.bpmn

  # One new commit, WMED's
  assert_equals "$(host_git --git-dir=$WORK/remote.git rev-list --count main)" "2"
  assert_equals "$(host_git --git-dir=$WORK/remote.git log -1 --format=%an main)" "WMED"
}

############################################################################
# So, the actual test is

_setup

  Given
  When
  Then

_teardown
