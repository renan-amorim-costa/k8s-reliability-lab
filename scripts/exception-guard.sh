#!/usr/bin/env bash
# The CVEs accepted in .trivyignore live in nginx features this server does not
# use. If one of them gets turned on, the acceptance no longer holds: fail.
# (scenario 007; \< \> are word boundaries so 'video/quicktime' is not 'quic')
set -euo pipefail
image="$1"
config=$(docker run --rm "$image" nginx -T 2>/dev/null | grep -v '^[[:space:]]*#')
if echo "$config" | grep -nE '\<(http2|http3|quic)\>|ssl_certificate|listen[^;]*ssl|^[[:space:]]*mail[[:space:]]*\{|^[[:space:]]*resolver[[:space:]]'; then
  echo "ERROR: a feature covered by .trivyignore is enabled - the risk acceptance no longer holds" >&2
  exit 1
fi
echo "none of mail, HTTP/2, HTTP/3, TLS or resolver is enabled"
