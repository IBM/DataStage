#!/usr/bin/env bash
# QA stage. Runs when the QA branch changes (a person merged the Dev -> QA pull request).
#   1. pull the QA branch into the QA project, compile, validate
#   2. open a pull request QA -> Prod
# Needs: GIT_TOKEN (repo token that can open pull requests), PIPELINE_ENV (path to pipeline.env),
#        CPDCTL_PROFILE (optional; else the current cpdctl profile), cpdctl, curl, jq.

set -euo pipefail
. "$(dirname "$0")/lib/common.sh"

load_config
need_cmd "$CPDCTL_BIN" curl jq
require_vars QA_PROJECT QA_BRANCH PROD_BRANCH

checked_sha="$(gh_branch_sha "$QA_BRANCH")"
info "checking $QA_BRANCH at $checked_sha"
check_stage "$QA_PROJECT" "$QA_BRANCH"

[ "$(gh_branch_sha "$QA_BRANCH")" = "$checked_sha" ] \
  || die "$QA_BRANCH moved during the checks (was $checked_sha); run QA again"

gh_open_pr "$QA_BRANCH" "$PROD_BRANCH" "Promote $QA_BRANCH to $PROD_BRANCH (${checked_sha:0:7})" \
  "QA checks passed for commit \`$checked_sha\` in project \`$QA_PROJECT\`."
