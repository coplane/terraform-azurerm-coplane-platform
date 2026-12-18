#!/bin/sh
# Delivers CoPlane's releases for this cluster from $SOURCE to $TARGET, in the repositories under
# $PREFIX. It never deletes. A failure in one repository doesn't stop the others; the run then
# exits nonzero.
#
# MODE=apps: each app's staging and prod tags, with the <commit>-<digest prefix> tag that names
# the same image. History stays in CoPlane's registry: a rollback moves a tag there, and the next
# run copies that image.
#
# MODE=platform: one consistent set of charts. publish-config.yml pushes the system chart last,
# so the newest system version is a snapshot: each other chart at its newest version up to that
# one, then system.
set -u

failed=0
fail() {
  echo "sync: error: $*" >&2
  failed=$((failed + 1))
}

# Trades the pod's service account token for a registry token, as the identity given.
login() {
  registry=$1 tenant=$2 client=$3
  aad=$(wget -qO- --post-data "grant_type=client_credentials&client_id=$client&scope=https%3A%2F%2Fcontainerregistry.azure.net%2F.default&client_assertion_type=urn%3Aietf%3Aparams%3Aoauth%3Aclient-assertion-type%3Ajwt-bearer&client_assertion=$(cat "$AZURE_FEDERATED_TOKEN_FILE")" \
    "${AZURE_AUTHORITY_HOST%/}/$tenant/oauth2/v2.0/token" | sed -n 's/.*"access_token":"\([^"]*\)".*/\1/p')
  refresh=$(wget -qO- --post-data "grant_type=access_token&service=$registry&tenant=$tenant&access_token=$aad" \
    "https://$registry/oauth2/exchange" | sed -n 's/.*"refresh_token":"\([^"]*\)".*/\1/p')
  [ -n "$refresh" ] || { echo "sync: error: can't sign in to $registry as $client" >&2; exit 1; }
  printf '%s' "$refresh" | regctl registry login "$registry" -u 00000000-0000-0000-0000-000000000000 --pass-stdin >/dev/null ||
    { echo "sync: error: regctl can't sign in to $registry" >&2; exit 1; }
}

# Outside a cluster (tests/sync.sh), regctl's own configuration says how to reach the registries.
if [ -n "${AZURE_FEDERATED_TOKEN_FILE:-}" ]; then
  login "$SOURCE" "$SOURCE_TENANT_ID" "$SOURCE_CLIENT_ID"
  login "$TARGET" "$AZURE_TENANT_ID" "$AZURE_CLIENT_ID"
fi

# Prints the newest x.y.z version on stdin that isn't newer than $1.
newest_up_to() {
  awk -F. -v max="$1" '
    BEGIN { split(max, m, ".") }
    !/^[0-9]+\.[0-9]+\.[0-9]+$/ { next }
    $1 > m[1] || ($1 == m[1] && ($2 > m[2] || ($2 == m[2] && $3 > m[3]))) { next }
    !best || $1 > b[1] || ($1 == b[1] && ($2 > b[2] || ($2 == b[2] && $3 > b[3]))) { best = $0; split($0, b, ".") }
    END { if (best) print best }'
}

# Copies $SOURCE/$1@$2 to $TARGET/$1:$3 and checks the digest arrived unchanged.
copy() {
  regctl image copy "$SOURCE/$1@$2" "$TARGET/$1:$3" >/dev/null || { fail "copying $1:$3 ($2)"; return 1; }
  copied=$(regctl image digest "$TARGET/$1:$3") && [ "$copied" = "$2" ] ||
    { fail "$1:$3 is ${copied:-unreadable} after the copy, not $2"; return 1; }
  echo "sync: copied $1:$3 $2"
}

sync_app() {
  repo=$1
  tags=$(regctl tag ls "$SOURCE/$repo") || { fail "listing $SOURCE/$repo"; return; }
  for env in staging prod; do
    printf '%s\n' "$tags" | grep -qxF "$env" || continue
    want=$(regctl image digest "$SOURCE/$repo:$env") || { fail "reading $repo:$env"; continue; }
    # A tag the target lacks reads as no digest; any other failure surfaces in the copy.
    have=$(regctl image digest "$TARGET/$repo:$env" 2>/dev/null) || have=""
    [ "$have" = "$want" ] && continue
    kept=$(printf '%s\n' "$tags" | grep -E "^[0-9a-f]{7}-$(printf '%s' "${want#sha256:}" | cut -c1-12)\$" | head -n1)
    if [ -n "$kept" ]; then copy "$repo" "$want" "$kept" || continue; fi
    copy "$repo" "$want" "$env"
  done
}

# Copies $1's version $2 unless the target has it already: a chart version never changes.
sync_chart() {
  existing=$(regctl tag ls "$TARGET/$1" 2>/dev/null) || existing=""
  printf '%s\n' "$existing" | grep -qxF "$2" && return 0
  digest=$(regctl image digest "$SOURCE/$1:$2") || { fail "reading $1:$2"; return 1; }
  copy "$1" "$digest" "$2"
}

sync_platform() {
  system="${PREFIX}system"
  list_repos
  printf '%s\n' "$repos" | grep -qxF "$system" || { echo "sync: nothing published yet"; return; }
  tags=$(regctl tag ls "$SOURCE/$system") || { fail "listing $SOURCE/$system"; return; }
  snapshot=$(printf '%s\n' "$tags" | newest_up_to 999999999.999999999.999999999)
  [ -n "$snapshot" ] || { echo "sync: nothing published yet"; return; }
  # Listed again after reading the snapshot: every chart it names was pushed before it.
  list_repos
  complete=true
  for repo in $repos; do
    [ "$repo" = "$system" ] && continue
    tags=$(regctl tag ls "$SOURCE/$repo") || { fail "listing $SOURCE/$repo"; complete=false; continue; }
    version=$(printf '%s\n' "$tags" | newest_up_to "$snapshot")
    [ -n "$version" ] || continue
    sync_chart "$repo" "$version" || complete=false
  done
  # system names the other charts, so it waits until they're all there.
  if $complete; then sync_chart "$system" "$snapshot"; else fail "holding $system:$snapshot until the other charts copy"; fi
}

list_repos() {
  all=$(regctl repo ls "$SOURCE") || { echo "sync: error: listing $SOURCE's repositories" >&2; exit 1; }
  repos=$(printf '%s\n' "$all" | awk -v prefix="$PREFIX" 'index($0, prefix) == 1')
}

case "${MODE:-}" in
  apps) list_repos; for repo in $repos; do sync_app "$repo"; done ;;
  platform) sync_platform ;;
  *) echo "sync: error: MODE is apps or platform" >&2; exit 1 ;;
esac

if [ "$failed" -gt 0 ]; then
  echo "sync: $failed failed from $SOURCE" >&2
  exit 1
fi
echo "sync: up to date with $SOURCE"
