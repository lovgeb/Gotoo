#!/usr/bin/env bash
# Verify parity between CI/Lint workflow gate job names and the phased
# required_status_checks definitions in scripts/verify-main-ruleset.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

LINT_WORKFLOW="${REPO_ROOT}/.github/workflows/lint.yml"
CI_WORKFLOW="${REPO_ROOT}/.github/workflows/ci.yml"
RULESET_SCRIPT="${REPO_ROOT}/scripts/verify-main-ruleset.sh"

EXPECTED_LINT_GATE="lint-gate"
EXPECTED_CI_GATE="ci-gate"

usage() {
  cat <<'EOF'
Usage: scripts/check-ruleset-gate-parity.sh [options]

Verify that:
  1. .github/workflows/lint.yml defines job 'lint-gate' with 'name: lint-gate'.
  2. .github/workflows/ci.yml defines job 'ci-gate' with 'name: ci-gate'.
  3. Both gate names match the phase1 and phase2 definitions (both plan and
     verify modes) in scripts/verify-main-ruleset.sh.

Options:
  --lint-workflow <path>   Path to lint workflow YAML (default: .github/workflows/lint.yml)
  --ci-workflow <path>     Path to CI workflow YAML (default: .github/workflows/ci.yml)
  --ruleset-script <path>  Path to ruleset script (default: scripts/verify-main-ruleset.sh)
  -h, --help               Show this help message
EOF
}

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

require_cmd() {
  local cmd="$1"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    die "Required command not found in PATH: ${cmd}"
  fi
}

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --lint-workflow)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          die "--lint-workflow requires a file path"
        fi
        LINT_WORKFLOW="$2"
        shift
        ;;
      --lint-workflow=*)
        LINT_WORKFLOW="${1#*=}"
        if [ -z "$LINT_WORKFLOW" ]; then
          die "--lint-workflow requires a file path"
        fi
        ;;
      --ci-workflow)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          die "--ci-workflow requires a file path"
        fi
        CI_WORKFLOW="$2"
        shift
        ;;
      --ci-workflow=*)
        CI_WORKFLOW="${1#*=}"
        if [ -z "$CI_WORKFLOW" ]; then
          die "--ci-workflow requires a file path"
        fi
        ;;
      --ruleset-script)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          die "--ruleset-script requires a file path"
        fi
        RULESET_SCRIPT="$2"
        shift
        ;;
      --ruleset-script=*)
        RULESET_SCRIPT="${1#*=}"
        if [ -z "$RULESET_SCRIPT" ]; then
          die "--ruleset-script requires a file path"
        fi
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown argument: $1 (run with --help for usage)"
        ;;
    esac
    shift
  done
}

extract_workflow_job_name() {
  local workflow_path="$1"
  local job_id="$2"

  if [ ! -r "$workflow_path" ]; then
    printf '[FAIL] Cannot read workflow file: %s\n' "$workflow_path" >&2
    return 1
  fi

  ruby -EUTF-8 -ryaml -e '
    path, job_id = ARGV
    data = YAML.safe_load(File.read(path), aliases: true)
    unless data.is_a?(Hash) && data["jobs"].is_a?(Hash)
      warn "Workflow #{path} does not define a top-level jobs mapping."
      exit 1
    end
    job = data["jobs"][job_id]
    unless job.is_a?(Hash)
      warn "Workflow #{path} does not define job '\''#{job_id}'\''."
      exit 1
    end
    name = job["name"]
    unless name.is_a?(String) && !name.empty?
      warn "Job '\''#{job_id}'\'' in #{path} must define a non-empty string '\''name:'\''."
      exit 1
    end
    print name
  ' "$workflow_path" "$job_id"
}

make_ruleset_payload() {
  local checks_json="$1"
  jq -n --argjson checks "$checks_json" '
    {
      name: "Protect main branch",
      target: "branch",
      enforcement: "active",
      rules: (
        [
          {type: "deletion"},
          {type: "non_fast_forward"},
          {type: "pull_request"}
        ]
        + (if ($checks | length) > 0 then
            [{
              type: "required_status_checks",
              parameters: {
                strict_required_status_checks_policy: false,
                do_not_enforce_on_create: false,
                required_status_checks: ($checks | map({context: .}))
              }
            }]
          else
            []
          end)
      )
    }
  '
}

