#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/todo-workspace.sh
source "$ROOT/scripts/lib/todo-workspace.sh"
WORK_ID=""
ALLOW_MISSING_WORK_ID=0
DEBUG_GATES_OVERRIDE="${DEBUG_GATES_OVERRIDE:-0}"
ALLOW_MISSING_WORK_ID_IN_CI="${ALLOW_MISSING_WORK_ID_IN_CI:-0}"
MANIFEST_MODE="full"
ALLOW_QUICK_MANIFEST=0
REPO_KEY="rustory"
DRY_RUN=0
fail_count=0
CLOSED_WORK_ID=0

usage() {
  cat <<'USAGE'
Run consolidated release/share gates.

Usage:
  scripts/check-release-gates.sh [options]

Options:
  --work-id <id>                validate docs/todo-<work-id> readiness first
                                (omit to auto-detect single todo, or run readiness
                                for all docs/todo-* when multiple exist;
                                no todo workspace면 기본 실패.
                                단, 현재 diff 또는 (로컬 변경이 없을 때)
                                실제 push 기준 이후 최신 todo 변경에
                                docs/todo-* 삭제가 감지되면
                                해당 work-id를 마감 커밋으로 자동 허용)
                                open-questions 닫힘 검사는 --work-id 지정 시
                                docs/todo-<work-id>/open-questions.md만 대상으로 수행,
                                미지정 시 감지된 docs/todo-*의 open-questions.md만 수행
  --allow-missing-work-id       force no-work-id path (skip single auto-selection;
                                local debug only via DEBUG_GATES_OVERRIDE=1,
                                or dedicated CI path via ALLOW_MISSING_WORK_ID_IN_CI=1)
  --manifest-mode <quick|full>  run-manifest-checks mode (default: full)
  --allow-quick-manifest        allow --manifest-mode quick (debug only;
                                requires DEBUG_GATES_OVERRIDE=1 and non-CI env)
  --repo-key <key>              repository key for manifest checks (default: rustory)
  --dry-run                     print commands without executing
  -h, --help                    show help
USAGE
}

ok() {
  echo "[ OK ] $*"
}

fail() {
  echo "[FAIL] $*" >&2
  fail_count=$((fail_count + 1))
}

warn() {
  echo "[WARN] $*"
}

run_cmd() {
  local cmd="$1"
  if (( DRY_RUN == 1 )); then
    echo "[DRY] $cmd"
    return 0
  fi

  if eval "$cmd"; then
    ok "passed: $cmd"
    return 0
  fi

  fail "failed: $cmd"
  return 1
}

safe_run() {
  local cmd="$1"
  if ! run_cmd "$cmd"; then
    true
  fi
}

parse_opt_value() {
  local opt_name="$1"
  local opt_value="${2:-}"
  if [[ -z "$opt_value" ]]; then
    echo "missing value for $opt_name" >&2
    usage >&2
    exit 1
  fi
  printf '%s' "$opt_value"
}

require_debug_override() {
  local reason="$1"
  if [[ "$DEBUG_GATES_OVERRIDE" != "1" ]]; then
    fail "$reason is debug-only (set DEBUG_GATES_OVERRIDE=1 to override)"
    return 1
  fi
  if [[ -n "${CI:-}" ]]; then
    fail "$reason override is not allowed in CI"
    return 1
  fi
  warn "$reason override enabled via DEBUG_GATES_OVERRIDE=1"
}

require_missing_work_id_override() {
  if [[ -n "${CI:-}" ]]; then
    if [[ "$ALLOW_MISSING_WORK_ID_IN_CI" == "1" ]]; then
      warn "--allow-missing-work-id override enabled in CI via ALLOW_MISSING_WORK_ID_IN_CI=1"
      return 0
    fi
    fail "--allow-missing-work-id override is not allowed in CI (set ALLOW_MISSING_WORK_ID_IN_CI=1 only for the dedicated CI workflow)"
    return 1
  fi

  require_debug_override "--allow-missing-work-id"
}

