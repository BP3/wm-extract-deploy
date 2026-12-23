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
# Extract in git mode (#51, #79): it commits and pushes everything it extracted, whatever its type (README files
# and connector templates as well as models), in subfolders too; it deletes everything else under MODEL_PATH; it
# leaves the repository's files outside MODEL_PATH alone; and it refuses to run unless MODEL_PATH is a folder of its own.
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

# The settings for a git mode extract, followed by any given as arguments
git_mode_settings () {
  cat <<EOF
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
EOF
  for setting in "$@"; do
    echo "$setting"
  done
}

Given () {
  echo "$TESTNAME: Given"

  get_access_token

  # In Web Modeler:
  #   process.bpmn
  #   Readme.md
  #   Folder1/process1.bpmn
  #   Folder1/Readme.md
  #   Folder1/template             a connector template
  create_project "Project"
  create_file process $project_id files/process.bpmn bpmn
  create_file Readme $project_id files/Readme.md markdown
  create_folder Folder1 $project_id
  create_file process1 $project_id files/process.bpmn bpmn $folder_id
  create_file Readme $project_id files/Readme.md markdown $folder_id
  readme_id=$file_id
  create_file template $project_id files/connector-template.json connector_template $folder_id

  # The repository, as an earlier extract left it, with files of its own outside MODEL_PATH (models):
  #   README.md, docs/guide.md, other.bpmn     the repository's own, to be left alone
  #   models/old.bpmn, models/Folder1/old.md   extracted before, and since deleted in Web Modeler
  #   models/notes.txt                          not from Web Modeler, so replaced like everything under MODEL_PATH
  mkdir -p $WORK/docs $WORK/models/Folder1
  echo "# The repository's own README" > $WORK/README.md
  echo "# A guide" > $WORK/docs/guide.md
  cp files/process.bpmn $WORK/other.bpmn
  cp files/process.bpmn $WORK/models/old.bpmn
  echo "# Old" > $WORK/models/Folder1/old.md
  echo "Notes" > $WORK/models/notes.txt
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

  # Refused: MODEL_PATH not set, and MODEL_PATH at the root of the repository. The logs go outside the work dir,
  # because in image mode run_wmed copies the container's copy of the work dir back over it afterwards
  unset_log=`mktemp`
  root_log=`mktemp`
  rc_unset=0
  git_mode_settings | run_wmed $WORK extract > $unset_log 2>&1 || rc_unset=$?
  cat $unset_log
  rc_root=0
  git_mode_settings MODEL_PATH=. | run_wmed $WORK extract > $root_log 2>&1 || rc_root=$?
  cat $root_log

  # Extracted into models
  rc=0
  git_mode_settings MODEL_PATH=models LOG_LEVEL=DEBUG | run_wmed $WORK extract || rc=$?
}

Then () {
  echo "$TESTNAME: Then"

  assert_equals "$rc_unset" "2"
  grep -q "MODEL_PATH must be set" $unset_log
  assert_equals "$rc_root" "2"
  grep -q "is the root of the git repository" $root_log
  rm -f $unset_log $root_log

  assert_success "$rc" "WMED extract"

  # What was pushed: everything extracted, whatever its type and subfolders included, and config.yml; everything else
  # under MODEL_PATH gone; the repository's own files outside it still there
  pushed=$(host_git --git-dir=$WORK/remote.git ls-tree -r --name-only main | sort | tr '\n' ' ')
  assert_equals "$pushed" "README.md config.yml docs/guide.md models/Folder1/Readme.md models/Folder1/process1.bpmn models/Folder1/template.json models/Readme.md models/process.bpmn other.bpmn "

  # The repository's own README is unchanged, and the extracted ones have Web Modeler's content. That's compared with
  # what Web Modeler holds rather than files/Readme.md, because create_file doesn't upload a Markdown file's newlines.
  # The copies go outside the work dir, which is a git repository: left there, an IDE lists them as untracked files
  assert_equals "$(host_git --git-dir=$WORK/remote.git show main:README.md)" "# The repository's own README"
  readmes=`mktemp -d`
  get_access_token
  curl -s -H "Authorization: Bearer ${access_token}" http://$WM_HOST:$WM_PORT/api/v1/files/$readme_id |
    jq -j '.content' > $readmes/wm-readme.md
  host_git --git-dir=$WORK/remote.git show main:models/Folder1/Readme.md > $readmes/pushed-readme.md
  assert_same_file $readmes/pushed-readme.md $readmes/wm-readme.md
  rm -rf $readmes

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
