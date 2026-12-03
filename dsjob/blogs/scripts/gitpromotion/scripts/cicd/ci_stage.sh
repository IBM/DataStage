#!/usr/bin/env bash
# CI stage. Runs when the Dev branch changes.
#   1. pull the Dev branch into the CI project, compile, validate
#   2. open a pull request Dev -> QA
# Needs: GIT_TOKEN (repo token that can open pull requests), PIPELINE_ENV (path to pipeline.env),
#        CPDCTL_PROFILE (optional; else the current cpdctl profile), cpdctl, curl, jq.

set -euo pipefail
. "$(dirname "$0")/lib/common.sh"

load_config
need_cmd "$CPDCTL_BIN" curl jq
require_vars CI_PROJECT CI_BRANCH QA_BRANCH

checked_sha="$(gh_branch_sha "$CI_BRANCH")"
info "checking $CI_BRANCH at $checked_sha"
check_stage "$CI_PROJECT" "$CI_BRANCH"

# Check if the branch have moved while the checks ran
[ "$(gh_branch_sha "$CI_BRANCH")" = "$checked_sha" ] \
  || die "$CI_BRANCH moved during the checks (was $checked_sha); run CI again"

gh_open_pr "$CI_BRANCH" "$QA_BRANCH" "Promote $CI_BRANCH to $QA_BRANCH (${checked_sha:0:7})" \
  "CI checks passed for commit \`$checked_sha\` in project \`$CI_PROJECT\`."