validate_work_id() {
  local work_id="$1"
  if ! todo_workspace_is_valid_work_id "$work_id"; then
    fail "invalid --work-id: $work_id (expected lowercase kebab-case, e.g. llm-agent-stability-hardening)"
    return 1
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --work-id)
      WORK_ID="$(parse_opt_value "$1" "${2:-}")"
      shift 2
      ;;
    --allow-missing-work-id)
      ALLOW_MISSING_WORK_ID=1
      shift
      ;;
    --manifest-mode)
      MANIFEST_MODE="$(parse_opt_value "$1" "${2:-}")"
      shift 2
      ;;
    --allow-quick-manifest)
      ALLOW_QUICK_MANIFEST=1
      shift
      ;;
    --repo-key)
      REPO_KEY="$(parse_opt_value "$1" "${2:-}")"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
done

if ! todo_workspace_load_config "$ROOT"; then
  echo "[FAIL] failed to load todo workspace config from docs/REPO_MANIFEST.yaml" >&2
  exit 1
fi

if [[ "$MANIFEST_MODE" != "quick" && "$MANIFEST_MODE" != "full" ]]; then
  echo "invalid --manifest-mode: $MANIFEST_MODE (expected quick|full)" >&2
  exit 1
fi

if [[ "$ALLOW_MISSING_WORK_ID" -eq 1 ]]; then
  require_missing_work_id_override
fi

if [[ "$ALLOW_QUICK_MANIFEST" -eq 1 ]]; then
  require_debug_override "--allow-quick-manifest"
fi

if [[ "$MANIFEST_MODE" == "quick" && "$ALLOW_QUICK_MANIFEST" -ne 1 ]]; then
  fail "--manifest-mode quick is debug-only (override: --allow-quick-manifest)"
fi

if [[ -n "$WORK_ID" ]]; then
  validate_work_id "$WORK_ID"
elif [[ "$ALLOW_MISSING_WORK_ID" -ne 1 ]]; then
  resolved_work_id=""
  discover_status=0
  if resolved_work_id="$(todo_workspace_discover_work_id "$ROOT")"; then
    WORK_ID="$resolved_work_id"
    ok "auto-detected --work-id=$WORK_ID"
  else
    discover_status=$?
    if [[ "$discover_status" -eq 2 ]] && todo_workspace_verified_empty "$ROOT"; then
      ok "No active todo workspaces in the checked-out revision"
    elif [[ "$discover_status" -eq 2 ]]; then
      closed_work_id_output=""
      closed_work_id_status=0
      if closed_work_id_output="$(todo_workspace_discover_closed_work_id "$ROOT" auto)"; then
        WORK_ID="$closed_work_id_output"
        CLOSED_WORK_ID=1
        warn "auto-detected closed --work-id=$WORK_ID from deleted $TODO_WORKSPACE_GLOB entries"
      else
        closed_work_id_status=$?
        if [[ "$closed_work_id_status" -eq 3 ]]; then
          fail "multiple closed work-id candidates detected from deleted $TODO_WORKSPACE_GLOB entries; specify --work-id explicitly"
          while IFS= read -r closed_work_id; do
            [[ -z "$closed_work_id" ]] && continue
            echo "       - $closed_work_id"
          done <<< "$closed_work_id_output"
        else
          fail "no '$TODO_WORKSPACE_GLOB' directory found. release gates require todo workspace (override: --allow-missing-work-id with local DEBUG_GATES_OVERRIDE=1 or CI ALLOW_MISSING_WORK_ID_IN_CI=1)"
        fi
      fi
    elif [[ "$discover_status" -eq 3 ]]; then
      warn "multiple '$TODO_WORKSPACE_GLOB' directories found. continue without --work-id and run readiness for all."
      while IFS= read -r todo_dir; do
        [[ -z "$todo_dir" ]] && continue
        echo "       - $todo_dir"
      done <<< "$resolved_work_id"
    fi
  fi
else
  warn "run without --work-id due to --allow-missing-work-id override"
