#!/usr/bin/env bash
set -euo pipefail

# Never trace commands so credentials cannot leak into runner logs.
CLI_REPO="${SHIELDSWARM_CLI_REPO:-shieldswarm/cli}"
CLI_VERSION="${INPUT_CLI_VERSION:-v1.1.0}"

if [[ ! "${CLI_VERSION}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]]; then
  echo "::error::Invalid cli-version '${CLI_VERSION}': expected a semver tag such as v1.0.0" >&2
  exit 2
fi

if [[ -n "${INPUT_API_KEY:-}" ]]; then
  echo "::add-mask::${INPUT_API_KEY}"
  export SHIELDSWARM_API_KEY="${INPUT_API_KEY}"
fi

if [[ -z "${SHIELDSWARM_API_KEY:-}" ]]; then
  echo "::error::ShieldSwarm API key is required. Pass the api-key input or set SHIELDSWARM_API_KEY." >&2
  exit 2
fi

if [[ -n "${INPUT_CLI_TOKEN:-}" ]]; then
  echo "::add-mask::${INPUT_CLI_TOKEN}"
fi

detect_os() {
  local raw="${RUNNER_OS:-$(uname -s)}"
  case "${raw}" in
    Linux|linux) echo "linux" ;;
    macOS|Darwin|darwin) echo "darwin" ;;
    Windows|MINGW*|MSYS*|CYGWIN*|windows) echo "windows" ;;
    *)
      echo "::error::Unsupported runner OS: ${raw}" >&2
      exit 1
      ;;
  esac
}

detect_arch() {
  local raw="${RUNNER_ARCH:-$(uname -m)}"
  case "${raw}" in
    X64|x86_64|amd64) echo "amd64" ;;
    ARM64|arm64|aarch64) echo "arm64" ;;
    *)
      echo "::error::Unsupported runner architecture: ${raw}" >&2
      exit 1
      ;;
  esac
}

verify_sha256() {
  local expected="$1"
  local file="$2"
  local actual=""
  if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "${file}" | awk '{print $1}')"
  elif command -v shasum >/dev/null 2>&1; then
    actual="$(shasum -a 256 "${file}" | awk '{print $1}')"
  else
    echo "::error::Neither sha256sum nor shasum is available to verify CLI checksum" >&2
    exit 1
  fi
  if [[ "${actual}" != "${expected}" ]]; then
    echo "::error::SHA-256 checksum mismatch for ${file}: expected ${expected}, got ${actual}" >&2
    exit 1
  fi
}

download_release_asset() {
  local asset_name="$1"
  local dest="$2"

  if [[ -n "${SHIELDSWARM_CLI_DOWNLOAD_BASE_URL:-}" ]]; then
    curl -fsSL --retry 3 --retry-delay 2 \
      "${SHIELDSWARM_CLI_DOWNLOAD_BASE_URL%/}/${asset_name}" \
      -o "${dest}"
    return
  fi

  if [[ -n "${INPUT_CLI_TOKEN:-}" ]]; then
    local api_base="${GITHUB_API_URL:-https://api.github.com}"
    local release_json
    release_json="$(curl -fsSL --retry 3 --retry-delay 2 \
      -H "Authorization: Bearer ${INPUT_CLI_TOKEN}" \
      -H "Accept: application/vnd.github+json" \
      -H "X-GitHub-Api-Version: 2022-11-28" \
      "${api_base}/repos/${CLI_REPO}/releases/tags/${CLI_VERSION}")"
    local asset_url
    asset_url="$(printf '%s' "${release_json}" | jq -r --arg name "${asset_name}" '.assets[] | select(.name == $name) | .url' | head -n 1)"
    if [[ -z "${asset_url}" || "${asset_url}" == "null" ]]; then
      echo "::error::Release asset '${asset_name}' not found in ${CLI_REPO}@${CLI_VERSION}" >&2
      exit 1
    fi
    curl -fsSL --retry 3 --retry-delay 2 \
      -H "Authorization: Bearer ${INPUT_CLI_TOKEN}" \
      -H "Accept: application/octet-stream" \
      -H "X-GitHub-Api-Version: 2022-11-28" \
      "${asset_url}" \
      -o "${dest}"
    return
  fi

  curl -fsSL --retry 3 --retry-delay 2 \
    "https://github.com/${CLI_REPO}/releases/download/${CLI_VERSION}/${asset_name}" \
    -o "${dest}"
}

