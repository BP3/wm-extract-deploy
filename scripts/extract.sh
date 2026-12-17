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

if [ "$MODEL_PATH" = "" ]; then
  MODEL_PATH=.
  echo "MODEL_PATH variable not set, defaulting to '$MODEL_PATH'"
fi

# The types of file extract writes, and in git mode deletes and adds again under MODEL_PATH
EXTRACTED_TYPES="bpmn dmn form"

if [ -z "$NO_GIT" ]; then
  GIT_REPO_URL="$(getGitRepoUrl)"
  setupGit

  # After setupGit, which trusts the repository when it belongs to another user (safe.directory)
  repo_root="$(git rev-parse --show-toplevel)"
  if [ -d "$MODEL_PATH" ] && [ "$(cd "$MODEL_PATH" && pwd -P)" = "$(cd "$repo_root" && pwd -P)" ]; then
    echo "warning: MODEL_PATH '$MODEL_PATH' is the root of the git repository, so every .bpmn, .dmn and .form file in" \
         "the repository, in any folder, is replaced by what is in Web Modeler. Set MODEL_PATH to a folder of its own" \
         "to keep other models in the repository" >&2
  fi

  if [ -z "${CICD_BRANCH}" ]; then
    CICD_BRANCH=main
  fi
  echo "Checkout branch: ${CICD_BRANCH}"
  git checkout -B "${CICD_BRANCH}"

  # Delete the extracted files, so that deletions in Web Modeler reach git. The patterns are quoted so that git expands
  # them rather than the shell, and git's '*' matches in subfolders too. Unquoted, the shell expanded them to the files
  # directly in MODEL_PATH whenever there were any, and deletions in subfolders were missed
  for type in $EXTRACTED_TYPES; do
    git rm -r -q --ignore-unmatch -- "${MODEL_PATH}/*.${type}"
  done
fi

python "${SCRIPT_DIR}"/extract.py "$@"

if [ -z "$NO_GIT" ]; then
  # Quoted for the same reason, and under MODEL_PATH: unquoted, the shell matched files in the current folder rather
  # than in MODEL_PATH, so extracted files in subfolders, or anywhere when MODEL_PATH was a folder, weren't committed
  for type in $EXTRACTED_TYPES; do
    git add -- "${MODEL_PATH}/*.${type}" 2>/dev/null || true
  done
  git add -- config.*  2>/dev/null || true
  git status

  git commit -m "$(getCommitMessage)"

  git push "${GIT_REPO_URL}" "${CICD_BRANCH}"
fi