fi

todo_rel=""
todo_abs=""
if [[ -n "$WORK_ID" ]]; then
  todo_rel="$(todo_workspace_rel_for_work_id "$WORK_ID")"
  todo_abs="$ROOT/$todo_rel"
fi

if [[ -n "$WORK_ID" && ! -d "$todo_abs" && "$CLOSED_WORK_ID" -ne 1 ]]; then
  if todo_workspace_has_deleted_work_id "$ROOT" "$WORK_ID" auto; then
    CLOSED_WORK_ID=1
    warn "$todo_rel not found; treat as closed work from the latest target-bound todo change"
  else
    if [[ "$ALLOW_MISSING_WORK_ID" -eq 1 ]]; then
      warn "$todo_rel not found. continue due --allow-missing-work-id override"
    else
      fail "$todo_rel not found. explicit --work-id requires matching deletion in the current or latest target-bound todo change"
    fi
  fi
fi

if (( fail_count > 0 )); then
  echo "[FAIL] release gates failed: $fail_count issue(s)" >&2
  exit 1
fi

if [[ -n "$WORK_ID" ]]; then
  if [[ -d "$todo_abs" ]]; then
    printf -v todo_cmd 'scripts/check-todo-readiness.sh %q' "$todo_rel"
    safe_run "$todo_cmd"
  elif [[ "$CLOSED_WORK_ID" -eq 1 ]]; then
    warn "skip scoped readiness for closed work-id: $WORK_ID; validate every remaining active todo"
    while IFS= read -r todo_dir; do
      [[ -z "$todo_dir" ]] && continue
      printf -v todo_cmd 'scripts/check-todo-readiness.sh %q' "${todo_dir#$ROOT/}"
      safe_run "$todo_cmd"
    done < <(todo_workspace_find_dirs "$ROOT")
  elif [[ "$ALLOW_MISSING_WORK_ID" -eq 1 ]]; then
    warn "skip todo readiness due --allow-missing-work-id override: $WORK_ID"
  else
    fail "$todo_rel missing while todo readiness is required"
  fi
elif [[ "$ALLOW_MISSING_WORK_ID" -eq 1 ]]; then
  warn "skip todo readiness due --allow-missing-work-id override"
else
  TODO_DIRS=()
  while IFS= read -r todo_dir; do
    [[ -z "$todo_dir" ]] && continue
    TODO_DIRS+=("$todo_dir")
  done < <(todo_workspace_find_dirs "$ROOT")
  if [[ "${#TODO_DIRS[@]}" -eq 0 ]]; then
    if [[ "$ALLOW_MISSING_WORK_ID" -eq 1 ]]; then
      warn "no todo directory found. skip todo readiness due --allow-missing-work-id override"
    else
      if todo_workspace_verified_empty "$ROOT"; then
        safe_run "scripts/check-todo-closure.sh"
      else
        fail "no todo directory found. release gates require todo readiness checks unless --allow-missing-work-id is used."
      fi
    fi
  else
    for todo_dir in "${TODO_DIRS[@]}"; do
      printf -v todo_cmd 'scripts/check-todo-readiness.sh %q' "${todo_dir#$ROOT/}"
      safe_run "$todo_cmd"
    done
  fi
fi

safe_run "scripts/check-prod-preflight.sh"
safe_run "scripts/check-branch-hygiene.sh"
safe_run "scripts/check-jj-conflicts.sh"
declare -a OPEN_QUESTION_TARGETS=()
if [[ -n "$WORK_ID" && -d "$todo_abs" ]]; then
  OPEN_QUESTION_TARGETS+=("$todo_rel/open-questions.md")
