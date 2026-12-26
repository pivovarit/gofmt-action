#!/usr/bin/env bash
set -euo pipefail

FORMATTER="${FORMATTER:-gofmt}"
WORKING_DIRECTORY="${WORKING_DIRECTORY:-.}"
PATH_PREFIX=""
# GitHub only matches annotations to files by their plain repository-relative path.
relative_dir="${WORKING_DIRECTORY%/}"
while [[ "$relative_dir" == ./* ]]; do
  relative_dir="${relative_dir#./}"
done
if [[ -n "$relative_dir" && "$relative_dir" != "." ]]; then
  PATH_PREFIX="${relative_dir}/"
fi

if [[ "$FORMATTER" != "gofmt" && "$FORMATTER" != "goimports" ]]; then
  echo "::error::Unknown formatter: $FORMATTER (must be gofmt or goimports)"
  exit 1
fi

COMMENT_MARKER="<!-- gofmt-action -->"

get_pr_number() {
  if [[ "${GITHUB_EVENT_NAME:-}" == "pull_request" ]]; then
    jq -r '.pull_request.number // empty' "$GITHUB_EVENT_PATH"
  fi
}

find_pr_comment() {
  curl -sf \
    -H "Authorization: token ${GITHUB_TOKEN}" \
    -H "Accept: application/vnd.github.v3+json" \
    "${GITHUB_API_URL}/repos/${GITHUB_REPOSITORY}/issues/$1/comments?per_page=100" \
    | jq -r ".[] | select(.body | startswith(\"${COMMENT_MARKER}\")) | .id" \
    | head -1
}

delete_stale_pr_comment() {
  if [[ "${POST_COMMENT:-true}" != "true" || -z "${GITHUB_TOKEN:-}" ]]; then
    return
  fi

  local pr_number
  pr_number=$(get_pr_number)
  if [[ -z "$pr_number" ]]; then
    return
  fi

  local comment_id
  comment_id=$(find_pr_comment "$pr_number") || true
  if [[ -z "$comment_id" ]]; then
    return
  fi

  if curl -sSf \
    -X DELETE \
    -H "Authorization: token ${GITHUB_TOKEN}" \
    -H "Accept: application/vnd.github.v3+json" \
    "${GITHUB_API_URL}/repos/${GITHUB_REPOSITORY}/issues/comments/${comment_id}"; then
    echo "Removed outdated PR comment."
  else
    echo "::warning::Could not remove outdated PR comment."
  fi
}

if ! command -v "$FORMATTER" &>/dev/null; then
  if [[ "$FORMATTER" == "goimports" ]]; then
    echo "::error::goimports not found. Install it with 'go install golang.org/x/tools/cmd/goimports@latest'."
  else
    echo "::error::$FORMATTER not found. Make sure Go is installed (actions/setup-go)."
  fi
  exit 1
fi

# Skip code vendored by Go (vendor/ with a modules.txt), but not packages that are just named vendor.
is_vendor_dir=(-type d -name vendor -exec test -f '{}/modules.txt' ';')
find_targets() {
  local file
  targets=(.)
  if [[ -n "$(find . "${is_vendor_dir[@]}" -print -prune)" ]]; then
    targets=()
    while IFS= read -r file; do
      targets+=("${file#./}")
    done < <(find . "${is_vendor_dir[@]}" -prune -o -type f -name '*.go' ! -name '.*' -print)
  fi
}
find_targets

# Formatters exit with 1 when there is a diff, and with 2 (plus a message on stderr) on errors.
error_file=$(mktemp)
formatter_status=0
diff_output=""
if [[ ${#targets[@]} -gt 0 ]]; then
  diff_output=$("$FORMATTER" -d "${targets[@]}" 2>"$error_file") || formatter_status=$?
fi
error_output=$(<"$error_file")
rm -f "$error_file"

if [[ -n "$error_output" || $formatter_status -gt 1 ]]; then
  while IFS= read -r line; do
    if [[ "$line" =~ ^(.+\.go):([0-9]+):([0-9]+):\ (.+)$ ]]; then
      echo "::error file=${PATH_PREFIX}${BASH_REMATCH[1]},line=${BASH_REMATCH[2]},col=${BASH_REMATCH[3]},title=${FORMATTER}::${BASH_REMATCH[4]//%/%25}"
    else
      echo "::error::${line//%/%25}"
    fi
  done <<< "${error_output:-$FORMATTER exited with status $formatter_status}"
  echo "$FORMATTER could not process some files."

  if [[ -z "$diff_output" ]]; then
    exit 1
  fi
fi

if [[ -z "$diff_output" ]]; then
  echo "All Go files are properly formatted."
  delete_stale_pr_comment
  exit 0
fi

current_file=""
current_line=0
hunk_offset=0
in_context=true
annotation_lines=()

emit_annotation() {
  if [[ -n "$current_file" && ${#annotation_lines[@]} -gt 0 ]]; then
    local actual_line=$((current_line + hunk_offset))
    body=$(printf '%s%%0A' "${annotation_lines[@]}")
    body="${body%\%0A}"
    echo "::error file=${PATH_PREFIX}${current_file},line=${actual_line},title=${FORMATTER}::${body}"
  fi
  annotation_lines=()
}

file_count=0
declare -A seen_files

while IFS= read -r line; do
  if [[ "$line" =~ ^diff\ (.+)\.orig\ (.+)$ ]]; then
    emit_annotation
    current_file="${BASH_REMATCH[2]}"
    if [[ -z "${seen_files[$current_file]+_}" ]]; then
      seen_files[$current_file]=1
      file_count=$((file_count + 1))
    fi
  elif [[ "$line" =~ ^@@\ -([0-9]+) ]]; then
    emit_annotation
    current_line="${BASH_REMATCH[1]}"
    hunk_offset=0
    in_context=true
  elif [[ "$line" =~ ^[-+] ]] && [[ ! "$line" =~ ^(---|\+\+\+) ]]; then
    in_context=false
    annotation_lines+=("$line")
  elif [[ "$line" =~ ^\  ]] && [[ "$in_context" == "true" ]]; then
    hunk_offset=$((hunk_offset + 1))
  fi
done <<< "$diff_output"

emit_annotation

RED=$'\033[31m'
GREEN=$'\033[32m'
CYAN=$'\033[36m'
BOLD=$'\033[1m'
RESET=$'\033[0m'

echo ""
echo "::group::Formatting diff ($file_count file(s))"
while IFS= read -r line; do
  if [[ "$line" =~ ^diff\ |^---\ |^\+\+\+\  ]]; then
    echo "${BOLD}${line}${RESET}"
  elif [[ "$line" =~ ^@@ ]]; then
    echo "${CYAN}${line}${RESET}"
  elif [[ "$line" =~ ^- ]]; then
    echo "${RED}${line}${RESET}"
  elif [[ "$line" =~ ^\+ ]]; then
    echo "${GREEN}${line}${RESET}"
  else
    echo "$line"
  fi
done <<< "$diff_output"
echo "::endgroup::"

echo ""
echo "Found formatting issues in $file_count file(s)."
echo "Run '$FORMATTER -w .' to fix."

post_pr_comment() {
  if [[ "${POST_COMMENT:-true}" != "true" ]]; then
    return
  fi

  if [[ -z "${GITHUB_TOKEN:-}" ]]; then
    echo "::warning::GITHUB_TOKEN not set, skipping PR comment."
    return
  fi

  local pr_number
  pr_number=$(get_pr_number)

  if [[ -z "$pr_number" ]]; then
    return
  fi

  local marker="$COMMENT_MARKER"
  local comment_body
  # GitHub rejects comments longer than 65536 characters.
  local max_diff_length=60000
  local comment_diff="$diff_output"
  local truncation_note=""
  if [[ ${#comment_diff} -gt $max_diff_length ]]; then
    comment_diff="${comment_diff:0:$max_diff_length}"
    comment_diff="${comment_diff%$'\n'*}"
    truncation_note="
_Diff truncated, see the action log for the full version._
"
  fi
  comment_body="${marker}
## gofmt-action

Found formatting issues in **${file_count} file(s)**.

<details>
<summary>Diff (click to expand)</summary>

\`\`\`diff
${comment_diff}
\`\`\`

</details>
${truncation_note}
Run \`${FORMATTER} -w .\` to fix."

  local api_url="${GITHUB_API_URL}/repos/${GITHUB_REPOSITORY}/issues/${pr_number}/comments"

  local existing_comment_id
  existing_comment_id=$(find_pr_comment "$pr_number") || true

  local payload
  payload=$(printf '%s' "$comment_body" | jq -Rs '{body: .}')

  local method="POST"
  local url="$api_url"
  local result="Posted PR comment."
  if [[ -n "$existing_comment_id" ]]; then
    method="PATCH"
    url="${GITHUB_API_URL}/repos/${GITHUB_REPOSITORY}/issues/comments/${existing_comment_id}"
    result="Updated existing PR comment."
  fi

  if printf '%s' "$payload" | curl -sSf \
      -X "$method" \
      -H "Authorization: token ${GITHUB_TOKEN}" \
      -H "Accept: application/vnd.github.v3+json" \
      "$url" \
      -d @- > /dev/null; then
    echo "$result"
  else
    echo "::warning::Could not post PR comment. Make sure the job has the 'pull-requests: write' permission (not available for pull requests from forks)."
  fi
}

post_pr_comment

autofix_failed() {
  echo "::warning::Autofix failed: $1"
}

# Runs as an if condition, which disables set -e: every step has to handle its own failure.
autofix() {
  if [[ "${AUTOFIX:-false}" != "true" ]]; then
    return 1
  fi

  if [[ "${GITHUB_EVENT_NAME:-}" != "pull_request" ]]; then
    echo "::warning::Autofix only works on pull_request events."
    return 1
  fi

  local head_repo
  head_repo=$(jq -r '.pull_request.head.repo.full_name' "$GITHUB_EVENT_PATH")
  if [[ "$head_repo" != "${GITHUB_REPOSITORY:-}" ]]; then
    echo "::warning::Autofix is not supported for pull requests from forks."
    return 1
  fi

  local head_ref
  head_ref=$(jq -r '.pull_request.head.ref' "$GITHUB_EVENT_PATH")

  if [[ -z "$head_ref" || "$head_ref" == "null" ]]; then
    echo "::warning::Could not determine PR branch for autofix."
    return 1
  fi

  # actions/checkout leaves a shallow, detached merge commit, so get the actual PR branch first.
  local fetch_options=(--quiet)
  if [[ "$(git rev-parse --is-shallow-repository)" == "true" ]]; then
    fetch_options+=(--depth=1)
  fi
  git fetch "${fetch_options[@]}" origin "+refs/heads/$head_ref:refs/remotes/origin/$head_ref" \
    || { autofix_failed "could not fetch $head_ref"; return 1; }
  git checkout --quiet -B "$head_ref" "refs/remotes/origin/$head_ref" \
    || { autofix_failed "could not check out $head_ref"; return 1; }

  # The PR branch can have different files than the merge commit.
  find_targets

  local file
  local files=()
  if [[ ${#targets[@]} -gt 0 ]]; then
    while IFS= read -r file; do
      if git ls-files --error-unmatch -- "$file" &>/dev/null; then
        files+=("$file")
      fi
    done < <("$FORMATTER" -l "${targets[@]}")
  fi

  if [[ ${#files[@]} -eq 0 ]]; then
    autofix_failed "nothing to fix on $head_ref, the issues may come from the base branch"
    return 1
  fi

  "$FORMATTER" -w "${targets[@]}" \
    || { autofix_failed "$FORMATTER could not format all files"; return 1; }

  git config user.name "gofmt-action"
  git config user.email "gofmt-action@github.com"
  git commit --quiet -m "style: apply $FORMATTER" -- "${files[@]}" \
    || { autofix_failed "could not commit changes"; return 1; }
  git push --quiet origin "HEAD:refs/heads/$head_ref" \
    || { autofix_failed "could not push to $head_ref (the job needs the 'contents: write' permission)"; return 1; }
  echo "Pushed formatting fix to $head_ref."
  return 0
}

if autofix; then
  exit 0
fi

exit 1
