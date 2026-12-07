#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

root=/opt/opengym
operation=${1:?Usage: deploy.sh apply BUNDLE | rollback | check URL}

check() {
  local url=$1 headers
  curl -fsS --max-time 10 "$url/api/health" || return
  if [[ ${2:-} == mcp ]]; then
    headers=$(curl -sS --max-time 10 -D - -o /dev/null \
      -H 'Content-Type: application/json' \
      -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "$url/mcp") || return
    if ! grep -Eq '^HTTP/[^ ]+ 401([[:space:]]|$)' <<< "$headers" ||
      ! grep -Eiq '^WWW-Authenticate:[[:space:]]+Bearer([[:space:]]|$)' <<< "$headers"; then
      echo "Expected a 401 Bearer challenge from $url/mcp" >&2
      return 1
    fi
    curl -fsS --max-time 10 -o /dev/null "$url/.well-known/oauth-protected-resource/mcp" || return
  fi
}

if [[ "$operation" == check ]]; then
  check "${2:?Missing health-check URL}" mcp
  exit
fi

export OPENGYM_ROOT="$root" OPENGYM_CONFIG="$root/app.env"
if [[ ! -f "$OPENGYM_CONFIG" ]]; then
  echo "Missing $OPENGYM_CONFIG" >&2
  exit 1
fi
install -d -m 700 "$root/releases" "$root/backups"
exec 9>"$root/deploy.lock"
flock -w 60 9

compose() {
  local release=$1
  shift
  local sha
  sha=$(cat "$release/revision")
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || return 1
  OPENGYM_API_IMAGE="opengym-custom-api:$sha" OPENGYM_WEB_IMAGE="opengym-custom-web:$sha" \
    OPENGYM_MCP_IMAGE="opengym-custom-mcp:$sha" \
    docker compose --project-name opengym-custom --project-directory "$root" \
    --env-file "$OPENGYM_CONFIG" -f "$release/compose.yml" "$@"
}

start() {
  local address services
  compose "$1" up -d --no-build --pull never --remove-orphans --wait --wait-timeout 150 || return
  address=$(compose "$1" port web 80) || return
  services=$(compose "$1" config --services) || return
  if grep -Fxq mcp <<< "$services"; then
    check "http://$address" mcp
  else
    check "http://$address"
  fi
}

current=$(readlink "$root/current" || true)
case "$operation" in
  apply)
    bundle=${2:?Missing release bundle}
    staging=$(mktemp -d "$root/releases/.staging.XXXXXXXX")
    trap 'rm -rf -- "$staging"' EXIT
    tar -xf "$bundle" -C "$staging"
    (cd "$staging" && sha256sum --strict -c SHA256SUMS)
    sha=$(cat "$staging/revision")
    [[ "$sha" =~ ^[0-9a-f]{40}$ ]]
    # A retry of a successfully deployed commit only checks health.
    if [[ -n "$current" && "$(cat "$current/revision")" == "$sha" ]]; then
      start "$current"
      exit
    fi
    candidate=$(mktemp -d "$root/releases/${sha:0:12}.XXXXXXXX")
    docker load -i "$staging/images.tar.gz"
    install -m 600 "$staging/compose.yml" "$staging/revision" "$candidate/"
    install -m 700 "$staging/deploy.sh" "$candidate/"
    ;;
  rollback)
    candidate=$(readlink "$root/previous") || { echo "No previous deployment" >&2; exit 1; }
    ;;
  *) exit 2 ;;
esac
compose "$candidate" config --quiet

if [[ -n "$current" ]]; then
  # Stop the only writer while taking the pre-deploy snapshot.
  backup=$(mktemp "$root/backups/data.XXXXXXXX")
  if ! compose "$current" stop api || ! tar -C "$root" -czf "$backup" data; then
    rm -f -- "$backup"
    start "$current" || echo "Could not restart the current release" >&2
    exit 1
  fi
  mv -- "$backup" "$backup.tar.gz"
fi

if ! start "$candidate"; then
  if [[ -n "$current" ]]; then
    start "$current" || echo "Automatic rollback failed" >&2
  else
    compose "$candidate" down || true
  fi
  exit 1
fi

# Switch release pointers after the containers and the proxied checks pass.
if [[ -n "$current" ]]; then
  ln -sfn -- "$current" "$root/previous"
fi
ln -sfn -- "$candidate" "$root/current"
printf '\nDeployed %s\n' "$(cat "$candidate/revision")"
