#!/usr/bin/env bash
set -euo pipefail

artifact=${1:?Usage: deliver.sh ARTIFACT_ID ARTIFACT_DIGEST REVISION}
digest=${2:?Missing GitHub artifact digest}
revision=${3:?Missing Git commit}
repository=${GITHUB_REPOSITORY:?Set GITHUB_REPOSITORY to owner/repo}
instance=${ECS_INSTANCE_ID:?Set ECS_INSTANCE_ID}
region=${ECS_REGION:?Set ECS_REGION}
user=${ECS_USER:-root}
digest=${digest#sha256:}
[[ "$artifact" =~ ^[0-9]+$ && "$digest" =~ ^[0-9a-f]{64}$ && "$revision" =~ ^[0-9a-f]{40}$ ]]
[[ "$repository" =~ ^[[:alnum:]_.-]+/[[:alnum:]_.-]+$ ]]

target=(--instance-id "$instance" --region "$region" --user-name "$user")
incoming=$(workbench exec "${target[@]}" --output json --command \
  'test -f /opt/opengym/app.env && cd /opt/opengym && umask 077 && mktemp -d incoming.XXXXXXXX' |
  jq -er '.stdout')
[[ "$incoming" =~ ^incoming\.[[:alnum:]]{8}$ ]]
remote="/opt/opengym/$incoming"

# GitHub hands back a short-lived URL. Transfer only the URL over Workbench so
# ECS can fetch the archive without storing a GitHub token or relaying the images via OSS.
umask 077
temp=$(mktemp -d)
trap 'rm -rf -- "$temp"' EXIT
token=${GH_TOKEN:-$(gh auth token --hostname github.com)}
status=$(printf 'header = "Authorization: Bearer %s"\n' "$token" |
  curl --config - --silent --show-error --max-time 30 -o /dev/null \
    --dump-header "$temp/headers" --write-out '%{http_code}' \
    "https://api.github.com/repos/$repository/actions/artifacts/$artifact/zip")
if [[ "$status" != 302 ]]; then
  echo "GitHub artifact $artifact returned HTTP $status" >&2
  exit 1
fi
url=$(awk 'tolower($1) == "location:" { sub(/\r$/, "", $2); print $2; exit }' "$temp/headers")
[[ "$url" == https://* && "$url" != *\"* && "$url" != *[[:space:]]* ]]
printf 'url = "%s"\n' "$url" > "$temp/artifact.curl"
workbench upload "$temp/artifact.curl" "$remote/artifact.curl" "${target[@]}"

workbench exec "${target[@]}" --timeout 540 --command \
  "cd '$remote' && umask 077 &&
   if curl -fsSL --max-time 420 --connect-timeout 15 --config artifact.curl -o artifact.zip; then
     rm -f artifact.curl
   else
     rm -f artifact.curl
     exit 1
   fi &&
   printf '%s  %s\n' '$digest' artifact.zip | sha256sum -c - &&
   unzip -q artifact.zip release.tar && rm -f artifact.zip &&
   test \"\$(tar -xOf release.tar revision)\" = '$revision' &&
   tar -xf release.tar deploy.sh && bash deploy.sh apply '$remote/release.tar' &&
   rm -f deploy.sh release.tar && cd .. && rmdir '$remote'"
