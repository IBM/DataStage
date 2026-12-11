#!/usr/bin/env bash
# Prod deploy. Runs when the Prod branch changes (a person merged the QA -> Prod merge request).
#   1. if any job run is active in the Prod project: stop with a message, change nothing
#   2. pull the Prod branch into the Prod project, compile, validate
# Needs: PIPELINE_ENV (path to pipeline.env), CPDCTL_PROFILE (optional; else the current cpdctl
#        profile), GIT_TOKEN (GitLab token with read access to the repo), cpdctl, curl, jq.

set -euo pipefail
. "$(dirname "$0")/lib/common.sh"

load_config
need_cmd "$CPDCTL_BIN" curl jq
require_vars PROD_PROJECT PROD_BRANCH

step "running jobs in $PROD_PROJECT"
running="$(active_run_count "$PROD_PROJECT")"
[ "$running" = 0 ] || die "$running job run(s) are running in $PROD_PROJECT; promotion stopped, nothing was changed. Run it again when they finish."
pass "no job is running in $PROD_PROJECT"

deployed_sha="$(gl_branch_sha "$PROD_BRANCH")"
info "deploying $PROD_BRANCH at $deployed_sha"
check_stage "$PROD_PROJECT" "$PROD_BRANCH"
pass "Prod updated at ${deployed_sha:0:7}"
