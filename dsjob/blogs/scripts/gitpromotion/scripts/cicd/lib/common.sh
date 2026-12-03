#!/usr/bin/env bash
# Shared code for the promotion scripts. Source it; do not run it.
# Needs: bash 3.2 or newer, cpdctl (with the dsjob plugin), curl, jq.
# Output formats read here were checked against cpdctl 1.10.50. Other versions may differ.

# -----------------------------------------------------------------------------
# messages
# -----------------------------------------------------------------------------
_ts()   { date '+%H:%M:%S'; }
info()  { printf '%s [INFO ] %s\n' "$(_ts)" "$*" >&2; }
pass()  { printf '%s [PASS ] %s\n' "$(_ts)" "$*" >&2; }
warn()  { printf '%s [WARN ] %s\n' "$(_ts)" "$*" >&2; }
fail()  { printf '%s [FAIL ] %s\n' "$(_ts)" "$*" >&2; }
step()  { printf '\n%s [STEP ] %s\n' "$(_ts)" "$*" >&2; }
die()   { fail "$*"; exit 1; }

need_cmd() {
  local c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || die "'$c' is not installed or not on PATH"
  done
}

require_vars() {
  local v
  for v in "$@"; do
    [ -n "${!v:-}" ] || die "setting $v is empty (set it in pipeline.env)"
  done
}

# -----------------------------------------------------------------------------
# settings
# -----------------------------------------------------------------------------

