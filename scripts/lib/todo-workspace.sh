#!/usr/bin/env bash

# Shared helpers to resolve todo workspace paths from docs/REPO_MANIFEST.yaml.
# Fallback is docs/todo-* to keep backward compatibility.

TODO_WORKSPACE_GLOB="docs/todo-*"
TODO_WORKSPACE_PARENT_REL="docs"
TODO_WORKSPACE_NAME_PATTERN="todo-*"
TODO_WORKSPACE_NAME_PREFIX="todo-"
TODO_WORK_ID_PATTERN='^[a-z0-9]+(-[a-z0-9]+)*$'

todo_workspace_is_valid_work_id() {
  local work_id="$1"
  [[ "$work_id" =~ $TODO_WORK_ID_PATTERN ]]
}

todo_workspace_load_config() {
  local root="$1"
  local manifest="${2:-$root/docs/REPO_MANIFEST.yaml}"
  local raw=""
  local stars=""

  TODO_WORKSPACE_GLOB="docs/todo-*"

  if [[ -f "$manifest" ]]; then
    raw="$(
      awk '
        /^[[:space:]]*todo_workspace_glob:[[:space:]]*/ {
          line = $0
          sub(/^[^:]+:[[:space:]]*/, "", line)
          print line
          exit
        }
      ' "$manifest"
    )"
    raw="${raw%%#*}"
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"
    raw="${raw%\'}"
    raw="${raw#\'}"
    raw="${raw%\"}"
    raw="${raw#\"}"
    if [[ -n "$raw" ]]; then
      TODO_WORKSPACE_GLOB="$raw"
    fi
  fi

  TODO_WORKSPACE_PARENT_REL="${TODO_WORKSPACE_GLOB%/*}"
  TODO_WORKSPACE_NAME_PATTERN="${TODO_WORKSPACE_GLOB##*/}"

  if [[ -z "$TODO_WORKSPACE_PARENT_REL" || "$TODO_WORKSPACE_PARENT_REL" == "$TODO_WORKSPACE_GLOB" ]]; then
    echo "invalid todo_workspace_glob (must include parent directory): $TODO_WORKSPACE_GLOB" >&2
    return 1
  fi
  if [[ "$TODO_WORKSPACE_PARENT_REL" == *"*"* || "$TODO_WORKSPACE_PARENT_REL" == *"?"* || "$TODO_WORKSPACE_PARENT_REL" == *"["* ]]; then
    echo "invalid todo_workspace_glob (wildcards in parent directory are not supported): $TODO_WORKSPACE_GLOB" >&2
    return 1
  fi

  stars="${TODO_WORKSPACE_NAME_PATTERN//[^*]/}"
  if [[ -z "$stars" || ${#stars} -ne 1 ]]; then
    echo "invalid todo_workspace_glob (basename must contain exactly one '*'): $TODO_WORKSPACE_GLOB" >&2
    return 1
  fi

  TODO_WORKSPACE_NAME_PREFIX="${TODO_WORKSPACE_NAME_PATTERN%\*}"
  if [[ -z "$TODO_WORKSPACE_NAME_PREFIX" ]]; then
    echo "invalid todo_workspace_glob (basename prefix before '*' is required): $TODO_WORKSPACE_GLOB" >&2
    return 1
  fi
}

todo_workspace_rel_for_work_id() {
  local work_id="$1"
  printf '%s/%s%s\n' "$TODO_WORKSPACE_PARENT_REL" "$TODO_WORKSPACE_NAME_PREFIX" "$work_id"
}

todo_workspace_abs_for_work_id() {
  local root="$1"
  local work_id="$2"
  printf '%s/%s\n' "$root" "$(todo_workspace_rel_for_work_id "$work_id")"
}

todo_workspace_find_dirs() {
  local root="$1"
  local parent_abs="$root/$TODO_WORKSPACE_PARENT_REL"
  if [[ ! -d "$parent_abs" ]]; then
    return 0
  fi
  find "$parent_abs" -maxdepth 1 -mindepth 1 -type d -name "$TODO_WORKSPACE_NAME_PATTERN" | sort
}

todo_workspace_extract_work_id() {
  local workspace_path="$1"
  local workspace_name="${workspace_path##*/}"
  if [[ "$workspace_name" != "$TODO_WORKSPACE_NAME_PREFIX"* ]]; then
    return 1
  fi
  printf '%s\n' "${workspace_name#$TODO_WORKSPACE_NAME_PREFIX}"
}

# Returns:
#   0 -> prints single work-id
#   1 -> invalid naming pattern/work-id format
#   2 -> no todo workspace found
#   3 -> multiple todo workspaces found (prints rel paths, one per line)
todo_workspace_discover_work_id() {
  local root="$1"
  local work_id_pattern="${2:-$TODO_WORK_ID_PATTERN}"
  local todo_dirs=()
  local todo_dir=""
  local resolved_work_id=""

  while IFS= read -r todo_dir; do
    [[ -z "$todo_dir" ]] && continue
    todo_dirs+=("$todo_dir")
  done < <(todo_workspace_find_dirs "$root")

  if (( ${#todo_dirs[@]} == 1 )); then
    if ! resolved_work_id="$(todo_workspace_extract_work_id "${todo_dirs[0]}")"; then
      echo "auto-detected todo workspace has invalid naming pattern: ${todo_dirs[0]#$root/} (expected prefix: $TODO_WORKSPACE_NAME_PREFIX)" >&2
      return 1
    fi
    if [[ ! "$resolved_work_id" =~ $work_id_pattern ]]; then
      echo "auto-detected work-id is invalid: $resolved_work_id (from ${todo_dirs[0]#$root/})" >&2
      return 1
    fi
    printf '%s\n' "$resolved_work_id"
    return 0
  fi

  if (( ${#todo_dirs[@]} == 0 )); then
    return 2
  fi

  for todo_dir in "${todo_dirs[@]}"; do
    echo "${todo_dir#$root/}"
  done
  return 3
}

todo_workspace_collect_deleted_work_ids() {
  local root="$1"
  local include_head_range="${2:-auto}"
  local run_head_range=0
  local unpublished_base_ref="${TODO_UNPUBLISHED_BASE_REF:-refs/remotes/origin/main}"
  local unpublished_target_rev="${TODO_UNPUBLISHED_TARGET_REV:-HEAD}"
  local current_todo_changes=""
  local latest_todo_commit=""
  local path_prefix="$TODO_WORKSPACE_PARENT_REL/$TODO_WORKSPACE_NAME_PREFIX"

  if [[ "$include_head_range" == "auto" ]]; then
    if [[ -z "$(git -C "$root" status --porcelain --untracked-files=normal)" ]]; then
      run_head_range=1
    fi
  elif [[ "$include_head_range" == "1" ]]; then
    run_head_range=1
  fi

  current_todo_changes="$({
    if command -v jj >/dev/null 2>&1 && (cd "$root" && jj root >/dev/null 2>&1); then
      (cd "$root" && jj diff --summary 2>/dev/null) || true
    fi
    git -C "$root" diff --name-status -- "$TODO_WORKSPACE_PARENT_REL"
    git -C "$root" diff --cached --name-status -- "$TODO_WORKSPACE_PARENT_REL"
  } | awk -v prefix="$path_prefix" '
    $2 != "" && index($2, prefix) == 1 { print }
  ')"

  {
    if [[ -n "$current_todo_changes" ]]; then
      printf '%s\n' "$current_todo_changes"
    elif (( run_head_range == 1 )) \
      && [[ "$unpublished_base_ref" == refs/remotes/* ]] \
      && git -C "$root" check-ref-format "$unpublished_base_ref" >/dev/null 2>&1 \
      && { [[ "$unpublished_target_rev" == "HEAD" ]] || [[ "$unpublished_target_rev" =~ ^[0-9a-fA-F]{40}$ ]]; } \
      && git -C "$root" rev-parse --verify --quiet "$unpublished_base_ref^{commit}" >/dev/null \
      && git -C "$root" rev-parse --verify --quiet "$unpublished_target_rev^{commit}" >/dev/null \
      && git -C "$root" merge-base --is-ancestor "$unpublished_base_ref" "$unpublished_target_rev"; then
      latest_todo_commit="$(
        git -C "$root" log -1 --format=%H \
          "$unpublished_base_ref..$unpublished_target_rev" -- "$TODO_WORKSPACE_GLOB"
      )"
      if [[ -n "$latest_todo_commit" ]]; then
        git -C "$root" diff-tree --no-commit-id --name-status -r \
          "$latest_todo_commit" -- "$TODO_WORKSPACE_GLOB"
      fi
    fi
  } \
    | awk -v prefix="$path_prefix" '
      $1 == "D" {
        path = $2
        if (index(path, prefix) != 1) {
          next
        }
        rest = substr(path, length(prefix) + 1)
        split(rest, parts, "/")
        if (parts[1] != "") {
          print parts[1]
        }
      }
    ' \
    | sort -u
}

# Returns:
#   0 -> prints single closed work-id
#   2 -> no closed work-id candidate
#   3 -> multiple closed work-id candidates (prints ids, one per line)
todo_workspace_discover_closed_work_id() {
  local root="$1"
  local include_head_range="${2:-auto}"
  local closed_work_ids=()
  local closed_work_id=""

  while IFS= read -r closed_work_id; do
    [[ -z "$closed_work_id" ]] && continue
    closed_work_ids+=("$closed_work_id")
  done < <(todo_workspace_collect_deleted_work_ids "$root" "$include_head_range")

  if (( ${#closed_work_ids[@]} == 1 )); then
    printf '%s\n' "${closed_work_ids[0]}"
    return 0
  fi

  if (( ${#closed_work_ids[@]} == 0 )); then
    return 2
  fi

  for closed_work_id in "${closed_work_ids[@]}"; do
    echo "$closed_work_id"
  done
  return 3
}

todo_workspace_has_deleted_work_id() {
  local root="$1"
  local work_id="$2"
  local include_head_range="${3:-auto}"

  todo_workspace_collect_deleted_work_ids "$root" "$include_head_range" \
    | grep -Fqx -- "$work_id"
}

# CI에서 전체 활성 작업을 검사할 때만 빈 목록을 허용한다.
# 추적 중인 작업의 누락이나 파일로 위장한 경로는 빈 목록이 아니다.
todo_workspace_verified_empty() {
  local root="$1" tracked
  [[ "${GITHUB_ACTIONS:-}" == true && "${RUSTORY_CHECK_ALL_ACTIVE:-}" == 1 ]] || return 1
  [[ -d "$root/docs" && "$TODO_WORKSPACE_GLOB" == 'docs/todo-*' ]] || return 1
  if compgen -G "$root/$TODO_WORKSPACE_GLOB" >/dev/null; then return 1; fi
  tracked="$(git -C "$root" ls-tree -r --name-only HEAD -- docs)" || return 1
  [[ -n "$tracked" ]] && ! grep -q '^docs/todo-' <<< "$tracked"
}
