#!/usr/bin/env bash

# Run the Bash and Python tutorial examples against the configured API.
# Include single-input and batch embeddings; the known batch HTTP 500 is WARN.
# Invoke smoke-logprobs.sh once per iteration for detailed logprobs validation.
# Invoke smoke-demos.sh once per iteration for teaching/research demos.
# Load configuration from the repository-root .env or environment.
# Run temporary copies of the examples with chat/code/embed settings.
# Requires: bash, curl, jq, Python dependencies, and TUDELFT_TULIP_API_KEY.
#
# Usage:
#   pixi run bash tests/smoke-full.sh
#   pixi run bash tests/smoke-full.sh --loop 3
#
# Write results to tests/logs/. Check example exit status; the logprobs suite
# also validates response contents and writes its own detailed log.
# Capture both nested suites' output and log paths in the full-suite log.
# Exit nonzero if any example or nested suite fails.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
EXAMPLES_DIR="$(cd -- "${SCRIPT_DIR}/../examples" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

if [ -f "${REPO_ROOT}/.env" ]; then
  # shellcheck disable=SC1090
  source "${REPO_ROOT}/.env"
fi

: "${TUDELFT_TULIP_API_KEY:?Set TUDELFT_TULIP_API_KEY in .env or environment}"

export TUDELFT_TULIP_BASE_URL="${TUDELFT_TULIP_BASE_URL:-https://api.tulip.tudelft.nl}"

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
LOG_FILE="${LOG_DIR}/smoke-full-$(date +%d%m%y-%H%M).log"
 : > "${LOG_FILE}"

TMP_REPO_ROOT="$(mktemp -d)"
TMP_EXAMPLES_DIR="${TMP_REPO_ROOT}/examples"
mkdir -p "${TMP_EXAMPLES_DIR}"
cp -a "${EXAMPLES_DIR}/." "${TMP_EXAMPLES_DIR}/"

cleanup() {
  rm -rf "${TMP_REPO_ROOT}"
}
trap cleanup EXIT

run_example() (
  local alias="$1"
  local runner="$2" # e.g. "bash" or "python"
  local script_path="$3"
  local relative_script_path
  local temp_script_path

  export TUDELFT_TULIP_API_KEY TUDELFT_TULIP_BASE_URL
  export TUDELFT_TULIP_MODEL_ALIAS="${alias}"
  relative_script_path="${script_path#${EXAMPLES_DIR}/}"
  temp_script_path="${TMP_EXAMPLES_DIR}/${relative_script_path}"

  if [[ "$runner" == python ]]; then
    pixi run --manifest-path "${REPO_ROOT}/pixi.toml" python "${temp_script_path}"
  else
    "$runner" -o pipefail "${temp_script_path}"
  fi
)

# Match only the observed error from the two batch examples.
is_known_batch_error() {
  local reference_script="$1" status="$2" output_file="$3"
  case "$reference_script" in
    examples/curl-embedding-batch.sh)
      [[ "$status" -eq 22 ]] &&
        grep -Eq '^curl: \(22\).*error: 500$' "$output_file" &&
        grep -Eq '"message"[[:space:]]*:[[:space:]]*"Failed to fold embeddings stream"' "$output_file" &&
        grep -Eq '"code"[[:space:]]*:[[:space:]]*500([,}]|[[:space:]]*$)' "$output_file"
      ;;
    examples/python_embedding_batch.py)
      [[ "$status" -eq 1 ]] &&
        grep -Eq "^openai\.InternalServerError: Error code: 500 - .*'message': 'Failed to fold embeddings stream'" "$output_file"
      ;;
    *) return 1 ;;
  esac
}

run_and_expect_success() {
  local title="$1"
  local reference_script="$2"
  shift 2
  local output_file
  local status=0

  output_file="$(mktemp)"
  printf '%-40s' "${title} ..."
  printf '\n== %s ==\n' "${title}" >> "${LOG_FILE}"
  printf 'reference_example: %s\n' "${reference_script}" >> "${LOG_FILE}"

  if "$@" >"${output_file}" 2>&1; then
    status=0
  else
    status=$?
  fi

  cat "${output_file}" >> "${LOG_FILE}"

  if [[ "$status" -eq 0 ]]; then
    echo "PASS" | tee -a "${LOG_FILE}"
  elif is_known_batch_error "$reference_script" "$status" "$output_file"; then
    echo "WARN: known batch embedding HTTP 500"
    echo "WARN: known batch embedding HTTP 500" >> "$LOG_FILE"
    ((WARNED_TOTAL+=1))
    status=0
  else
    echo "FAIL" | tee -a "${LOG_FILE}"
  fi
  if [[ "$reference_script" == "tests/smoke-logprobs.sh" ]]; then
    sed -n 's/^Logprobs summary:/  Logprobs summary:/p' "${output_file}"
  elif [[ "$reference_script" == "tests/smoke-demos.sh" ]]; then
    sed -n 's/^Demos summary:/  Demos summary:/p' "${output_file}"
  fi
  rm -f "${output_file}"
  return "$status"
}

WARNED_TOTAL=0
FAILED_TOTAL=0