extract_plan_contexts() {
  local planned_json="$1"
  printf '%s' "$planned_json" | jq -c '
    (.rules // [])
    | map(select(.type == "required_status_checks"))
    | first
    | (.parameters.required_status_checks // [])
    | map(.context)
  '
}

main() {
  parse_args "$@"
  require_cmd ruby
  require_cmd jq
  require_cmd bash

  if [ ! -r "$RULESET_SCRIPT" ]; then
    die "Cannot read ruleset script: ${RULESET_SCRIPT}"
  fi

  local failed=0
  local lint_gate_name=""
  local ci_gate_name=""

  if lint_gate_name="$(extract_workflow_job_name "$LINT_WORKFLOW" "$EXPECTED_LINT_GATE")"; then
    if [ "$lint_gate_name" = "$EXPECTED_LINT_GATE" ]; then
      printf '[PASS] %s defines job "%s" with name "%s"\n' "$LINT_WORKFLOW" "$EXPECTED_LINT_GATE" "$lint_gate_name"
    else
      printf '[FAIL] %s job "%s" has name "%s" (expected "%s")\n' "$LINT_WORKFLOW" "$EXPECTED_LINT_GATE" "$lint_gate_name" "$EXPECTED_LINT_GATE" >&2
      failed=1
    fi
  else
    printf '[FAIL] %s is missing valid job "%s" name definition\n' "$LINT_WORKFLOW" "$EXPECTED_LINT_GATE" >&2
    failed=1
  fi

  if ci_gate_name="$(extract_workflow_job_name "$CI_WORKFLOW" "$EXPECTED_CI_GATE")"; then
    if [ "$ci_gate_name" = "$EXPECTED_CI_GATE" ]; then
      printf '[PASS] %s defines job "%s" with name "%s"\n' "$CI_WORKFLOW" "$EXPECTED_CI_GATE" "$ci_gate_name"
    else
      printf '[FAIL] %s job "%s" has name "%s" (expected "%s")\n' "$CI_WORKFLOW" "$EXPECTED_CI_GATE" "$ci_gate_name" "$EXPECTED_CI_GATE" >&2
      failed=1
    fi
  else
    printf '[FAIL] %s is missing valid job "%s" name definition\n' "$CI_WORKFLOW" "$EXPECTED_CI_GATE" >&2
    failed=1
  fi

  if [ "$failed" -ne 0 ]; then
    printf 'Gate-name parity check failed.\n' >&2
    exit 1
  fi

  local baseline_with_ci_payload
  baseline_with_ci_payload="$(make_ruleset_payload "$(jq -nc --arg c "$ci_gate_name" '[$c]')")"

  local baseline_empty_payload
  baseline_empty_payload="$(make_ruleset_payload '[]')"

  local phase1_only_payload
  phase1_only_payload="$(make_ruleset_payload "$(jq -nc --arg l "$lint_gate_name" '[$l]')")"

  local phase2_both_payload
  phase2_both_payload="$(make_ruleset_payload "$(jq -nc --arg l "$lint_gate_name" --arg c "$ci_gate_name" '[$l, $c]')")"

  local expected_phase1_json
  expected_phase1_json="$(jq -nc --arg l "$lint_gate_name" '[$l]')"

  local expected_phase2_json
  expected_phase2_json="$(jq -nc --arg l "$lint_gate_name" --arg c "$ci_gate_name" '[$l, $c]')"

  local plan_phase1_payload
  local plan_phase1_contexts
  if plan_phase1_payload="$(printf '%s' "$baseline_with_ci_payload" | bash "$RULESET_SCRIPT" plan --phase phase1 --input -)"; then
    plan_phase1_contexts="$(extract_plan_contexts "$plan_phase1_payload")"
    if [ "$plan_phase1_contexts" = "$expected_phase1_json" ]; then
      printf '[PASS] %s plan --phase phase1 outputs required_status_checks %s\n' "$RULESET_SCRIPT" "$plan_phase1_contexts"
    else
      printf '[FAIL] %s plan --phase phase1 outputs %s (expected %s)\n' "$RULESET_SCRIPT" "$plan_phase1_contexts" "$expected_phase1_json" >&2
      failed=1
    fi
  else
    printf '[FAIL] %s plan --phase phase1 exited non-zero\n' "$RULESET_SCRIPT" >&2
    failed=1
  fi

  local plan_phase2_payload
  local plan_phase2_contexts
  if plan_phase2_payload="$(printf '%s' "$baseline_empty_payload" | bash "$RULESET_SCRIPT" plan --phase phase2 --input -)"; then
    plan_phase2_contexts="$(extract_plan_contexts "$plan_phase2_payload")"
    if [ "$plan_phase2_contexts" = "$expected_phase2_json" ]; then
      printf '[PASS] %s plan --phase phase2 outputs required_status_checks %s\n' "$RULESET_SCRIPT" "$plan_phase2_contexts"
    else
      printf '[FAIL] %s plan --phase phase2 outputs %s (expected %s)\n' "$RULESET_SCRIPT" "$plan_phase2_contexts" "$expected_phase2_json" >&2
      failed=1
    fi
  else
    printf '[FAIL] %s plan --phase phase2 exited non-zero\n' "$RULESET_SCRIPT" >&2
    failed=1
  fi

  if printf '%s' "$phase1_only_payload" | bash "$RULESET_SCRIPT" verify --phase phase1 --input - >/dev/null 2>&1; then
    printf '[PASS] %s verify --phase phase1 accepts [%s]\n' "$RULESET_SCRIPT" "$lint_gate_name"
  else
    printf '[FAIL] %s verify --phase phase1 rejected payload containing [%s]\n' "$RULESET_SCRIPT" "$lint_gate_name" >&2
    failed=1
  fi

  if printf '%s' "$baseline_empty_payload" | bash "$RULESET_SCRIPT" verify --phase phase1 --input - >/dev/null 2>&1; then
    printf '[FAIL] %s verify --phase phase1 unexpectedly accepted payload missing "%s"\n' "$RULESET_SCRIPT" "$lint_gate_name" >&2
    failed=1
  else
    printf '[PASS] %s verify --phase phase1 rejects payload missing "%s"\n' "$RULESET_SCRIPT" "$lint_gate_name"
  fi

  if printf '%s' "$phase2_both_payload" | bash "$RULESET_SCRIPT" verify --phase phase1 --input - >/dev/null 2>&1; then
    printf '[FAIL] %s verify --phase phase1 unexpectedly accepted premature "%s"\n' "$RULESET_SCRIPT" "$ci_gate_name" >&2
    failed=1
  else
    printf '[PASS] %s verify --phase phase1 rejects premature "%s"\n' "$RULESET_SCRIPT" "$ci_gate_name"
  fi

  if printf '%s' "$phase2_both_payload" | bash "$RULESET_SCRIPT" verify --phase phase2 --input - >/dev/null 2>&1; then
    printf '[PASS] %s verify --phase phase2 accepts [%s, %s]\n' "$RULESET_SCRIPT" "$lint_gate_name" "$ci_gate_name"
  else
    printf '[FAIL] %s verify --phase phase2 rejected payload containing [%s, %s]\n' "$RULESET_SCRIPT" "$lint_gate_name" "$ci_gate_name" >&2
    failed=1
  fi

  if printf '%s' "$phase1_only_payload" | bash "$RULESET_SCRIPT" verify --phase phase2 --input - >/dev/null 2>&1; then
    printf '[FAIL] %s verify --phase phase2 unexpectedly accepted payload missing "%s"\n' "$RULESET_SCRIPT" "$ci_gate_name" >&2
    failed=1
  else
    printf '[PASS] %s verify --phase phase2 rejects payload missing "%s"\n' "$RULESET_SCRIPT" "$ci_gate_name"
  fi

  if printf '%s' "$baseline_with_ci_payload" | bash "$RULESET_SCRIPT" verify --phase phase2 --input - >/dev/null 2>&1; then
    printf '[FAIL] %s verify --phase phase2 unexpectedly accepted payload missing "%s"\n' "$RULESET_SCRIPT" "$lint_gate_name" >&2
    failed=1
  else
    printf '[PASS] %s verify --phase phase2 rejects payload missing "%s"\n' "$RULESET_SCRIPT" "$lint_gate_name"
  fi

  if [ "$failed" -ne 0 ]; then
    printf 'Gate-name parity check failed.\n' >&2
    exit 1
  fi

  printf 'Gate-name parity check passed.\n'
}

main "$@"
