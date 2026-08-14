#!/usr/bin/env bash
set -euo pipefail

# Install the deployment toolkit at the version this repo declares.
#
# Self-contained by necessity: it runs before tooling/ exists, so it cannot
# source anything from it.
#
# Developers install a release ARTIFACT, not the source repository. The token
# below is scoped to read_package_registry — it downloads a published version
# and grants neither git clone nor commit history. Issue one per person and
# revoke it individually; a shared SSH key allows neither.
#
# Nothing here is specific to any registry or project: the source is declared
# in .tooling.conf, so this script can be published and reused as-is.
#
#   .tooling.conf
#     PROJECT=group/subgroup/repo     GitLab project hosting the package
#     PACKAGE=tools                   generic package name (default: tools)
#     TARGET=tooling                  install directory  (default: tooling)
#     HOST=https://gitlab.com         GitLab instance    (default: gitlab.com)
#     VAULT=<vault>                   1Password vault holding the token
#
# The auth header is derived from the token prefix (gldt- / glpat- / glcbt-);
# TOOLING_TOKEN_HEADER overrides it for anything unrecognised.
#
# Usage:
#   ./install-tooling.sh            install the version in .tooling-version
#   ./install-tooling.sh --check    verify what is installed matches
#   ./install-tooling.sh --version v1.2.0   override (does not edit the file)
#   ./install-tooling.sh --project <group>/<repo>   override the source

REPO_ROOT="$(cd "$(dirname "$0")" && pwd)"
VERSION_FILE="${REPO_ROOT}/.tooling-version"
CONF="${REPO_ROOT}/.tooling.conf"

# Missing or unreadable .tooling.conf is a normal state (nothing configured
# yet), not an error — without `|| true` set -e would abort at the assignment
# below, before the validation that explains what to add.
conf() {
  [ -f "$CONF" ] || return 0
  sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$CONF" 2>/dev/null | head -1 || true
}

MODE="install"
VERSION=""
PROJECT_OVERRIDE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)   MODE="check"; shift ;;
    --version) VERSION="$2"; shift 2 ;;
    --project) PROJECT_OVERRIDE="$2"; shift 2 ;;
    -h|--help) sed -n '3,20p' "$0" | sed 's/^# \?//'; exit 0 ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

PROJECT="${PROJECT_OVERRIDE:-$(conf PROJECT)}"
PACKAGE="$(conf PACKAGE)"; PACKAGE="${PACKAGE:-tools}"
TARGET="${REPO_ROOT}/$(conf TARGET | grep . || echo tooling)"
HOST="$(conf HOST)"; HOST="${HOST:-https://gitlab.com}"
API="${HOST}/api/v4"

[ -n "$PROJECT" ] || {
  echo "Error: no PROJECT in ${CONF} and no --project given." >&2
  echo "Add:  PROJECT=<group>/<repo>" >&2; exit 1; }
# GitLab wants the project path percent-encoded in API URLs.
PACKAGE_PROJECT="${PROJECT//\//%2F}"

[ -n "$VERSION" ] || VERSION=$(tr -d '[:space:]' < "$VERSION_FILE" 2>/dev/null) || {
  echo "Error: no .tooling-version in ${REPO_ROOT}" >&2; exit 1; }
[ -n "$VERSION" ] || { echo "Error: .tooling-version is empty" >&2; exit 1; }

installed() { cat "${TARGET}/.version" 2>/dev/null || echo "none"; }

if [ "$MODE" = "check" ]; then
  have="$(installed)"
  if [ "$have" = "$VERSION" ]; then
    echo "OK: ${PACKAGE} ${VERSION}"
    exit 0
  fi
  echo "Mismatch: declared ${VERSION}, installed ${have}" >&2
  echo "Run ./install-tooling.sh to fix." >&2
  exit 1
fi

[ "$(installed)" = "$VERSION" ] && { echo "Already at ${VERSION}"; exit 0; }

# Token: 1Password when available, otherwise an env var, so CI and laptops
# share one script.
TOKEN="${TOOLING_REGISTRY_TOKEN:-}"
if [ -z "$TOKEN" ] && command -v op >/dev/null 2>&1; then
  VAULT="$(conf VAULT)"
  [ -n "$VAULT" ] && TOKEN=$(op read "op://${VAULT}/TOOLING_REGISTRY_TOKEN/password" 2>/dev/null || true)
fi
[ -n "$TOKEN" ] || {
  echo "Error: no registry token." >&2
  echo "Set TOOLING_REGISTRY_TOKEN, or add VAULT=<vault> to ${CONF} and sign in to 1Password." >&2
  exit 1; }

# GitLab wants a different header per credential type, all against the same
# endpoint. Guessing wrong returns 401 on a perfectly valid token, which reads
# like a typo rather than a header mismatch — so detect it by prefix.
#
#   gldt-   deploy token   (per-recipient, scoped, revocable individually)
#   glpat-  personal / project access token
#   glcbt-  CI job token
case "$TOKEN" in
  gldt-*)  AUTH_HEADER="DEPLOY-TOKEN" ;;
  glcbt-*) AUTH_HEADER="JOB-TOKEN" ;;
  glpat-*) AUTH_HEADER="PRIVATE-TOKEN" ;;
  *)       AUTH_HEADER="${TOOLING_TOKEN_HEADER:-PRIVATE-TOKEN}" ;;
esac

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
BASE="${API}/projects/${PACKAGE_PROJECT}/packages/generic/${PACKAGE}/${VERSION}"

echo "Fetching ${PACKAGE} ${VERSION} from ${PROJECT}..."
for f in "${PACKAGE}-${VERSION}.tar.gz" "${PACKAGE}-${VERSION}.tar.gz.sha256"; do
  curl --fail --silent --show-error --location \
    --header "${AUTH_HEADER}: ${TOKEN}" \
    --output "${TMP}/${f}" "${BASE}/${f}" || {
      echo "Error: cannot download ${f}." >&2
      echo "  version:  ${VERSION} — does it exist in ${PROJECT}?" >&2
      echo "  auth:     sent as ${AUTH_HEADER} (detected from the token prefix)" >&2
      echo "  override: set TOOLING_TOKEN_HEADER if the prefix is unrecognised" >&2
      exit 1; }
done

# Verify before unpacking, not after: an unverified archive should never touch
# the working tree.
( cd "$TMP" && sed "s|  .*|  ${PACKAGE}-${VERSION}.tar.gz|" "${PACKAGE}-${VERSION}.tar.gz.sha256" | sha256sum -c - >/dev/null ) || {
  echo "Error: checksum mismatch — refusing to install." >&2; exit 1; }

rm -rf "$TARGET"; mkdir -p "$TARGET"
tar -xzf "${TMP}/${PACKAGE}-${VERSION}.tar.gz" -C "$TARGET"
echo "$VERSION" > "${TARGET}/.version"
chmod +x "${TARGET}"/bin/*.sh "${TARGET}"/bin/lib/*.sh 2>/dev/null || true

echo "Installed ${PACKAGE} ${VERSION} to ${TARGET}"
