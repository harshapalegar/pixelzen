#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${PIXELZEN_LAUNCH_ENV_FILE:-$ROOT/launch.env}"

usage() {
  cat >&2 <<USAGE
Usage: Scripts/run-with-launch-env.sh [path/to/launch.env] -- command [args...]

Loads allowlisted Pixel Zen launch variables from a KEY=value file and runs the
command without sourcing or evaluating the file.
USAGE
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

if [[ "${1:-}" != "--" && -n "${1:-}" ]]; then
  ENV_FILE="$1"
  shift
fi

if [[ "${1:-}" != "--" ]]; then
  usage
  exit 1
fi
shift

if [[ "$#" -eq 0 ]]; then
  usage
  exit 1
fi

if [[ ! -f "$ENV_FILE" ]]; then
  echo "Missing launch env file: $ENV_FILE" >&2
  echo "Copy launch.env.example to launch.env and fill local values." >&2
  exit 1
fi

is_allowed_key() {
  case "$1" in
    PIXELZEN_SITE_URL|\
    PIXELZEN_DOWNLOAD_URL|\
    PIXELZEN_CLOUDFLARE_PROJECT|\
    PIXELZEN_CLOUDFLARE_BRANCH|\
    PIXELZEN_SITE_SMOKE_URL|\
    PIXELZEN_SITE_SMOKE_CHECK_WWW|\
    PIXELZEN_SITE_SMOKE_DRY_RUN|\
    PIXELZEN_ALLOW_SANDBOX_SITE|\
    PIXELZEN_SKIP_CODESIGN|\
    PIXELZEN_SKIP_DB_CHECK|\
    PIXELZEN_CODESIGN_IDENTITY|\
    PIXELZEN_NOTARY_PROFILE|\
    PIXELZEN_NOTARY_APPLE_ID|\
    PIXELZEN_NOTARY_PASSWORD|\
    PIXELZEN_NOTARY_TEAM_ID|\
    PIXELZEN_APPLY_REMOTE|\
    CLOUDFLARE_API_TOKEN)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

trim_outer_quotes() {
  local value="$1"
  if [[ "$value" == \"*\" && "$value" == *\" ]]; then
    value="${value:1:${#value}-2}"
  elif [[ "$value" == \'*\' && "$value" == *\' ]]; then
    value="${value:1:${#value}-2}"
  fi
  printf '%s' "$value"
}

env_args=()
line_number=0
while IFS= read -r line || [[ -n "$line" ]]; do
  line_number=$((line_number + 1))

  [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue

  if [[ "$line" != *=* ]]; then
    echo "Invalid launch env line $line_number: expected KEY=value." >&2
    exit 1
  fi

  key="${line%%=*}"
  value="${line#*=}"
  key="${key//[[:space:]]/}"

  if [[ ! "$key" =~ ^[A-Z0-9_]+$ ]]; then
    echo "Invalid launch env key on line $line_number." >&2
    exit 1
  fi

  if ! is_allowed_key "$key"; then
    echo "Refusing unknown launch env key on line $line_number: $key" >&2
    exit 1
  fi

  value="$(trim_outer_quotes "$value")"
  env_args+=("$key=$value")
done < "$ENV_FILE"

exec env "${env_args[@]}" "$@"
