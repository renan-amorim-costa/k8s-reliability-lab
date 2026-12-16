# The upstream image is rebuilt only when nginx releases. Alpine fixes its
# packages in between, so an image pulled as-is carries CVEs that already
# have a fix. This rebuild applies those fixes; the gate in CI scans the
# result, not the upstream image.
FROM nginxinc/nginx-unprivileged:1.30.6-alpine3.24

USER root
RUN apk upgrade --no-cache
USER 101

LABEL org.opencontainers.image.source="https://github.com/renan-amorim-costa/k8s-reliability-lab"
LABEL org.opencontainers.image.description="nginx-unprivileged with Alpine security fixes applied at build time"
