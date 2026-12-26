#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"

# Keep every readiness step offline: remove provider credentials and do not add
# hosted, live or key-stdin checks to this script.
unset OPENCODE_API_KEY OPENCODE_GO_API_KEY OPENAI_API_KEY ANTHROPIC_API_KEY DEEPSEEK_API_KEY

log_dir="$root/.build/readiness"
rm -rf "$log_dir"
mkdir -p "$log_dir"

run_step() {
  local name="$1"
  shift
  local log="$log_dir/$name.log"
  local codes=()

  printf '\n==> %s\n' "$name"
  printf '    command:'
  printf ' %q' "$@"
  printf '\n'

  set +e
  "$@" 2>&1 | tee "$log"
  codes=("${PIPESTATUS[@]}")
  set -e

  local status="${codes[0]:-1}"
  local tee_status="${codes[1]:-1}"
  if (( status == 0 && tee_status != 0 )); then
    status="$tee_status"
  fi
  if (( status != 0 )); then
    printf '\nFAILED: %s (exit %d). Full output: %s\n' "$name" "$status" "$log" >&2
    exit "$status"
  fi
}

run_step "00-check-privacy" "$root/scripts/check-privacy.sh"
run_step "00a-check-readonly" python3 "$root/scripts/check-readonly-offline.py" "$root"
run_step "01-openfall-checks" swift run OpenfallChecks
run_step "02-build-openfall" swift build --product Openfall

exe="$root/.build/debug/Openfall"
if [[ ! -x "$exe" ]]; then
  printf '\nFAILED: debug executable not found at %s\n' "$exe" >&2
  exit 1
fi

run_step "03-check-intake" "$exe" --check-intake
run_step "04-check-percentage" "$exe" --sample-calculator --check-percentage
run_step "05-check-sequence" "$exe" --check-sequence
run_step "06-check-batch" "$exe" --check-batch
run_step "07-check-search" "$exe" --check-search
run_step "08-check-search-plan" "$exe" --check-search-plan
run_step "09-check-workflows" "$exe" --check-workflows
run_step "10-check-cancel" "$exe" --check-cancel

spoken="$log_dir/spoken"
mkdir -p "$spoken"
speak() { say -o "$spoken/$1.wav" --data-format=LEI16@16000 "$2"; }
speak brave "Open Brave"
speak open "Open"
speak name "Brave"
speak more "and search for the weather in Paris"
speak task "Find the available MacBook Pro configurations"
speak wake "Hey Windwake, open Notes"
speak wakehalf "Hey Windwake, open"
speak stop "Stop"
run_step "11-check-agent-ui" "$exe" --check-agent-ui "$log_dir/agent-ui"
run_step "12-check-bar" "$exe" --check-bar "$spoken"

printf '\nAll offline readiness checks passed. Per-step logs: %s\n' "$log_dir"