for ((run = 1; run <= LOOP_COUNT; run++)); do
  FAILED_RUN=0
  [ "${LOOP_COUNT}" -gt 1 ] && echo "--- Run ${run}/${LOOP_COUNT} ---"
  printf '\n--- Run %s/%s ---\n' "${run}" "${LOOP_COUNT}" >> "${LOG_FILE}"

  if ! run_and_expect_success "Bash hello (chat, fixed)"                   "examples/curl-hello-tulip.sh"        run_example "chat"  bash   "${EXAMPLES_DIR}/curl-hello-tulip.sh"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Bash models"                                "examples/curl-check-models.sh"       run_example "${chat_alias}"  bash   "${EXAMPLES_DIR}/curl-check-models.sh"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Bash responses (${chat_alias})"             "examples/curl-responses-basic.sh"    run_example "${chat_alias}"  bash   "${EXAMPLES_DIR}/curl-responses-basic.sh"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Bash chat completion (${code_alias})"       "examples/curl-chat-completions.sh"   run_example "${code_alias}"  bash   "${EXAMPLES_DIR}/curl-chat-completions.sh"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Bash tool-call emission (${code_alias})"    "examples/curl-tool-call-emission.sh" run_example "${code_alias}"  bash   "${EXAMPLES_DIR}/curl-tool-call-emission.sh"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Bash tool-call loop (${code_alias})"        "examples/curl-tool-call-loop.sh"     run_example "${code_alias}"  bash   "${EXAMPLES_DIR}/curl-tool-call-loop.sh"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Bash embeddings (${embed_alias})"           "examples/curl-embedding.sh"          run_example "${embed_alias}" bash   "${EXAMPLES_DIR}/curl-embedding.sh"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Bash batch embeddings (${embed_alias})"     "examples/curl-embedding-batch.sh"    run_example "${embed_alias}" bash   "${EXAMPLES_DIR}/curl-embedding-batch.sh"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi

  if ! run_and_expect_success "Python hello (chat, fixed)"                 "examples/python_hello_tulip.py"        run_example "chat"  python "${EXAMPLES_DIR}/python_hello_tulip.py"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Python responses basic (${chat_alias})"     "examples/python_responses_basic.py"    run_example "${chat_alias}"  python "${EXAMPLES_DIR}/python_responses_basic.py"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Python responses async (${chat_alias})"     "examples/python_responses_async.py"    run_example "${chat_alias}"  python "${EXAMPLES_DIR}/python_responses_async.py"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Python responses stream (${chat_alias})"    "examples/python_responses_stream.py"   run_example "${chat_alias}"  python "${EXAMPLES_DIR}/python_responses_stream.py"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Python chat completion (${code_alias})"     "examples/python_chat_completions.py"   run_example "${code_alias}"  python "${EXAMPLES_DIR}/python_chat_completions.py"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Python tool-call emission (${code_alias})"  "examples/python_tool_call_emission.py" run_example "${code_alias}"  python "${EXAMPLES_DIR}/python_tool_call_emission.py"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Python tool-call loop (${code_alias})"      "examples/python_tool_call_loop.py"     run_example "${code_alias}"  python "${EXAMPLES_DIR}/python_tool_call_loop.py"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Python embeddings (${embed_alias})"         "examples/python_embedding.py"          run_example "${embed_alias}" python "${EXAMPLES_DIR}/python_embedding.py"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi
  if ! run_and_expect_success "Python batch embeddings (${embed_alias})"   "examples/python_embedding_batch.py"    run_example "${embed_alias}" python "${EXAMPLES_DIR}/python_embedding_batch.py"; then ((FAILED_RUN+=1)); ((FAILED_TOTAL+=1)); fi

  if ! run_and_expect_success "Logprobs suite (${chat_alias}, ${code_alias})" "tests/smoke-logprobs.sh" \
    bash "${SCRIPT_DIR}/smoke-logprobs.sh"; then
    ((FAILED_RUN+=1))
    ((FAILED_TOTAL+=1))
  fi

  if ! run_and_expect_success "Demos suite (chat/embed, fixed)" "tests/smoke-demos.sh" \
    bash "${SCRIPT_DIR}/smoke-demos.sh"; then
    ((FAILED_RUN+=1))
    ((FAILED_TOTAL+=1))
  fi

  if [[ "${FAILED_RUN}" -gt 0 ]]; then
    echo "Run ${run}/${LOOP_COUNT}: ${FAILED_RUN} failed test(s)."
  fi
done

echo
printf 'Batch embedding warnings: %s\n' "$WARNED_TOTAL" | tee -a "$LOG_FILE"
if [[ "${FAILED_TOTAL}" -gt 0 ]]; then
  echo "Full smoke tests completed with ${FAILED_TOTAL} failure(s).  Log: ${LOG_FILE}"
  exit 1
elif [[ "${LOOP_COUNT}" -gt 1 ]]; then
  echo "${LOOP_COUNT}/${LOOP_COUNT} runs passed.  Log: ${LOG_FILE}"
else
  echo "Full smoke tests passed.  Log: ${LOG_FILE}"
fi
