#!/usr/bin/env bash

# Run all eight teaching/research demos, using their fixed chat/embed aliases.
# Usage: pixi run smoke-demos [--loop 3]
# Checks process exit status; the known batch embedding error produces WARN.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
if [[ -f "${REPO_ROOT}/.env" ]]; then
  source "${REPO_ROOT}/.env"
fi
: "${TUDELFT_TULIP_API_KEY:?Set TUDELFT_TULIP_API_KEY in .env or environment}"
export TUDELFT_TULIP_API_KEY
export TUDELFT_TULIP_BASE_URL="${TUDELFT_TULIP_BASE_URL:-https://api.tulip.tudelft.nl}"

LOOP_COUNT=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    --loop)
      [[ $# -ge 2 ]] || { echo '--loop requires a value' >&2; exit 2; }
      LOOP_COUNT="$2"
      shift 2
      ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done
[[ "$LOOP_COUNT" =~ ^[0-9]+$ ]] || { echo '--loop must be an integer' >&2; exit 2; }
LOOP_COUNT=$((10#$LOOP_COUNT))
[[ "$LOOP_COUNT" -gt 0 ]] || { echo '--loop must be >= 1' >&2; exit 2; }

mkdir -p "${SCRIPT_DIR}/logs"
LOG_FILE="$(mktemp "${SCRIPT_DIR}/logs/smoke-demos-$(date +%d%m%y-%H%M%S)-XXXXXX.log")"

is_known_batch_error() {
  local script="$1" status="$2" output_file="$3"
  case "$script" in
    python_research_embedding_search.py|python_teaching_embedding_search.py)
      [[ "$status" -eq 1 ]] &&
        grep -Eq "^openai\.InternalServerError: Error code: 500 - .*'message': 'Failed to fold embeddings stream'" "$output_file"
      ;;
    *) return 1 ;;
  esac
}

run_demo() {
  local alias="$1" runner="$2" script="$3"
  local status=0
  local output_file
  output_file="$(mktemp)"
  printf '%s (%s, fixed) ... ' "$script" "$alias"
  printf '\n== %s (%s, fixed) ==\nexample_script: examples/%s\n' \
    "$script" "$alias" "$script" >> "$LOG_FILE"

  if [[ "$runner" == python ]]; then
    pixi run --manifest-path "${REPO_ROOT}/pixi.toml" python \
      "${REPO_ROOT}/examples/${script}" > "$output_file" 2>&1 || status=$?
  else
    bash -o pipefail "${REPO_ROOT}/examples/${script}" > "$output_file" 2>&1 || status=$?
  fi

  cat "$output_file" >> "$LOG_FILE"
  if [[ "$status" -eq 0 ]]; then
    echo PASS | tee -a "$LOG_FILE"
    PASSED_TOTAL=$((PASSED_TOTAL + 1))
  elif is_known_batch_error "$script" "$status" "$output_file"; then
    echo "WARN: known batch embedding HTTP 500" | tee -a "$LOG_FILE"
    WARNED_TOTAL=$((WARNED_TOTAL + 1))
  else
    echo "FAIL (exit ${status})" | tee -a "$LOG_FILE"
    FAILED_TOTAL=$((FAILED_TOTAL + 1))
  fi
  rm -f "$output_file"
}

PASSED_TOTAL=0
WARNED_TOTAL=0
FAILED_TOTAL=0
for ((run = 1; run <= LOOP_COUNT; run++)); do
  printf '\n--- Run %s/%s ---\n' "$run" "$LOOP_COUNT" | tee -a "$LOG_FILE"
  run_demo chat bash curl-research-transcript-analysis.sh
  run_demo chat python python_research_transcript_analysis_stream.py
  run_demo chat python python_research_codebook_workflow.py
  run_demo embed python python_research_embedding_search.py
  run_demo chat bash curl-teaching-content-rewrite.sh
  run_demo chat python python_teaching_rewrite_stream.py
  run_demo chat python python_teaching_policy_workflow.py
  run_demo embed python python_teaching_embedding_search.py
done
printf '\nDemos summary: %s PASS, %s WARN, %s FAIL\n' "$PASSED_TOTAL" "$WARNED_TOTAL" "$FAILED_TOTAL" | tee -a "$LOG_FILE"
echo "Log: ${LOG_FILE}"
[[ "$FAILED_TOTAL" -eq 0 ]]
