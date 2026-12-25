#!/usr/bin/env bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$SCRIPT_DIR/action.sh"

setup_dir() {
  mktemp -d
}

function test_clean_code_passes() {
  local dir
  dir=$(setup_dir)
  cat > "$dir/main.go" << 'EOF'
package main

import "fmt"

func main() {
	fmt.Println("hello")
}
EOF

  local output
  output=$(cd "$dir" && FORMATTER=gofmt bash "$CHECK" 2>&1)

  assert_equals 0 $?
  assert_contains "All Go files are properly formatted." "$output"
  rm -rf "$dir"
}

function test_misformatted_code_fails() {
  local dir
  dir=$(setup_dir)
  cat > "$dir/main.go" << 'EOF'
package main

import "fmt"

func main() {
fmt.Println( "hello" )
}
EOF

  local output
  local exit_code=0
  output=$(cd "$dir" && FORMATTER=gofmt bash "$CHECK" 2>&1) || exit_code=$?

  assert_equals 1 "$exit_code"
  assert_contains "::error file=main.go,line=" "$output"
  assert_contains "Found formatting issues in 1 file(s)." "$output"
  assert_contains "Run 'gofmt -w .' to fix." "$output"
  rm -rf "$dir"
}

function test_multiple_misformatted_files() {
  local dir
  dir=$(setup_dir)
  cat > "$dir/a.go" << 'EOF'
package main

func a(){
}
EOF
  cat > "$dir/b.go" << 'EOF'
package main

func b(){
}
EOF

  local output
  local exit_code=0
  output=$(cd "$dir" && FORMATTER=gofmt bash "$CHECK" 2>&1) || exit_code=$?

  assert_equals 1 "$exit_code"
  assert_contains "::error file=a.go,line=" "$output"
  assert_contains "::error file=b.go,line=" "$output"
  assert_contains "Found formatting issues in 2 file(s)." "$output"
  rm -rf "$dir"
}

function test_mixed_clean_and_dirty_files() {
  local dir
  dir=$(setup_dir)
  cat > "$dir/clean.go" << 'EOF'
package main

func clean() {
}
EOF
  cat > "$dir/dirty.go" << 'EOF'
package main

func dirty(){
}
EOF

  local output
  local exit_code=0
  output=$(cd "$dir" && FORMATTER=gofmt bash "$CHECK" 2>&1) || exit_code=$?

  assert_equals 1 "$exit_code"
  assert_contains "::error file=dirty.go,line=" "$output"
  assert_contains "Found formatting issues in 1 file(s)." "$output"
  rm -rf "$dir"
}

function test_empty_directory_passes() {
  local dir
  dir=$(setup_dir)

  local output
  output=$(cd "$dir" && FORMATTER=gofmt bash "$CHECK" 2>&1)

  assert_equals 0 $?
  assert_contains "All Go files are properly formatted." "$output"
  rm -rf "$dir"
}

function test_multiple_hunks_produce_multiple_annotations() {
  local dir
  dir=$(setup_dir)
  {
    echo 'package main'
    echo ''
    echo 'func a(){}'
    echo ''
    for i in $(seq 1 20); do
      printf 'var x%d = %d\n' "$i" "$i"
    done
    echo ''
    echo 'func b(){}'
  } > "$dir/multi.go"

  local output
  local exit_code=0
  output=$(cd "$dir" && FORMATTER=gofmt bash "$CHECK" 2>&1) || exit_code=$?

  assert_equals 1 "$exit_code"

  local annotation_count
  annotation_count=$(echo "$output" | grep -c '::error file=multi.go,line=' || true)
  assert_greater_or_equal_than "$annotation_count" 2
  rm -rf "$dir"
}

function test_invalid_formatter_rejected() {
  local dir
  dir=$(setup_dir)
  cat > "$dir/main.go" << 'EOF'
package main
EOF

  local output
  local exit_code=0
  output=$(cd "$dir" && FORMATTER=invalid bash "$CHECK" 2>&1) || exit_code=$?

  assert_equals 1 "$exit_code"
  assert_contains "::error::Unknown formatter: invalid" "$output"
  rm -rf "$dir"
}

function test_collapsible_group_in_output() {
  local dir
  dir=$(setup_dir)
  cat > "$dir/main.go" << 'EOF'
package main

func main(){
}
EOF

  local output
  local exit_code=0
  output=$(cd "$dir" && FORMATTER=gofmt bash "$CHECK" 2>&1) || exit_code=$?

  assert_equals 1 "$exit_code"
  assert_contains "::group::Formatting diff" "$output"
  assert_contains "::endgroup::" "$output"
  rm -rf "$dir"
}

