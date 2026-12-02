#!/usr/bin/env bash

# Run example scripts for model discovery, chat/code completions, and embeddings.
# Load configuration from the repository-root .env or environment.
# Requires: bash, curl, jq, and TUDELFT_TULIP_API_KEY.
#
# Usage:
#   bash tests/smoke.sh
#   bash tests/smoke.sh --loop 3
#
# Write results to tests/logs/. Exit nonzero if any check fails.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

if [ -f "${REPO_ROOT}/.env" ]; then
  # shellcheck disable=SC1090
  source "${REPO_ROOT}/.env"
fi

: "${TUDELFT_TULIP_API_KEY:?Set TUDELFT_TULIP_API_KEY in .env or environment}"

export TUDELFT_TULIP_BASE_URL="${TUDELFT_TULIP_BASE_URL:-https://api.tulip.tudelft.nl}"
export TUDELFT_TULIP_API_KEY

chat_alias="${TUDELFT_TULIP_CHAT_ALIAS:-chat}"
code_alias="${TUDELFT_TULIP_CODE_ALIAS:-code}"
embed_alias="${TUDELFT_TULIP_EMBED_ALIAS:-embed}"

LOOP_COUNT=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    --loop)
      [[ $# -ge 2 ]] || { echo "--loop requires a value" >&2; exit 2; }
      LOOP_COUNT="$2"
      shift 2
      ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

[[ "${LOOP_COUNT}" =~ ^[0-9]+$ ]] || { echo "--loop must be an integer" >&2; exit 2; }
[[ "${LOOP_COUNT}" -gt 0 ]] || { echo "--loop must be >= 1" >&2; exit 2; }

LOG_DIR="${SCRIPT_DIR}/logs"
mkdir -p "${LOG_DIR}"
LOG_FILE="${LOG_DIR}/smoke-$(date +%d%m%y-%H%M).log"
: > "${LOG_FILE}"

check_chat_content() {
  jq -e '
    .choices as $choices |
    ($choices | type == "array" and length > 0) and
    ($choices[0].message | type == "object") and
    (
      ($choices[0].message.content? | type == "string" and length > 0) or
      ($choices[0].message.reasoning_content? | type == "string" and length > 0) or
      ($choices[0].message.tool_calls? | type == "array" and length > 0)
    )
  ' >/dev/null
}

check_models_list() {
  jq -e '.data | type == "array" and length > 0 and all(.[]; .id? != null)' >/dev/null
}

# The embedding example prints a summary rather than the raw API response.
check_embedding_summary() {
  jq -e '.n == 1 and (.dim | type == "number" and . > 0)' >/dev/null
}

# Run unchanged copies so examples cannot reload the real .env and override
# the model selected for each check. Credentials stay in the environment.
EXAMPLE_DIR="$(mktemp -d)"
cleanup() {
  rm -f "${EXAMPLE_DIR}/examples/curl-check-models.sh" \
    "${EXAMPLE_DIR}/examples/curl-chat-completions.sh" \
    "${EXAMPLE_DIR}/examples/curl-embedding.sh"
  rmdir "${EXAMPLE_DIR}/examples" "${EXAMPLE_DIR}"
}
trap cleanup EXIT
mkdir "${EXAMPLE_DIR}/examples"
for script in curl-check-models.sh curl-chat-completions.sh curl-embedding.sh; do
  cp "${REPO_ROOT}/examples/${script}" "${EXAMPLE_DIR}/examples/${script}"
done

run_example() {
  local script="$1"
  local alias="$2"
  TUDELFT_TULIP_MODEL_ALIAS="${alias}" bash -o pipefail "${EXAMPLE_DIR}/${script}"
}

run_and_check() {
  local title="$1"
  local checker="$2"
  local reference_script="$3"
  local alias="$4"
  local output_file

  output_file="$(mktemp)"
  printf '%-40s' "${title} ..."
  printf '\n== %s ==\n' "${title}" >> "${LOG_FILE}"
  printf 'example_script: %s\n' "${reference_script}" >> "${LOG_FILE}"

  if ! run_example "${reference_script}" "${alias}" >"${output_file}" 2>>"${LOG_FILE}"; then
    cat "${output_file}" >> "${LOG_FILE}"
    rm -f "${output_file}"
    echo "FAIL" | tee -a "${LOG_FILE}"
    return 1
  fi

  cat "${output_file}" >> "${LOG_FILE}"

  if ! "${checker}" < "${output_file}"; then
    rm -f "${output_file}"
    echo "FAIL" | tee -a "${LOG_FILE}"
    return 1
  fi

  rm -f "${output_file}"
  echo "PASS" | tee -a "${LOG_FILE}"
}

FAILED_TOTAL=0

for ((run = 1; run <= LOOP_COUNT; run++)); do
  FAILED_RUN=0
  [[ "${LOOP_COUNT}" -gt 1 ]] && echo "--- Run ${run}/${LOOP_COUNT} ---"
  printf '\n--- Run %s/%s ---\n' "${run}" "${LOOP_COUNT}" >> "${LOG_FILE}"

  if ! run_and_check "Models"      check_models_list      "examples/curl-check-models.sh"     "${chat_alias}"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_check "Chat completion"  check_chat_content     "examples/curl-chat-completions.sh"  "${chat_alias}"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_check "Code completion"  check_chat_content     "examples/curl-chat-completions.sh"  "${code_alias}"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_check "Embeddings"       check_embedding_summary "examples/curl-embedding.sh"         "${embed_alias}"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi

  if [[ "${FAILED_RUN}" -gt 0 ]]; then
    echo "Run ${run}/${LOOP_COUNT}: ${FAILED_RUN} failed test(s)."
  fi
done

echo
if [[ "${FAILED_TOTAL}" -gt 0 ]]; then
  echo "Smoke tests completed with ${FAILED_TOTAL} failure(s).  Log: ${LOG_FILE}"
  exit 1
elif [[ "${LOOP_COUNT}" -gt 1 ]]; then
  echo "${LOOP_COUNT}/${LOOP_COUNT} runs passed.  Log: ${LOG_FILE}"
else
  echo "Smoke tests passed.  Log: ${LOG_FILE}"
fi
