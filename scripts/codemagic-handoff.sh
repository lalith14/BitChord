#!/bin/bash
# Codemagic's last step: hand the IPA it just built to GitHub so "Publish IPA for Feather" can
# release it and add it to the Feather source, as it does for GitHub's own builds.
#   1. upload the IPA to a temporary pre-release "codemagic-<sha7>-<build>" at the built commit
#   2. start "Publish IPA for Feather" (on main) with staging_tag=<that tag>; it deletes the
#      temporary release when it's done
# Needs GITHUB_TOKEN (saved in Codemagic, never in the repo): a fine-grained token for this
# repository with Contents and Actions read/write. Without it this says so and exits 0.
set -euo pipefail

REPO="${GITHUB_REPO:-lalith14/BitChord}"
API="https://api.github.com/repos/${REPO}"

if [[ -z "${GITHUB_TOKEN:-}" ]]; then
  echo "handoff: no GITHUB_TOKEN in Codemagic, so not publishing to Feather. The IPA is under this build's Artifacts."
  exit 0
fi

IPA="$(ls build/*.ipa | head -n 1)"
NAME="$(basename "$IPA")"            # BitChord-<version>-<build>.ipa, from make-ipa.sh
SHA="$(git rev-parse HEAD)"
BUILD="${NAME%.ipa}"; BUILD="${BUILD##*-}"
[[ "$BUILD" =~ ^[0-9]+$ ]] || BUILD=0
TAG="codemagic-${SHA:0:7}-${BUILD}"
echo "handoff: ${NAME} ($(du -h "$IPA" | cut -f1)) from ${SHA:0:7} as temporary release ${TAG}"

gh_api() {  # method url [json-body]; prints the response, fails on HTTP errors
  local method="$1" url="$2" body="${3:-}"
  curl -sS --fail-with-body -X "$method" "$url" \
    -H "Authorization: Bearer ${GITHUB_TOKEN}" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    ${body:+-H "Content-Type: application/json" --data "$body"}
}

# A rerun of the same commit replaces the temporary release.
if old="$(gh_api GET "${API}/releases/tags/${TAG}" 2>/dev/null)"; then
  old_id="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])' <<<"$old")"
  gh_api DELETE "${API}/releases/${old_id}" >/dev/null
  gh_api DELETE "${API}/git/refs/tags/${TAG}" >/dev/null 2>&1 || true
  echo "handoff: replaced an earlier temporary release ${TAG}"
fi

body="$(python3 - "$TAG" "$SHA" <<'PY'
import json, sys
tag, sha = sys.argv[1], sys.argv[2]
print(json.dumps({"tag_name": tag, "target_commitish": sha, "name": f"Codemagic build {sha[:7]} (temporary)",
                  "body": "Temporary: handed over by Codemagic for Publish IPA for Feather, which deletes it.",
                  "prerelease": True, "draft": False}))
PY
)"
release="$(gh_api POST "${API}/releases" "$body")"
release_id="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])' <<<"$release")"

curl -sS --fail-with-body -X POST \
  "https://uploads.github.com/repos/${REPO}/releases/${release_id}/assets?name=${NAME}" \
  -H "Authorization: Bearer ${GITHUB_TOKEN}" \
  -H "Accept: application/vnd.github+json" \
  -H "Content-Type: application/octet-stream" \
  --data-binary @"$IPA" >/dev/null
echo "handoff: uploaded ${NAME} to ${TAG}"

gh_api POST "${API}/actions/workflows/publish-ipa.yml/dispatches" \
  "{\"ref\":\"main\",\"inputs\":{\"staging_tag\":\"${TAG}\",\"codemagic_branch\":\"${CM_BRANCH:-}\"}}" >/dev/null
echo "handoff: started Publish IPA for Feather for ${TAG}; it shows in GitHub's Actions list as \"Publish: Codemagic ${TAG}\""
