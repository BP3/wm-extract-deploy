#!/bin/sh -e

############################################################################
#
# Licensed Materials - Property of BP3
#
# Web Modeler Extract Deploy (WMED)
#
# Copyright © BP3 Global Inc. 2024. All Rights Reserved.
# This software is subject to copyright protection under
# the laws of the United States and other countries.
#
############################################################################
SCRIPT_DIR="$( cd "$( dirname "$0" )" && pwd )"
. "${SCRIPT_DIR}"/functions.sh

if [ -z "$NO_GIT" ]; then
  # Git mode replaces everything under MODEL_PATH with what is in Web Modeler, whatever its type, so MODEL_PATH must be
  # a folder of its own. At the root of the repository it would delete the repository's own files (#79)
  if [ -z "$MODEL_PATH" ]; then
    echo "error: MODEL_PATH must be set when extract commits to git, to a folder for the extracted files" >&2
    exit 2
  fi
  GIT_REPO_URL="$(getGitRepoUrl)"
  setupGit

  # After setupGit, which trusts the repository when it belongs to another user (safe.directory)
  repo_root="$(git rev-parse --show-toplevel)"
  if [ -d "$MODEL_PATH" ] && [ "$(cd "$MODEL_PATH" && pwd -P)" = "$(cd "$repo_root" && pwd -P)" ]; then
    echo "error: MODEL_PATH '$MODEL_PATH' is the root of the git repository. Set it to a folder for the extracted files" >&2
    exit 2
  fi

  if [ -z "${CICD_BRANCH}" ]; then
    CICD_BRANCH=main
  fi
  echo "Checkout branch: ${CICD_BRANCH}"
  git checkout -B "${CICD_BRANCH}"

  # Delete everything committed under MODEL_PATH, so that deletions in Web Modeler reach git
  git rm -r -q --ignore-unmatch -- "${MODEL_PATH}"
elif [ "$MODEL_PATH" = "" ]; then
  MODEL_PATH=.
  echo "MODEL_PATH variable not set, defaulting to '$MODEL_PATH'"
fi

python "${SCRIPT_DIR}"/extract.py "$@"

if [ -z "$NO_GIT" ]; then
  # Everything extracted, whatever its type: Web Modeler's README files and connector templates as well as the models.
  # Deploy chooses which of them go to the cluster
  git add -A -- "${MODEL_PATH}" 2>/dev/null || true
  git add -- config.*  2>/dev/null || true
  git status

  git commit -m "$(getCommitMessage)"

  git push "${GIT_REPO_URL}" "${CICD_BRANCH}"
fi
