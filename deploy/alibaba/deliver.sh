#!/usr/bin/env bash
set -euo pipefail

bundle=${1:?Usage: deliver.sh RELEASE.tar}
instance=${ECS_INSTANCE_ID:?Set ECS_INSTANCE_ID}
region=${ECS_REGION:?Set ECS_REGION}
user=${ECS_USER:-root}
[[ -f "$bundle" ]]
[[ $(wc -c < "$bundle") -lt 1000000000 ]] || {
  echo "Release bundle exceeds the Workbench upload limit" >&2
  exit 1
}
target=(--instance-id "$instance" --region "$region" --user-name "$user")
incoming=$(workbench exec "${target[@]}" --output json --command \
  'test -f /opt/opengym/app.env && cd /opt/opengym && umask 077 && dir=$(mktemp -d incoming.XXXXXXXX) && test ! -e "$dir/release.tar" && printf "%s" "$dir"' |
  jq -er '.stdout')
[[ "$incoming" =~ ^incoming\.[[:alnum:]]{8}$ ]]
remote="/opt/opengym/$incoming"
workbench upload "$bundle" "$remote/release.tar" "${target[@]}"
workbench exec "${target[@]}" --timeout 540 --command \
  "cd '$remote' && tar -xf release.tar deploy.sh && bash deploy.sh apply '$remote/release.tar' && rm -f deploy.sh release.tar && cd .. && rmdir '$remote'"
