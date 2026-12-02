#!/usr/bin/env bash
# Start the API and web dev servers in the background.
# Stop them with `make stop`.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS_DIR="${ROOT_DIR}/.tools"
RUN_DIR="${ROOT_DIR}/.run"
API_PORT=8000
WEB_PORT=3000
export PATH="${TOOLS_DIR}:${TOOLS_DIR}/py/bin:${PATH}"

PNPM="$(command -v pnpm || true)"
UV="$(command -v uv || true)"
if [[ -z "${PNPM}" ]]; then PNPM="${TOOLS_DIR}/pnpm"; fi
if [[ -z "${UV}" ]]; then UV="${TOOLS_DIR}/uv"; fi

listener_pids() {
  lsof -nP -iTCP:"$1" -sTCP:LISTEN -t 2>/dev/null || true
}

listener_command() {
  local pid="$1"
  ps -p "${pid}" -o command= 2>/dev/null || true
}

port_in_use() {
  local port="$1"
  local pid
  pid="$(listener_pids "${port}" | head -n 1 || true)"
  [[ -n "${pid}" ]]
}

is_athanor_listener() {
  local port="$1"
  local pid command
  while read -r pid; do
    [[ -z "${pid}" ]] && continue
    command="$(listener_command "${pid}")"
    if [[ "${command}" == *"athanor_api.main:app"* || "${command}" == *"next dev"* || "${command}" == *"next-server"* ]]; then
      return 0
    fi
  done < <(listener_pids "${port}")
  return 1
}

if port_in_use "${API_PORT}" || port_in_use "${WEB_PORT}"; then
  if is_athanor_listener "${API_PORT}" || is_athanor_listener "${WEB_PORT}"; then
    echo "AthanorIDE is already running."
    echo "Web: http://127.0.0.1:${WEB_PORT}"
    echo "API: http://127.0.0.1:${API_PORT}/api/v1/health"
    echo "Stop it with: make stop"
    exit 0
  fi
  echo "Port ${API_PORT} or ${WEB_PORT} is already in use by another program." >&2
  exit 1
fi

echo "==> Rebuilding shared TypeScript packages (palette/catalog)"
"${PNPM}" --filter @athanor/contracts build
"${PNPM}" --filter @athanor/node-definitions build
"${PNPM}" --filter @athanor/ui build

mkdir -p "${RUN_DIR}"

echo "==> Starting API on :${API_PORT}"
setsid bash -c 'cd "$1" && exec "$2" run uvicorn athanor_api.main:app --reload --host 127.0.0.1 --port "$3"' \
  _ "${ROOT_DIR}/apps/api" "${UV}" "${API_PORT}" \
  >"${RUN_DIR}/api.log" 2>&1 </dev/null &
echo $! >"${RUN_DIR}/api.pid"

echo "==> Starting web on :${WEB_PORT}"
setsid bash -c 'cd "$1" && exec "$2" --filter @athanor/web dev' \
  _ "${ROOT_DIR}" "${PNPM}" \
  >"${RUN_DIR}/web.log" 2>&1 </dev/null &
echo $! >"${RUN_DIR}/web.pid"

ready() {
  local url="$1"
  curl -fsS --max-time 2 "${url}" >/dev/null 2>&1
}

echo "==> Waiting for the API and web servers"
api_ready=0
web_ready=0
for _ in $(seq 1 45); do
  if [[ "${api_ready}" -eq 0 ]] && ready "http://127.0.0.1:${API_PORT}/api/v1/health"; then
    api_ready=1
  fi
  if [[ "${web_ready}" -eq 0 ]] && ready "http://127.0.0.1:${WEB_PORT}"; then
    web_ready=1
  fi
  if [[ "${api_ready}" -eq 1 && "${web_ready}" -eq 1 ]]; then
    break
  fi
  if ! kill -0 "$(cat "${RUN_DIR}/api.pid")" 2>/dev/null || ! kill -0 "$(cat "${RUN_DIR}/web.pid")" 2>/dev/null; then
    break
  fi
  sleep 1
done

if [[ "${api_ready}" -ne 1 || "${web_ready}" -ne 1 ]]; then
  echo "The servers did not become ready. Recent logs:" >&2
  echo "--- ${RUN_DIR}/api.log ---" >&2
  tail -n 20 "${RUN_DIR}/api.log" >&2 || true
  echo "--- ${RUN_DIR}/web.log ---" >&2
  tail -n 20 "${RUN_DIR}/web.log" >&2 || true
  exit 1
fi

echo "Web: http://127.0.0.1:${WEB_PORT}"
echo "API: http://127.0.0.1:${API_PORT}/api/v1/health"
echo "Docs: http://127.0.0.1:${API_PORT}/docs"
echo "Logs: ${RUN_DIR}/api.log and ${RUN_DIR}/web.log"
echo "Stop with: make stop"
