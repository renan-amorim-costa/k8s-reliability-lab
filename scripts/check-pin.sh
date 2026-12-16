#!/usr/bin/env bash
# The manifest must pin the image by digest, and the digest must be the one the
# registry has for that tag (scenario 009). Used by GitHub Actions and Jenkins.
set -euo pipefail
manifest="${1:-apps/web-deployment.yaml}"
ref=$(grep -m1 'image:' "$manifest" | awk '{print $2}')
case "$ref" in
  *@sha256:*) ;;
  *) echo "ERROR: $ref is not pinned by digest" >&2; exit 1 ;;
esac
tag="${ref%@*}"; pinned="${ref#*@}"
actual=$(docker buildx imagetools inspect "$tag" --format '{{.Manifest.Digest}}')
if [ "$pinned" != "$actual" ]; then
  echo "ERROR: the registry has $tag at $actual, the manifest pins $pinned" >&2
  exit 1
fi
echo "$tag pinned at $pinned - matches the registry"