load_config() {
  local f="${PIPELINE_ENV:-}"
  [ -n "$f" ] || die "PIPELINE_ENV is not set (path to your pipeline.env)"
  [ -f "$f" ] || die "settings file not found: $f"
  # shellcheck disable=SC1090
  . "$f"
  GH_API="${GH_API:-https://api.github.com}"; GH_API="${GH_API%/}"
  GIT_FOLDER="${GIT_FOLDER:-}"
  CPDCTL_BIN="${CPDCTL_BIN:-cpdctl}"
  POLL_SECONDS="${POLL_SECONDS:-5}"
  PULL_TIMEOUT_SECS="${PULL_TIMEOUT_SECS:-900}"
  COMPILE_THREADS="${COMPILE_THREADS:-5}"
  [[ "${GH_REPO:-}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "GH_REPO must look like owner/name, got '${GH_REPO:-}'"
  REPO_OWNER="${GH_REPO%%/*}"
  REPO_NAME="${GH_REPO##*/}"
  export CPDCTL_ENABLE_DSJOB=true
}

# -----------------------------------------------------------------------------
# cpdctl
# -----------------------------------------------------------------------------

ds() {
  if [ -n "${CPDCTL_PROFILE:-}" ]; then
    "$CPDCTL_BIN" --profile "$CPDCTL_PROFILE" dsjob "$@"
  else
    "$CPDCTL_BIN" dsjob "$@"
  fi
}

ds_must() {
  local rc=0
  DS_OUT="$(ds "$@" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    fail "$1 failed (exit $rc): $(printf '%s' "$DS_OUT" | tail -n 5 | tr '\n' ' ')"
    exit 1
  fi
}

json_of() { printf '%s\n' "$1" | sed -n '/^{/,$p'; }

names_of() {
  printf '%s\n' "$1" | sed 's/[[:space:]]*$//' | awk '
    NF == 0 || $0 == "..." { next }
    /^Total/ || /^Status [Cc]ode/ { next }
    { print }'
}

list_flows() { ds_must list-flows --project "$1"; names_of "$DS_OUT"; }
list_jobs()  { ds_must list-jobs  --project "$1"; names_of "$DS_OUT"; }

# -----------------------------------------------------------------------------
# GitHub (curl)
# -----------------------------------------------------------------------------
# gh_api METHOD PATH: sets GH_CODE and GH_BODY. The token comes from GIT_TOKEN.
gh_api() {
  local method="$1" path="$2" body="${3:-}" tmp
  [ -n "${GIT_TOKEN:-}" ] || die "environment variable GIT_TOKEN is not set"
  tmp="$(mktemp)"
  local args=(-sS -K - -o "$tmp" -w '%{http_code}' -X "$method" -H "Accept: application/vnd.github+json")
  if [ -n "$body" ]; then args+=(-H "Content-Type: application/json" --data "$body"); fi
  GH_CODE="$(printf 'header = "Authorization: Bearer %s"\n' "$GIT_TOKEN" | curl "${args[@]}" "$GH_API$path" 2>/dev/null || true)"
  GH_BODY="$(cat "$tmp")"; rm -f "$tmp"
  [ -n "$GH_CODE" ] || GH_CODE=000
}

gh_message() { printf '%s' "$GH_BODY" | jq -r 'if type=="object" then (.message // "") else "" end' 2>/dev/null; }

gh_repo_api() { local m="$1" p="$2"; shift 2; gh_api "$m" "/repos/$GH_REPO$p" "$@"; }

# gh_branch_sha BRANCH: prints the commit SHA, or stops the script.
gh_branch_sha() {
  gh_repo_api GET "/git/ref/heads/$1"
  [ "$GH_CODE" = 200 ] || die "branch '$1' not found in $GH_REPO (HTTP $GH_CODE $(gh_message))"
  printf '%s' "$GH_BODY" | jq -r '.object.sha'
}

# gh_open_pr HEAD BASE TITLE BODY: sets PR_NUMBER and PR_URL. PR_NUMBER is empty when BASE already
gh_open_pr() {
  local head="$1" base="$2" title="$3" body="$4" payload
  PR_NUMBER=""; PR_URL=""
  payload="$(jq -n --arg t "$title" --arg h "$head" --arg b "$base" --arg body "$body" \
             '{title:$t, head:$h, base:$b, body:$body}')"
  gh_repo_api POST "/pulls" "$payload"
  if [ "$GH_CODE" = 201 ]; then
    PR_NUMBER="$(printf '%s' "$GH_BODY" | jq -r '.number')"
    PR_URL="$(printf '%s' "$GH_BODY" | jq -r '.html_url')"
    pass "opened PR #$PR_NUMBER $head -> $base: $PR_URL"
    return 0
  fi
  if [ "$GH_CODE" = 422 ]; then
    if printf '%s' "$GH_BODY" | grep -qi 'No commits between'; then
      info "nothing to promote: $base already contains $head"
      return 0
    fi
    gh_repo_api GET "/pulls?state=open&head=$REPO_OWNER:$head&base=$base"
    if [ "$GH_CODE" = 200 ] && [ "$(printf '%s' "$GH_BODY" | jq 'length')" -gt 0 ]; then
      PR_NUMBER="$(printf '%s' "$GH_BODY" | jq -r '.[0].number')"
      PR_URL="$(printf '%s' "$GH_BODY" | jq -r '.[0].html_url')"
      pass "reusing open PR #$PR_NUMBER $head -> $base: $PR_URL"
      return 0
    fi
  fi
  die "cannot open PR $head -> $base: HTTP $GH_CODE $(gh_message)"
}

# -----------------------------------------------------------------------------
# Git pull on the cluster (polled, never --wait)
# -----------------------------------------------------------------------------

# pull_branch PROJECT BRANCH: git-pull with conflict-resolution replace.
pull_branch() {
  local project="$1" branch="$2" out id deadline json status
  local args=(--project "$project" --repo "$REPO_NAME" --branch "$branch"
              --conflict-resolution replace --on-failure stop --no-compile)
  if [ -n "$GIT_FOLDER" ]; then args+=(--in-folder "$GIT_FOLDER"); fi
  ds_must git-pull "${args[@]}"
  id="$(printf '%s' "$DS_OUT" | grep -oiE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -n 1)"
  [ -n "$id" ] || die "git-pull printed no import id: $(printf '%s' "$DS_OUT" | tail -n 3 | tr '\n' ' ')"
  deadline=$(( $(date +%s) + PULL_TIMEOUT_SECS ))
  while :; do
    out="$(ds get-git-pull --project "$project" --import-id "$id" --output json 2>&1 || true)"
    json="$(json_of "$out")"
    status="$(printf '%s' "$json" | jq -r '.entity.status // empty' 2>/dev/null || true)"
    case "$status" in
      completed|failed|cancelled) break ;;
    esac
    [ "$(date +%s)" -lt "$deadline" ] || die "git-pull still '$status' after ${PULL_TIMEOUT_SECS}s"
    sleep "$POLL_SECONDS"
  done
  PULL_IMPORTED="$(printf '%s' "$json" | jq -r '.entity.tally.imported // 0')"
  local bad
  bad="$(printf '%s' "$json" | jq -r '((.entity.tally.failed // 0) + (.entity.tally.flow_compilation_failed // 0))')"
  if [ "$status" != completed ] || [ "$bad" != 0 ]; then
    fail "git-pull into $project: status=$status failed=$bad"
    printf '%s' "$json" | jq -r '.entity.import_data_flows[]? | select(.status != "completed") | "  \(.name): \(.status)"' >&2 || true
    exit 1
  fi
  [ "$PULL_IMPORTED" -ge 1 ] 2>/dev/null || die "git-pull into $project imported 0 assets (is branch '$branch' empty?)"
  pass "pull $branch -> $project: $PULL_IMPORTED imported, 0 failed"
}

# -----------------------------------------------------------------------------
# checks
# -----------------------------------------------------------------------------

compile_project() {
  local project="$1"
  ds_must compile --project "$project" --threads "$COMPILE_THREADS"
  printf '%s' "$DS_OUT" | grep -qE 'Errors:[[:space:]]+0' \
    || die "compile in $project reported errors: $(printf '%s' "$DS_OUT" | tail -n 4 | tr '\n' ' ')"
  pass "compile $project: 0 errors"
}

validate_project() {
  local project="$1" name n=0 flows jobs
  flows="$(list_flows "$project")"
  jobs="$(list_jobs "$project")"
  [ -n "$flows" ] || warn "$project has no flows"
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    ds_must validate-flow --project "$project" --name "$name"
    printf '%s' "$DS_OUT" | grep -q ' OK' || die "validate-flow $name: $(printf '%s' "$DS_OUT" | tail -n 2 | tr '\n' ' ')"
    n=$((n + 1))
  done <<EOF
$flows
EOF
  pass "validate-flow: $n flow(s) OK"
  n=0
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    ds_must validate-job --project "$project" --name "$name"
    printf '%s' "$DS_OUT" | grep -q ' OK' || die "validate-job $name: $(printf '%s' "$DS_OUT" | tail -n 2 | tr '\n' ' ')"
    n=$((n + 1))
  done <<EOF
$jobs
EOF
  pass "validate-job: $n job(s) OK"
}

# check_stage PROJECT BRANCH: pull, compile, validate.
check_stage() {
  local project="$1" branch="$2"
  step "$project <- branch $branch"
  pull_branch "$project" "$branch"
  compile_project "$project"
  validate_project "$project"
}

# active_run_count PROJECT: how many job runs are active now.
active_run_count() {
  local out
  out="$(ds list-active-runs --project "$1" 2>&1)" || die "list-active-runs failed: $out"
  printf '%s\n' "$out" | awk -F'|' '
    /^Project Name/ || /^---/ || /^Status/ || NF < 2 { next }
    { n++ } END { print n + 0 }'
}
