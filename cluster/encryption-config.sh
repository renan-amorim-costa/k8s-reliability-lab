#!/usr/bin/env bash
# Writes the API server's encryption config for Secrets (scenario 014), with a
# fresh random key, to cluster/.local/ - a directory Git ignores. Run it once,
# from the repository root, before `kind create cluster`.
#
# It never overwrites an existing file: a cluster whose key is replaced can no
# longer read the Secrets it already stored (measured in scenario 014).
set -euo pipefail

dir="$(cd "$(dirname "$0")" && pwd)/.local"
file="$dir/encryption-config.yaml"
mkdir -p "$dir"

if [ -f "$file" ]; then
  echo "kept the existing key: $file"
  exit 0
fi

umask 077
key="$(head -c 32 /dev/urandom | base64)"
cat > "$file" <<EOF
apiVersion: apiserver.config.k8s.io/v1
kind: EncryptionConfiguration
resources:
  - resources: ["secrets"]
    providers:
      - aescbc:            # the first provider encrypts everything written from now on
          keys:
            - name: key1
              secret: $key
      - identity: {}       # still reads Secrets written before encryption was on
EOF
echo "wrote $file"
