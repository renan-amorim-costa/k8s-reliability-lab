#!/usr/bin/env bash
# The CVEs accepted in .trivyignore live in nginx features this server does not
# use. If one of them gets turned on, the acceptance no longer holds: fail.
# (scenario 007; \< \> are word boundaries so 'video/quicktime' is not 'quic')
# With a second argument (a conf.d directory, e.g. apps/nginx) the check runs
# on the configuration the pod really serves: the image plus the ConfigMap
# mounted over /etc/nginx/conf.d. A config nginx rejects fails here too.
set -euo pipefail
image="$1"
confd="${2:-}"
mount=()
if [ -n "$confd" ]; then
  mount=(-v "$(cd "$confd" && pwd):/etc/nginx/conf.d:ro")
fi
if ! raw=$(docker run --rm "${mount[@]}" "$image" nginx -T 2>&1); then
  echo "$raw" >&2
  echo "ERROR: nginx rejected the configuration" >&2
  exit 1
fi
config=$(echo "$raw" | grep -v '^[[:space:]]*#')
if echo "$config" | grep -nE '\<(http2|http3|quic)\>|ssl_certificate|listen[^;]*ssl|^[[:space:]]*mail[[:space:]]*\{|^[[:space:]]*resolver[[:space:]]'; then
  echo "ERROR: a feature covered by .trivyignore is enabled - the risk acceptance no longer holds" >&2
  exit 1
fi
echo "none of mail, HTTP/2, HTTP/3, TLS or resolver is enabled"