function test_annotation_contains_diff_content() {
  local dir
  dir=$(setup_dir)
  cat > "$dir/main.go" << 'EOF'
package main

func add(a,b int)int{
return a+b
}
EOF

  local output
  local exit_code=0
  output=$(cd "$dir" && FORMATTER=gofmt bash "$CHECK" 2>&1) || exit_code=$?

  assert_equals 1 "$exit_code"

  local annotation
  annotation=$(echo "$output" | grep '::error file=main.go')
  assert_contains "func add(a, b int) int" "$annotation"
  rm -rf "$dir"
}

# Mirrors actions/checkout on pull_request: a shallow, detached checkout without a local head branch.
function setup_pr_checkout() {
  local root=$1
  local git=(git -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false)
  git init -q --bare "$root/remote.git"
  git init -q -b main "$root/seed"
  (
    cd "$root/seed" || exit 1
    printf 'package main\n' > main.go
    git add .
    "${git[@]}" commit -qm init
    git checkout -qb feature
    printf 'package main\n\nfunc main(){\n}\n' > main.go
    "${git[@]}" commit -qam misformatted
    git push -q "$root/remote.git" main feature
  )
  git init -q "$root/checkout"
  git -C "$root/checkout" config commit.gpgsign false
  git -C "$root/checkout" remote add origin "file://$root/remote.git"
  git -C "$root/checkout" fetch -q --depth=1 origin \
    "+$(git -C "$root/remote.git" rev-parse feature):refs/remotes/pull/1/merge"
  git -C "$root/checkout" checkout -q --detach refs/remotes/pull/1/merge
  write_pr_event "$root" owner/repo
}

function write_pr_event() {
  echo "{\"pull_request\":{\"number\":1,\"head\":{\"ref\":\"feature\",\"repo\":{\"full_name\":\"$2\"}}}}" > "$1/event.json"
}

function run_autofix() {
  (cd "$1/checkout" && AUTOFIX=true POST_COMMENT=false GITHUB_REPOSITORY=owner/repo \
    GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$1/event.json" bash "$CHECK" 2>&1)
}

function test_autofix_pushes_fix_to_pr_branch() {
  local dir
  dir=$(setup_dir)
  setup_pr_checkout "$dir"

  local output
  local exit_code=0
  output=$(run_autofix "$dir") || exit_code=$?

  assert_equals 0 "$exit_code"
  assert_contains "Pushed formatting fix to feature." "$output"
  assert_contains "func main() {" "$(git -C "$dir/remote.git" show feature:main.go)"
  rm -rf "$dir"
}

function test_autofix_fails_when_push_is_rejected() {
  local dir
  dir=$(setup_dir)
  setup_pr_checkout "$dir"
  printf '#!/bin/sh\nexit 1\n' > "$dir/remote.git/hooks/pre-receive"
  chmod +x "$dir/remote.git/hooks/pre-receive"

  local output
  local exit_code=0
  output=$(run_autofix "$dir") || exit_code=$?

  assert_equals 1 "$exit_code"
  assert_contains "::warning::Autofix failed: could not push to feature" "$output"
  assert_not_contains "Pushed formatting fix" "$output"
  rm -rf "$dir"
}

function test_autofix_commits_only_formatted_files() {
  local dir
  dir=$(setup_dir)
  setup_pr_checkout "$dir"
  echo "build output" > "$dir/checkout/artifact.txt"
  printf 'package main\n\nfunc generated(){\n}\n' > "$dir/checkout/untracked.go"

  local exit_code=0
  run_autofix "$dir" > /dev/null || exit_code=$?

  assert_equals 0 "$exit_code"
  assert_equals "main.go" "$(git -C "$dir/remote.git" diff --name-only main feature)"
  assert_contains "func main() {" "$(git -C "$dir/remote.git" show feature:main.go)"
  rm -rf "$dir"
}

function test_autofix_skips_fork_prs() {
  local dir
  dir=$(setup_dir)
  setup_pr_checkout "$dir"
  write_pr_event "$dir" fork/repo
  local before
  before=$(git -C "$dir/remote.git" rev-parse feature)

  local output
  local exit_code=0
  output=$(run_autofix "$dir") || exit_code=$?

  assert_equals 1 "$exit_code"
  assert_contains "::warning::Autofix is not supported for pull requests from forks." "$output"
  assert_equals "$before" "$(git -C "$dir/remote.git" rev-parse feature)"
  rm -rf "$dir"
}