elif [[ -n "$WORK_ID" && "$CLOSED_WORK_ID" -eq 1 ]]; then
  warn "skip scoped open-questions check for closed work-id: $WORK_ID; validate every remaining active todo"
  while IFS= read -r todo_dir; do
    [[ -z "$todo_dir" ]] && continue
    todo_open_q_rel="${todo_dir#$ROOT/}/open-questions.md"
    if [[ -f "$ROOT/$todo_open_q_rel" ]]; then
      OPEN_QUESTION_TARGETS+=("$todo_open_q_rel")
    else
      fail "missing open-questions: $todo_open_q_rel"
    fi
  done < <(todo_workspace_find_dirs "$ROOT")
elif [[ -z "$WORK_ID" && "$ALLOW_MISSING_WORK_ID" -eq 1 ]]; then
  warn "skip open-questions checks due --allow-missing-work-id override"
else
  TODO_DIRS_FOR_OPEN_Q=()
  while IFS= read -r todo_dir; do
    [[ -z "$todo_dir" ]] && continue
    TODO_DIRS_FOR_OPEN_Q+=("$todo_dir")
  done < <(todo_workspace_find_dirs "$ROOT")
  if [[ "${#TODO_DIRS_FOR_OPEN_Q[@]}" -eq 0 ]]; then
    safe_run "scripts/check-open-questions-schema.sh --require-closed"
  else
    for todo_dir in "${TODO_DIRS_FOR_OPEN_Q[@]}"; do
      todo_open_q_rel="${todo_dir#$ROOT/}/open-questions.md"
      if [[ -f "$ROOT/$todo_open_q_rel" ]]; then
        OPEN_QUESTION_TARGETS+=("$todo_open_q_rel")
      else
        fail "missing open-questions: $todo_open_q_rel"
      fi
    done
  fi
fi
if [[ "${#OPEN_QUESTION_TARGETS[@]}" -gt 0 ]]; then
  open_questions_cmd="scripts/check-open-questions-schema.sh --require-closed"
  for open_q_target in "${OPEN_QUESTION_TARGETS[@]}"; do
    printf -v open_questions_cmd '%s %q' "$open_questions_cmd" "$open_q_target"
  done
  safe_run "$open_questions_cmd"
fi
safe_run "scripts/check-submodules.sh --strict"
safe_run "scripts/check-doc-last-verified.sh"
safe_run "scripts/check-doc-links.sh"
safe_run "scripts/check-doc-index.sh"
safe_run "scripts/check-readme-policy.sh"
safe_run "scripts/check-manifest-entrypoints.sh"
script_smoke_cmd="scripts/check-script-smoke.sh"
if [[ -n "$WORK_ID" && "$CLOSED_WORK_ID" -ne 1 ]]; then
  printf -v script_smoke_cmd '%s --work-id %q' "$script_smoke_cmd" "$WORK_ID"
fi
safe_run "$script_smoke_cmd"
safe_run "scripts/check-todo-closure.sh"
safe_run "scripts/check-lessons-log-enforcement.sh --worktree"
# Keep CI parity with local pre-push hook gates.
push_gate_cmd="scripts/check-push-gates.sh --mode strict"
if [[ -n "$WORK_ID" ]]; then
  printf -v push_gate_cmd '%s --work-id %q' "$push_gate_cmd" "$WORK_ID"
elif [[ "$ALLOW_MISSING_WORK_ID" -eq 1 ]]; then
  push_gate_cmd="$push_gate_cmd --allow-missing-work-id"
fi
safe_run "$push_gate_cmd"

printf -v manifest_cmd 'scripts/run-manifest-checks.sh --mode %q --repo-key %q' "$MANIFEST_MODE" "$REPO_KEY"
if [[ -n "$WORK_ID" ]]; then
  printf -v manifest_cmd '%s --work-id %q' "$manifest_cmd" "$WORK_ID"
fi
if [[ "$CLOSED_WORK_ID" -eq 1 || "$ALLOW_MISSING_WORK_ID" -eq 1 ]]; then
  manifest_cmd="$manifest_cmd --allow-missing-work-id"
fi
safe_run "$manifest_cmd"

if (( fail_count > 0 )); then
  echo "[FAIL] release gates failed: $fail_count issue(s)" >&2
  exit 1
fi

ok "release gates passed"
