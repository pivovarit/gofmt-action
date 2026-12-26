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

function annotation_path_for() {
  local dir
  dir=$(setup_dir)
  printf 'package main\n\nfunc main(){\n}\n' > "$dir/main.go"
  (cd "$dir" && WORKING_DIRECTORY="$1" FORMATTER=gofmt bash "$CHECK" 2>&1) \
    | sed -n 's/^::error file=\([^,]*\),.*/\1/p'
  rm -rf "$dir"
}

function test_annotation_paths_are_relative_to_repository_root() {
  assert_equals "main.go" "$(annotation_path_for .)"
  assert_equals "main.go" "$(annotation_path_for ./)"
  assert_equals "sub/main.go" "$(annotation_path_for sub)"
  assert_equals "sub/main.go" "$(annotation_path_for sub/)"
  assert_equals "sub/main.go" "$(annotation_path_for ./sub)"
  assert_equals "sub/dir/main.go" "$(annotation_path_for ./sub/dir/)"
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

# Fake curl: GETs return the given comments, every call is logged, DELETEs exit with the given code.
function run_clean_with_comments() {
  local dir=$1 comments=$2 delete_status=${3:-0}
  mkdir -p "$dir/bin" "$dir/src"
  printf 'package main\n' > "$dir/src/main.go"
  echo "$comments" > "$dir/comments.json"
  echo '{"pull_request":{"number":1}}' > "$dir/event.json"
  cat > "$dir/bin/curl" << EOF
#!/usr/bin/env bash
echo "\$*" >> "$dir/calls.log"
[[ " \$* " == *" -X "* ]] && exit $delete_status
cat "$dir/comments.json"
EOF
  chmod +x "$dir/bin/curl"
  (cd "$dir/src" && PATH="$dir/bin:$PATH" GITHUB_TOKEN=token GITHUB_API_URL=http://localhost \
    GITHUB_REPOSITORY=owner/repo GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$dir/event.json" \
    bash "$CHECK" 2>&1)
}

function test_clean_run_deletes_stale_comment() {
  local dir
  dir=$(setup_dir)

  local output
  local exit_code=0
  output=$(run_clean_with_comments "$dir" '[{"id":7,"body":"hi"},{"id":42,"body":"<!-- gofmt-action -->\nold"}]') || exit_code=$?

  assert_equals 0 "$exit_code"
  assert_contains "Removed outdated PR comment." "$output"
  assert_contains "-X DELETE" "$(cat "$dir/calls.log")"
  assert_contains "http://localhost/repos/owner/repo/issues/comments/42" "$(cat "$dir/calls.log")"
  rm -rf "$dir"
}

function test_clean_run_leaves_other_comments_alone() {
  local dir
  dir=$(setup_dir)

  local exit_code=0
  run_clean_with_comments "$dir" '[{"id":7,"body":"hi"}]' > /dev/null || exit_code=$?

  assert_equals 0 "$exit_code"
  assert_contains "issues/1/comments" "$(cat "$dir/calls.log")"
  assert_not_contains "DELETE" "$(cat "$dir/calls.log")"
  rm -rf "$dir"
}

function test_clean_run_passes_when_comment_cannot_be_deleted() {
  local dir
  dir=$(setup_dir)

  local output
  local exit_code=0
  output=$(run_clean_with_comments "$dir" '[{"id":42,"body":"<!-- gofmt-action -->\nold"}]' 22) || exit_code=$?

  assert_equals 0 "$exit_code"
  assert_contains "::warning::Could not remove outdated PR comment" "$output"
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

function test_vendored_code_is_skipped() {
  local dir
  dir=$(setup_dir)
  mkdir -p "$dir/vendor/example.com/dep"
  echo '# example.com/dep v1.0.0' > "$dir/vendor/modules.txt"
  printf 'package dep\n\nfunc dep(){\n}\n' > "$dir/vendor/example.com/dep/dep.go"

  local output
  local exit_code=0
  output=$(cd "$dir" && FORMATTER=gofmt bash "$CHECK" 2>&1 < /dev/null) || exit_code=$?

  assert_equals 0 "$exit_code"
  assert_contains "All Go files are properly formatted." "$output"

  printf 'package main\n\nfunc main(){\n}\n' > "$dir/main.go"
  exit_code=0
  output=$(cd "$dir" && FORMATTER=gofmt bash "$CHECK" 2>&1) || exit_code=$?

  assert_equals 1 "$exit_code"
  assert_contains "::error file=main.go,line=3" "$output"
  assert_not_contains "vendor/" "$output"
  rm -rf "$dir"
}

function test_first_party_package_named_vendor_is_checked() {
  local dir
  dir=$(setup_dir)
  mkdir -p "$dir/internal/vendor"
  printf 'package vendor\n\nfunc v(){\n}\n' > "$dir/internal/vendor/v.go"

  local output
  local exit_code=0
  output=$(cd "$dir" && FORMATTER=gofmt bash "$CHECK" 2>&1) || exit_code=$?

  assert_equals 1 "$exit_code"
  assert_contains "::error file=internal/vendor/v.go,line=3" "$output"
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

function test_syntax_error_is_reported_as_such() {
  local dir
  dir=$(setup_dir)
  printf 'package main\n\nfunc main( {\n' > "$dir/broken.go"

  local output
  local exit_code=0
  output=$(cd "$dir" && WORKING_DIRECTORY=sub FORMATTER=gofmt bash "$CHECK" 2>&1) || exit_code=$?

  assert_equals 1 "$exit_code"
  assert_contains "::error file=sub/broken.go,line=3,col=12,title=gofmt::expected ')', found '{'" "$output"
  assert_contains "gofmt could not process some files." "$output"
  assert_not_contains "Found formatting issues" "$output"
  rm -rf "$dir"
}

function test_syntax_error_does_not_hide_formatting_issues() {
  local dir
  dir=$(setup_dir)
  printf 'package main\n\nfunc main( {\n' > "$dir/broken.go"
  printf 'package main\n\nfunc main(){\n}\n' > "$dir/dirty.go"

  local output
  local exit_code=0
  output=$(cd "$dir" && FORMATTER=gofmt bash "$CHECK" 2>&1) || exit_code=$?

  assert_equals 1 "$exit_code"
  assert_contains "::error file=broken.go,line=3,col=12" "$output"
  assert_contains "::error file=dirty.go,line=3" "$output"
  assert_contains "Found formatting issues in 1 file(s)." "$output"
  rm -rf "$dir"
}

function test_formatter_crash_fails() {
  local dir
  dir=$(setup_dir)
  mkdir "$dir/bin"
  printf '#!/bin/sh\nexit 137\n' > "$dir/bin/gofmt"
  chmod +x "$dir/bin/gofmt"

  local output
  local exit_code=0
  output=$(cd "$dir" && PATH="$dir/bin:$PATH" FORMATTER=gofmt bash "$CHECK" 2>&1) || exit_code=$?

  assert_equals 1 "$exit_code"
  assert_contains "::error::gofmt exited with status 137" "$output"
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

# Fake curl: GETs return no comments, writes save their payload and exit with the given code.
function stub_comment_api() {
  mkdir -p "$1/bin"
  cat > "$1/bin/curl" << EOF
#!/usr/bin/env bash
[[ " \$* " == *" -X "* ]] || { echo '[]'; exit 0; }
while [[ \$# -gt 0 ]]; do
  if [[ "\$1" == "-d" ]]; then
    if [[ "\$2" == "@-" ]]; then cat; else printf '%s' "\$2"; fi > "$1/payload.json"
  fi
  shift
done
exit $2
EOF
  chmod +x "$1/bin/curl"
  echo '{"pull_request":{"number":1}}' > "$1/event.json"
}

function run_with_comment_api() {
  (cd "$1/src" && PATH="$1/bin:$PATH" GITHUB_TOKEN=token GITHUB_API_URL=http://localhost \
    GITHUB_REPOSITORY=owner/repo GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="$1/event.json" \
    bash "$CHECK" 2>&1)
}

function test_failed_pr_comment_is_only_a_warning() {
  local dir
  dir=$(setup_dir)
  mkdir "$dir/src"
  printf 'package main\n\nfunc main(){\n}\n' > "$dir/src/main.go"
  stub_comment_api "$dir" 22

  local output
  local exit_code=0
  output=$(run_with_comment_api "$dir") || exit_code=$?

  assert_equals 1 "$exit_code"
  assert_contains "::warning::Could not post PR comment" "$output"
  assert_not_contains "Posted PR comment." "$output"
  rm -rf "$dir"
}

function test_small_diff_is_posted_in_full() {
  local dir
  dir=$(setup_dir)
  mkdir "$dir/src"
  printf 'package main\n\nfunc main(){\n}\n' > "$dir/src/main.go"
  stub_comment_api "$dir" 0

  local output
  output=$(run_with_comment_api "$dir") || true

  local body
  body=$(jq -r .body "$dir/payload.json")
  assert_contains "Posted PR comment." "$output"
  assert_contains "+func main() {" "$body"
  assert_not_contains "Diff truncated" "$body"
  rm -rf "$dir"
}

function test_large_diff_is_truncated_in_pr_comment() {
  local dir
  dir=$(setup_dir)
  mkdir "$dir/src"
  {
    echo 'package main'
    for i in $(seq 1 4000); do echo "func f$i(){}"; done
  } > "$dir/src/main.go"
  stub_comment_api "$dir" 0

  local output
  output=$(run_with_comment_api "$dir" | tail -n 1) || true

  assert_contains "Posted PR comment." "$output"
  assert_less_than 65536 "$(jq '.body | length' "$dir/payload.json")"
  assert_contains "Diff truncated" "$(jq -r .body "$dir/payload.json" | tail -n 8)"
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
