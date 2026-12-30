#!/usr/bin/env bash
# Plan, apply, and verify phased required_status_checks updates on GitHub
# repository ruleset 29447647 ("Protect main branch") without dropping
# existing baseline rules (deletion, non_fast_forward, pull_request).
set -euo pipefail

REPO="lovgeb/Gotoo"
RULESET_ID="29447647"
PHASE="phase1"
MODE=""
INPUT_FILE=""
API_VERSION="2022-11-28"

usage() {
  cat <<'EOF'
Usage: scripts/verify-main-ruleset.sh <verify|plan|apply> [options]

Modes:
  verify   Read-only check that the ruleset is active, preserves baseline rules
           (deletion, non_fast_forward, pull_request), and enforces the status
           checks for the selected phase. Exits 0 on success, non-zero otherwise.
  plan     Fetch the current ruleset, merge required_status_checks for the
           selected phase without dropping existing rules, and print the PUT
           JSON payload to stdout without modifying GitHub state.
  apply    Fetch the live ruleset via gh api, validate the merged PUT payload,
           update the ruleset via gh api --method PUT, and verify the result.

Options:
  --phase <phase1|phase2>  Rollout phase (default: phase1)
                             phase1: require lint-gate only (do not require ci-gate yet)
                             phase2: require lint-gate and ci-gate
  --repo <owner/repo>      GitHub repository (default: lovgeb/Gotoo)
  --ruleset-id <id>        GitHub ruleset ID (default: 29447647)
  --input <path|->         Read ruleset JSON from file or stdin instead of gh api
                           (verify and plan modes only; disallowed in apply mode)
  -h, --help               Show this help message

Examples:
  ./scripts/verify-main-ruleset.sh plan --phase phase1
  ./scripts/verify-main-ruleset.sh apply --phase phase1
  ./scripts/verify-main-ruleset.sh verify --phase phase1
  ./scripts/verify-main-ruleset.sh plan --phase phase2
  ./scripts/verify-main-ruleset.sh apply --phase phase2
  ./scripts/verify-main-ruleset.sh verify --phase phase2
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
      verify|plan|apply)
        if [ -n "$MODE" ]; then
          die "Multiple modes specified: '${MODE}' and '$1'"
        fi
        MODE="$1"
        ;;
      --phase)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          die "--phase requires a value (phase1 or phase2)"
        fi
        PHASE="$2"
        shift
        ;;
      --phase=*)
        PHASE="${1#*=}"
        if [ -z "$PHASE" ]; then
          die "--phase requires a value (phase1 or phase2)"
        fi
        ;;
      --repo)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          die "--repo requires a value (owner/repo)"
        fi
        REPO="$2"
        shift
        ;;
      --repo=*)
        REPO="${1#*=}"
        if [ -z "$REPO" ]; then
          die "--repo requires a value (owner/repo)"
        fi
        ;;
      --ruleset-id)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          die "--ruleset-id requires a value"
        fi
        RULESET_ID="$2"
        shift
        ;;
      --ruleset-id=*)
        RULESET_ID="${1#*=}"
        if [ -z "$RULESET_ID" ]; then
          die "--ruleset-id requires a value"
        fi
        ;;
      --input)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          die "--input requires a file path or '-'"
        fi
        INPUT_FILE="$2"
        shift
        ;;
      --input=*)
        INPUT_FILE="${1#*=}"
        if [ -z "$INPUT_FILE" ]; then
          die "--input requires a file path or '-'"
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

  if [ -z "$MODE" ]; then
    usage >&2
    die "Missing mode: expected one of verify, plan, apply"
  fi

  case "$PHASE" in
    phase1|phase2)
      ;;
    *)
      die "Invalid --phase '${PHASE}': expected phase1 or phase2"
      ;;
  esac

  if [ "$MODE" = "apply" ] && [ -n "$INPUT_FILE" ]; then
    die "--input cannot be used with apply mode; apply always fetches the live ruleset"
  fi
}

fetch_ruleset() {
  if [ -n "$INPUT_FILE" ]; then
    if [ "$INPUT_FILE" = "-" ]; then
      cat
    else
      if [ ! -r "$INPUT_FILE" ]; then
        die "Cannot read input file: ${INPUT_FILE}"
      fi
      cat "$INPUT_FILE"
    fi
    return 0
  fi

  require_cmd gh
  gh api \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: ${API_VERSION}" \
    "repos/${REPO}/rulesets/${RULESET_ID}"
}

validate_json_object() {
  local payload="$1"
  if ! printf '%s' "$payload" | jq -e 'type == "object"' >/dev/null 2>&1; then
    die "Ruleset payload is not a valid JSON object"
  fi
}

