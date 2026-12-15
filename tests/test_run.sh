#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$(mktemp -d)"
SERVER_PID=""

cleanup() {
  if [[ -n "${SERVER_PID}" ]]; then
    kill "${SERVER_PID}" 2>/dev/null || true
  fi
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
ARCH="$(uname -m)"
case "${ARCH}" in
  x86_64) ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
esac

RELEASE_DIR="${WORK_DIR}/release"
STAGING_DIR="${WORK_DIR}/staging"
mkdir -p "${RELEASE_DIR}" "${STAGING_DIR}"

# Build a fake shieldswarm CLI executable that records its arguments and returns JSON.
cat > "${STAGING_DIR}/shieldswarm" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "${FAKE_CLI_ARGS_FILE}"
printf '%s\n' "${SHIELDSWARM_API_KEY:-}" > "${FAKE_CLI_KEY_FILE}"
cat <<'JSON'
{
  "request_id": "22222222-2222-4222-8222-222222222222",
  "wire_bytes": 128,
  "upload": {
    "sbom": {
      "id": "sbom-test-001",
      "subject": {
        "kind": "repository",
        "key": "github.com/acme/api"
      },
      "gitSha": "0123456789abcdef0123456789abcdef01234567",
      "format": "cyclonedx",
      "specVersion": "1.6",
      "components": 42,
      "unidentifiedComponents": 1,
      "current": true,
      "hostnames": ["api.acme.example", "app.acme.example"]
    },
    "openFindings": 3
  }
}
JSON
EOF
chmod +x "${STAGING_DIR}/shieldswarm"

ARCHIVE_NAME="shieldswarm_1.1.0_${OS}_${ARCH}.tar.gz"
tar -czf "${RELEASE_DIR}/${ARCHIVE_NAME}" -C "${STAGING_DIR}" shieldswarm
SHA="$(sha256_file "${RELEASE_DIR}/${ARCHIVE_NAME}")"
printf '%s  %s\n' "${SHA}" "${ARCHIVE_NAME}" > "${RELEASE_DIR}/checksums.txt"

# Serve release artifacts over loopback HTTP.
PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
python3 -m http.server "${PORT}" --bind 127.0.0.1 --directory "${RELEASE_DIR}" >/dev/null 2>&1 &
SERVER_PID="$!"

for _ in $(seq 1 20); do
  if curl -fsS "http://127.0.0.1:${PORT}/checksums.txt" >/dev/null 2>&1; then
    break
  fi
  sleep 0.1
done

# Test 1: Happy path (verified download, multiline + comma endpoints, outputs, no secret leak).
GITHUB_OUTPUT_FILE="${WORK_DIR}/github_output.txt"
: > "${GITHUB_OUTPUT_FILE}"
ARGS_FILE="${WORK_DIR}/cli_args.txt"
KEY_FILE="${WORK_DIR}/cli_key.txt"
RUNNER_TMP="${WORK_DIR}/runner_tmp"
mkdir -p "${RUNNER_TMP}"

stdout_log="$(
  RUNNER_TEMP="${RUNNER_TMP}" \
  GITHUB_OUTPUT="${GITHUB_OUTPUT_FILE}" \
  SHIELDSWARM_CLI_DOWNLOAD_BASE_URL="http://127.0.0.1:${PORT}" \
  FAKE_CLI_ARGS_FILE="${ARGS_FILE}" \
  FAKE_CLI_KEY_FILE="${KEY_FILE}" \
  INPUT_API_KEY="ssw_sa_super_secret_test_key" \
  INPUT_WORKSPACE="11111111-1111-4111-8111-111111111111" \
  INPUT_FILE="sbom.cdx.json" \
  INPUT_ENDPOINTS=$'api.acme.example, api.acme.example/auth\napp.acme.example\n' \
  INPUT_SUBJECT="github.com/acme/api" \
  INPUT_SUBJECT_KIND="repository" \
  INPUT_GIT_SHA="0123456789abcdef0123456789abcdef01234567" \
  INPUT_CLI_VERSION="v1.1.0" \
  "${ROOT_DIR}/scripts/run.sh"
)"

if grep -q "ssw_sa_super_secret_test_key" <<< "$(printf '%s\n' "${stdout_log}" | grep -v '^::add-mask::')"; then
  echo "FAIL: API key leaked to stdout" >&2
  exit 1
fi

grep -qx "ssw_sa_super_secret_test_key" "${KEY_FILE}"
grep -qx -- "--endpoint" "${ARGS_FILE}"
grep -qx "api.acme.example" "${ARGS_FILE}"
grep -qx "api.acme.example/auth" "${ARGS_FILE}"
grep -qx "app.acme.example" "${ARGS_FILE}"
grep -qx "sbom-id=sbom-test-001" "${GITHUB_OUTPUT_FILE}"
grep -qx "components=42" "${GITHUB_OUTPUT_FILE}"
grep -qx "open-findings=3" "${GITHUB_OUTPUT_FILE}"
grep -qx "current=true" "${GITHUB_OUTPUT_FILE}"
grep -qx "request-id=22222222-2222-4222-8222-222222222222" "${GITHUB_OUTPUT_FILE}"
echo "PASS: verified download, argument forwarding, and outputs"

# Test 2: Tampered checksum must fail before extracting/running.
printf '0000000000000000000000000000000000000000000000000000000000000000  %s\n' "${ARCHIVE_NAME}" > "${RELEASE_DIR}/checksums.txt"
BAD_TMP="${WORK_DIR}/runner_tmp_bad"
mkdir -p "${BAD_TMP}"

if RUNNER_TEMP="${BAD_TMP}" \
   SHIELDSWARM_CLI_DOWNLOAD_BASE_URL="http://127.0.0.1:${PORT}" \
   INPUT_API_KEY="ssw_sa_super_secret_test_key" \
   INPUT_WORKSPACE="11111111-1111-4111-8111-111111111111" \
   INPUT_FILE="sbom.cdx.json" \
   INPUT_ENDPOINTS="api.acme.example" \
   INPUT_CLI_VERSION="v1.1.0" \
   "${ROOT_DIR}/scripts/run.sh" >/dev/null 2>&1; then
  echo "FAIL: tampered checksum unexpectedly succeeded" >&2
  exit 1
fi
echo "PASS: tampered checksum rejected"

# Test 3: Invalid cli-version rejected with exit code 2.
set +e
INPUT_CLI_VERSION="not-semver" INPUT_API_KEY="ssw_sa_test" "${ROOT_DIR}/scripts/run.sh" >/dev/null 2>&1
rc=$?
set -e
if [[ "${rc}" -ne 2 ]]; then
  echo "FAIL: expected exit code 2 for invalid cli-version, got ${rc}" >&2
  exit 1
fi
echo "PASS: invalid cli-version rejected"