install_cli() {
  if [[ -n "${SHIELDSWARM_CLI_BIN:-}" ]]; then
    echo "${SHIELDSWARM_CLI_BIN}"
    return
  fi

  local os arch version_num ext bin_name archive_name cache_dir bin_path
  os="$(detect_os)"
  arch="$(detect_arch)"
  version_num="${CLI_VERSION#v}"
  ext="tar.gz"
  bin_name="shieldswarm"
  if [[ "${os}" == "windows" ]]; then
    ext="zip"
    bin_name="shieldswarm.exe"
  fi
  archive_name="shieldswarm_${version_num}_${os}_${arch}.${ext}"

  local base_tmp="${RUNNER_TEMP:-/tmp}"
  cache_dir="${base_tmp}/shieldswarm-cli/${CLI_VERSION}/${os}_${arch}"
  bin_path="${cache_dir}/${bin_name}"

  if [[ -x "${bin_path}" ]]; then
    echo "${bin_path}"
    return
  fi

  local work_dir
  work_dir="$(mktemp -d "${base_tmp}/shieldswarm-dl.XXXXXX")"
  trap 'rm -rf "${work_dir}"' RETURN

  download_release_asset "checksums.txt" "${work_dir}/checksums.txt"
  download_release_asset "${archive_name}" "${work_dir}/${archive_name}"

  local expected_sha
  expected_sha="$(awk -v target="${archive_name}" '$2 == target {print $1; exit}' "${work_dir}/checksums.txt")"
  if [[ -z "${expected_sha}" ]]; then
    echo "::error::Checksum entry for '${archive_name}' not found in checksums.txt" >&2
    exit 1
  fi
  verify_sha256 "${expected_sha}" "${work_dir}/${archive_name}"

  mkdir -p "${cache_dir}" "${work_dir}/extract"
  if [[ "${ext}" == "zip" ]]; then
    unzip -q -o "${work_dir}/${archive_name}" -d "${work_dir}/extract"
  else
    tar -xzf "${work_dir}/${archive_name}" -C "${work_dir}/extract"
  fi

  install -m 0755 "${work_dir}/extract/${bin_name}" "${bin_path}"
  echo "${bin_path}"
}

CLI_BIN="$(install_cli)"

args=(
  --output json
  --workspace "${INPUT_WORKSPACE:-}"
  --api-url "${INPUT_API_URL:-https://app.shieldswarm.com}"
  --timeout "${INPUT_TIMEOUT:-60s}"
  sbom upload
  --file "${INPUT_FILE:-}"
)

if [[ -n "${INPUT_SUBJECT_KIND:-}" ]]; then
  args+=(--subject-kind "${INPUT_SUBJECT_KIND}")
fi
if [[ -n "${INPUT_SUBJECT:-}" ]]; then
  args+=(--subject "${INPUT_SUBJECT}")
fi
if [[ -n "${INPUT_GIT_SHA:-}" ]]; then
  args+=(--git-sha "${INPUT_GIT_SHA}")
fi
if [[ -n "${INPUT_REQUEST_ID:-}" ]]; then
  args+=(--request-id "${INPUT_REQUEST_ID}")
fi

# Split endpoints on newlines and commas, skipping empty entries.
while IFS= read -r line || [[ -n "${line}" ]]; do
  [[ -z "${line}" ]] && continue
  IFS=',' read -r -a parts <<< "${line}"
  for endpoint in "${parts[@]+"${parts[@]}"}"; do
    trimmed="${endpoint#"${endpoint%%[![:space:]]*}"}"
    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
    if [[ -n "${trimmed}" ]]; then
      args+=(--endpoint "${trimmed}")
    fi
  done
done <<< "${INPUT_ENDPOINTS:-}"

result_json="$("${CLI_BIN}" "${args[@]}")"

if command -v jq >/dev/null 2>&1; then
  sbom_id="$(printf '%s' "${result_json}" | jq -r '.upload.sbom.id // ""')"
  format="$(printf '%s' "${result_json}" | jq -r '.upload.sbom.format // ""')"
  spec_version="$(printf '%s' "${result_json}" | jq -r '.upload.sbom.specVersion // ""')"
  components="$(printf '%s' "${result_json}" | jq -r '.upload.sbom.components // 0')"
  unidentified="$(printf '%s' "${result_json}" | jq -r '.upload.sbom.unidentifiedComponents // 0')"
  open_findings="$(printf '%s' "${result_json}" | jq -r '.upload.openFindings // 0')"
  current="$(printf '%s' "${result_json}" | jq -r '.upload.sbom.current // false')"
  request_id="$(printf '%s' "${result_json}" | jq -r '.request_id // ""')"
  subject_key="$(printf '%s' "${result_json}" | jq -r '.upload.sbom.subject.key // ""')"

  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    {
      echo "sbom-id=${sbom_id}"
      echo "format=${format}"
      echo "spec-version=${spec_version}"
      echo "components=${components}"
      echo "unidentified-components=${unidentified}"
      echo "open-findings=${open_findings}"
      echo "current=${current}"
      echo "request-id=${request_id}"
    } >> "${GITHUB_OUTPUT}"
  fi

  echo "Uploaded SBOM ${sbom_id} for ${subject_key} (${format} ${spec_version}, ${components} components, ${open_findings} open findings, current=${current})"
else
  printf '%s\n' "${result_json}"
fi