build_merged_payload() {
  local current_json="$1"
  local phase="$2"
  local required_contexts_json
  local forbidden_contexts_json

  if [ "$phase" = "phase1" ]; then
    required_contexts_json='["lint-gate"]'
    forbidden_contexts_json='["ci-gate"]'
  else
    required_contexts_json='["lint-gate","ci-gate"]'
    forbidden_contexts_json='[]'
  fi

  validate_json_object "$current_json"

  if ! printf '%s' "$current_json" | jq -e '
    (.name | type == "string" and length > 0) and
    (.target | type == "string" and length > 0) and
    (.enforcement | type == "string" and length > 0)
  ' >/dev/null; then
    die "Ruleset JSON is missing required top-level fields (name, target, enforcement)"
  fi

  printf '%s' "$current_json" | jq \
    --argjson required "$required_contexts_json" \
    --argjson forbidden "$forbidden_contexts_json" '
    (.rules // []) as $existing_rules
    | ($existing_rules | map(select(.type != "required_status_checks"))) as $other_rules
    | ($existing_rules | map(select(.type == "required_status_checks")) | first // null) as $existing_rsc
    | (if $existing_rsc != null then ($existing_rsc.parameters // {}) else {} end) as $existing_params
    | (($existing_params.required_status_checks // [])
        | map(select((.context as $c | ($forbidden | index($c))) == null))
      ) as $kept_checks
    | (reduce $required[] as $ctx (
        $kept_checks;
        if any(.[]; .context == $ctx) then . else . + [{context: $ctx}] end
      )) as $merged_checks
    | ({
        strict_required_status_checks_policy: ($existing_params.strict_required_status_checks_policy // false),
        do_not_enforce_on_create: ($existing_params.do_not_enforce_on_create // false)
      }
      + $existing_params
      + {required_status_checks: $merged_checks}
      ) as $merged_params
    | ($other_rules + [{
        type: "required_status_checks",
        parameters: $merged_params
      }]) as $merged_rules
    | {
        name: .name,
        target: .target,
        enforcement: .enforcement
      }
      + (if has("bypass_actors") and .bypass_actors != null then {bypass_actors: .bypass_actors} else {} end)
      + (if has("conditions") and .conditions != null then {conditions: .conditions} else {} end)
      + {rules: $merged_rules}
  '
}

verify_ruleset_payload() {
  local payload="$1"
  local phase="$2"
  local failed=0
  local enforcement
  local rule_type
  local ctx
  local required_contexts=()

  validate_json_object "$payload"

  if [ "$phase" = "phase1" ]; then
    required_contexts=("lint-gate")
  else
    required_contexts=("lint-gate" "ci-gate")
  fi

  enforcement="$(printf '%s' "$payload" | jq -r '.enforcement // ""')"
  if [ "$enforcement" = "active" ]; then
    printf '[PASS] enforcement is active\n'
  else
    printf '[FAIL] enforcement is "%s" (expected "active")\n' "$enforcement" >&2
    failed=1
  fi

  for rule_type in deletion non_fast_forward pull_request; do
    if printf '%s' "$payload" | jq -e --arg t "$rule_type" '
      (.rules // []) | any(.type == $t)
    ' >/dev/null; then
      printf '[PASS] baseline rule "%s" is present\n' "$rule_type"
    else
      printf '[FAIL] baseline rule "%s" is missing\n' "$rule_type" >&2
      failed=1
    fi
  done

  if printf '%s' "$payload" | jq -e '
    (.rules // []) | any(.type == "required_status_checks")
  ' >/dev/null; then
    printf '[PASS] rule "required_status_checks" is present\n'
  else
    printf '[FAIL] rule "required_status_checks" is missing\n' >&2
    failed=1
  fi

  for ctx in "${required_contexts[@]}"; do
    if printf '%s' "$payload" | jq -e --arg c "$ctx" '
      (.rules // [])
      | map(select(.type == "required_status_checks"))
      | any((.parameters.required_status_checks // []) | any(.context == $c))
    ' >/dev/null; then
      printf '[PASS] required status check "%s" is configured\n' "$ctx"
    else
      printf '[FAIL] required status check "%s" is missing\n' "$ctx" >&2
      failed=1
    fi
  done

  if [ "$phase" = "phase1" ]; then
    if printf '%s' "$payload" | jq -e '
      (.rules // [])
      | map(select(.type == "required_status_checks"))
      | any((.parameters.required_status_checks // []) | any(.context == "ci-gate"))
    ' >/dev/null; then
      printf '[FAIL] status check "ci-gate" must not be required in phase1\n' >&2
      failed=1
    else
      printf '[PASS] status check "ci-gate" is not prematurely required in phase1\n'
    fi
  fi

  if [ "$failed" -ne 0 ]; then
    printf 'Verification failed for %s ruleset %s (%s).\n' "$REPO" "$RULESET_ID" "$phase" >&2
    return 1
  fi

  printf 'Verification passed for %s ruleset %s (%s).\n' "$REPO" "$RULESET_ID" "$phase"
  return 0
}

main() {
  parse_args "$@"
  require_cmd jq

  local current_json
  local merged_payload
  local updated_json

  current_json="$(fetch_ruleset)"

  case "$MODE" in
    verify)
      verify_ruleset_payload "$current_json" "$PHASE"
      ;;
    plan)
      build_merged_payload "$current_json" "$PHASE"
      ;;
    apply)
      merged_payload="$(build_merged_payload "$current_json" "$PHASE")"
      verify_ruleset_payload "$merged_payload" "$PHASE" >/dev/null
      require_cmd gh
      updated_json="$(
        printf '%s' "$merged_payload" | gh api \
          --method PUT \
          -H "Accept: application/vnd.github+json" \
          -H "X-GitHub-Api-Version: ${API_VERSION}" \
          "repos/${REPO}/rulesets/${RULESET_ID}" \
          --input -
      )"
      verify_ruleset_payload "$updated_json" "$PHASE"
      ;;
  esac
}

main "$@"
