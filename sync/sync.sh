#!/bin/sh
# Copies new tags, and tags that moved, in repositories under $PREFIX, from CoPlane's registry
# ($SOURCE) to this cluster's ($TARGET). It never deletes. A release's <commit>-<digest prefix> tags and chart versions
# never move, so those are copied only when missing; the others (staging, prod) are compared
# on every run.
set -eu -o pipefail

assertion=$(cat "$AZURE_FEDERATED_TOKEN_FILE")

# Trades the pod's service account token for a registry token, as the identity given.
login() {
  registry=$1 tenant=$2 client=$3
  aad=$(wget -qO- --post-data "grant_type=client_credentials&client_id=$client&scope=https%3A%2F%2Fcontainerregistry.azure.net%2F.default&client_assertion_type=urn%3Aietf%3Aparams%3Aoauth%3Aclient-assertion-type%3Ajwt-bearer&client_assertion=$assertion" \
    "${AZURE_AUTHORITY_HOST%/}/$tenant/oauth2/v2.0/token" | sed -n 's/.*"access_token":"\([^"]*\)".*/\1/p')
  refresh=$(wget -qO- --post-data "grant_type=access_token&service=$registry&tenant=$tenant&access_token=$aad" \
    "https://$registry/oauth2/exchange" | sed -n 's/.*"refresh_token":"\([^"]*\)".*/\1/p')
  [ -n "$refresh" ] || { echo "sync: can't sign in to $registry as $client" >&2; exit 1; }
  printf '%s' "$refresh" | regctl registry login "$registry" -u 00000000-0000-0000-0000-000000000000 --pass-stdin >/dev/null
}

login "$SOURCE" "$SOURCE_TENANT_ID" "$SOURCE_CLIENT_ID"
login "$TARGET" "$AZURE_TENANT_ID" "$AZURE_CLIENT_ID"

fixed='^([0-9a-f]{7}-[0-9a-f]{12}|[0-9]+\.[0-9]+\.[0-9]+)$'
copied=0
# The system chart last: its Applications name the other charts' versions.
repos=$(regctl repo ls "$SOURCE" | sort | awk -v prefix="$PREFIX" '
  index($0, prefix) != 1 { next }
  /\/system$/ { last = $0; next }
  { print }
  END { if (last) print last }')
for repo in $repos; do
  existing=$(regctl tag ls "$TARGET/$repo" 2>/dev/null || true)
  tags=$(regctl tag ls "$SOURCE/$repo")
  for tag in $tags; do
    if printf '%s\n' "$existing" | grep -Fxq "$tag"; then
      printf '%s\n' "$tag" | grep -Eq "$fixed" && continue
      [ "$(regctl image digest "$SOURCE/$repo:$tag")" = "$(regctl image digest "$TARGET/$repo:$tag")" ] && continue
    fi
    echo "sync: $repo:$tag"
    regctl image copy "$SOURCE/$repo:$tag" "$TARGET/$repo:$tag"
    copied=$((copied + 1))
  done
done
echo "sync: $copied copied from $SOURCE"
