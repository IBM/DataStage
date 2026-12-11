#!/usr/bin/env bash
# Shared code for the promotion scripts, GitLab version. Source it; do not run it.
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
  GL_API="${GL_API:-https://gitlab.com/api/v4}"; GL_API="${GL_API%/}"
  GIT_FOLDER="${GIT_FOLDER:-}"
  CPDCTL_BIN="${CPDCTL_BIN:-cpdctl}"
  POLL_SECONDS="${POLL_SECONDS:-5}"
  PULL_TIMEOUT_SECS="${PULL_TIMEOUT_SECS:-900}"
  COMPILE_THREADS="${COMPILE_THREADS:-5}"
  [[ "${GL_REPO:-}" =~ ^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)+$ ]] || die "GL_REPO must look like group/project (subgroups allowed), got '${GL_REPO:-}'"
  REPO_NAME="${GL_REPO##*/}"
  GL_PROJECT="$(printf '%s' "$GL_REPO" | sed 's#/#%2F#g')"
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
# GitLab (curl)
# -----------------------------------------------------------------------------
gl_api() {
  local method="$1" path="$2" body="${3:-}" tmp
  [ -n "${GIT_TOKEN:-}" ] || die "environment variable GIT_TOKEN is not set"
  tmp="$(mktemp)"
  local args=(-sS -K - -o "$tmp" -w '%{http_code}' -X "$method")
  if [ -n "$body" ]; then args+=(-H "Content-Type: application/json" --data "$body"); fi
  GL_CODE="$(printf 'header = "PRIVATE-TOKEN: %s"\n' "$GIT_TOKEN" | curl "${args[@]}" "$GL_API$path" 2>/dev/null || true)"
  GL_BODY="$(cat "$tmp")"; rm -f "$tmp"
  [ -n "$GL_CODE" ] || GL_CODE=000
}

gl_message() { printf '%s' "$GL_BODY" | jq -r 'if type=="object" then ((.message // .error // "") | tostring) else "" end' 2>/dev/null; }

gl_repo_api() { local m="$1" p="$2"; shift 2; gl_api "$m" "/projects/$GL_PROJECT$p" "$@"; }

gl_branch_sha() {
  gl_repo_api GET "/repository/branches/$1"
  case "$GL_CODE" in
    200) ;;
    401|403) die "GitLab rejected GIT_TOKEN (HTTP $GL_CODE $(gl_message)). Check the token value, its api scope and its expiry date" ;;
    *)       die "cannot read branch '$1' in $GL_REPO (HTTP $GL_CODE $(gl_message))" ;;
  esac
  printf '%s' "$GL_BODY" | jq -r '.commit.id'
}

gl_open_mr() {
  local source="$1" target="$2" title="$3" desc="$4" payload
  MR_IID=""; MR_URL=""

  # 1. Is there anything to promote? Commits in SOURCE that TARGET does not have.
  gl_repo_api GET "/repository/compare?from=$target&to=$source"
  [ "$GL_CODE" = 200 ] || die "cannot compare $target and $source: HTTP $GL_CODE $(gl_message)"
  if [ "$(printf '%s' "$GL_BODY" | jq '.commits | length')" = 0 ]; then
    info "nothing to promote: $target already contains $source"
    return 0
  fi

  gl_repo_api GET "/merge_requests?state=opened&source_branch=$source&target_branch=$target"
  [ "$GL_CODE" = 200 ] || die "cannot list merge requests: HTTP $GL_CODE $(gl_message)"
  if [ "$(printf '%s' "$GL_BODY" | jq 'length')" -gt 0 ]; then
    MR_IID="$(printf '%s' "$GL_BODY" | jq -r '.[0].iid')"
    MR_URL="$(printf '%s' "$GL_BODY" | jq -r '.[0].web_url')"
    pass "reusing open MR !$MR_IID $source -> $target: $MR_URL"
    return 0
  fi

  payload="$(jq -n --arg t "$title" --arg s "$source" --arg g "$target" --arg d "$desc" \
             '{title:$t, source_branch:$s, target_branch:$g, description:$d}')"
  gl_repo_api POST "/merge_requests" "$payload"
  [ "$GL_CODE" = 201 ] || die "cannot open MR $source -> $target: HTTP $GL_CODE $(gl_message)"
  MR_IID="$(printf '%s' "$GL_BODY" | jq -r '.iid')"
  MR_URL="$(printf '%s' "$GL_BODY" | jq -r '.web_url')"
  pass "opened MR !$MR_IID $source -> $target: $MR_URL"
}

# -----------------------------------------------------------------------------
# Git pull on the cluster (polled, never --wait)
# -----------------------------------------------------------------------------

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
