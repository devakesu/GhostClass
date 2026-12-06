#!/usr/bin/env bash
#
# Updates a Coolify dockerimage application's image repository and tag via API
# and triggers deployment. Normalizes sha256:<hex> digests to Coolify's
# sha256-<hex> format so docker_registry_image_tag passes Coolify validation
# and still resolves to <image>@sha256:<hex> at deploy time.

set -euo pipefail
set +x

DEPLOY_COMPONENT="${DEPLOY_COMPONENT:?DEPLOY_COMPONENT is required}"
COOLIFY_BASE_URL="${COOLIFY_BASE_URL:-}"
COOLIFY_APP_ID="${COOLIFY_APP_ID:-}"
COOLIFY_API_TOKEN="${COOLIFY_API_TOKEN:-}"
COOLIFY_OPTIONAL_APP_ID="${COOLIFY_OPTIONAL_APP_ID:-false}"
IMAGE_REPO="${IMAGE_REPO:?IMAGE_REPO is required}"
TARGET_DIGEST="${TARGET_DIGEST:-}"
TARGET_TAG="${TARGET_TAG:-}"
DEFAULT_TAG="${DEFAULT_TAG:-${GITHUB_SHA:-}}"

if [ -z "${COOLIFY_APP_ID}" ] && [ "${COOLIFY_OPTIONAL_APP_ID}" = "true" ]; then
  echo "ℹ️ COOLIFY_BACKUP_APP_ID is not configured. Skipping ${DEPLOY_COMPONENT} deployment."
  exit 0
fi

: "${COOLIFY_BASE_URL:?COOLIFY_BASE_URL secret is required}"
: "${COOLIFY_APP_ID:?COOLIFY_APP_ID secret is required}"
: "${COOLIFY_API_TOKEN:?COOLIFY_API_TOKEN secret is required}"

COOLIFY_BASE_URL="${COOLIFY_BASE_URL%/}"

if [ "${GITHUB_ACTIONS:-false}" = "true" ]; then
  echo "::add-mask::${COOLIFY_API_TOKEN}"
  echo "::add-mask::${COOLIFY_BASE_URL}"
  echo "::add-mask::${COOLIFY_APP_ID}"
fi

trim() {
  local val="$1"
  val="${val#"${val%%[![:space:]]*}"}"
  val="${val%"${val##*[![:space:]]}"}"
  printf '%s' "$val"
}

TARGET_DIGEST="$(trim "${TARGET_DIGEST}")"
TARGET_TAG="$(trim "${TARGET_TAG}")"
DEFAULT_TAG="$(trim "${DEFAULT_TAG}")"

normalize_digest_tag() {
  local raw="$1"
  local hex="${raw}"
  if [[ "${raw}" == sha256:* ]]; then
    hex="${raw#sha256:}"
  elif [[ "${raw}" == sha256-* ]]; then
    hex="${raw#sha256-}"
  fi
  hex="$(printf '%s' "${hex}" | tr '[:upper:]' '[:lower:]')"
  if [[ ! "${hex}" =~ ^[a-f0-9]{64}$ ]]; then
    echo "Error: Invalid SHA256 digest '${raw}' for ${DEPLOY_COMPONENT}." >&2
    return 1
  fi
  printf 'sha256-%s' "${hex}"
}

if [ -n "${TARGET_DIGEST}" ]; then
  COOLIFY_TAG="$(normalize_digest_tag "${TARGET_DIGEST}")"
  IMAGE_DISPLAY="${IMAGE_REPO}@sha256:${COOLIFY_TAG#sha256-}"
else
  RAW_TAG="${TARGET_TAG:-${DEFAULT_TAG}}"
  if [ -z "${RAW_TAG}" ]; then
    echo "Error: Neither digest, image_tag, nor commit SHA is set for ${DEPLOY_COMPONENT}." >&2
    exit 1
  fi
  if [[ "${RAW_TAG}" == sha256:* ]] || [[ "${RAW_TAG}" == sha256-* ]]; then
    COOLIFY_TAG="$(normalize_digest_tag "${RAW_TAG}")"
    IMAGE_DISPLAY="${IMAGE_REPO}@sha256:${COOLIFY_TAG#sha256-}"
  else
    COOLIFY_TAG="${RAW_TAG}"
    IMAGE_DISPLAY="${IMAGE_REPO}:${COOLIFY_TAG}"
  fi
fi

# Match Coolify's DOCKER_IMAGE_LITERAL_TAG_PATTERN before hitting the API.
if [[ ! "${COOLIFY_TAG}" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]]; then
  echo "Error: Normalized tag '${COOLIFY_TAG}' is not a valid Coolify docker_registry_image_tag." >&2
  exit 1
fi

if [[ ! "${IMAGE_REPO}" =~ ^[A-Za-z0-9._:/-]+$ ]]; then
  echo "Error: Image repository '${IMAGE_REPO}' contains unsupported characters." >&2
  exit 1
fi

echo "Updating Coolify ${DEPLOY_COMPONENT} (${COOLIFY_APP_ID}) to image: ${IMAGE_DISPLAY} (registry tag: ${COOLIFY_TAG})"

PAYLOAD="$(printf '{"docker_registry_image_name":"%s","docker_registry_image_tag":"%s"}' "${IMAGE_REPO}" "${COOLIFY_TAG}")"

curl --fail-with-body --silent --show-error -X PATCH \
  "${COOLIFY_BASE_URL}/api/v1/applications/${COOLIFY_APP_ID}" \
  -H "Authorization: Bearer ${COOLIFY_API_TOKEN}" \
  -H "Content-Type: application/json" \
  -d "${PAYLOAD}"

echo ""
echo "✓ Coolify ${DEPLOY_COMPONENT} image reference updated"

curl --fail-with-body --silent --show-error -X POST \
  "${COOLIFY_BASE_URL}/api/v1/deploy?uuid=${COOLIFY_APP_ID}" \
  -H "Authorization: Bearer ${COOLIFY_API_TOKEN}"

echo ""
echo "✓ ${DEPLOY_COMPONENT} deployment triggered successfully"
