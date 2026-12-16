---
id: "010"
title: The same pipeline on Jenkins - the build fails on a network nobody configured
table_broke: "every Jenkins build"
table_recovered_by: "explicit DNS for the Docker-in-Docker daemon"
table_recovery: "red build #1, green build #2 in 51s"
blast_radius: every Jenkins build; the pipeline code was right, the daemon could not resolve names
detection: Jenkins console - apk "DNS: transient error", trivy "failed to download checks bundle"
recovered_by: an explicit DNS for the Docker-in-Docker daemon (docker compose command --dns)
recovery_seconds_warm: "n/a"
measurement: "Jenkins builds #1 and #2 (console logs, step timestamps); nslookup from a container inside dind with the default, 8.8.8.8, 1.1.1.1 and Docker Desktop's resolver"
status: measured
---

## The question

The security gates already ran on GitHub Actions. The job description asks for
Jenkins and Groovy, so the same gates were written as a `Jenkinsfile` with a
shared library, and the controller as code (`jenkins/`). Does the same pipeline
run on a Jenkins that nobody configured by hand?

## What happened

2026-12-16, Jenkins 2.580.3 LTS in Docker Desktop, builds running against a
`docker:29.10.2-dind` daemon. The controller came up with the job already
created by Job DSL and the shared library registered by JCasC - no clicks.

**Build #1 - FAILURE after 1 min 45 s:**

```
Secrets          no leaks found
Manifests        ERROR [misconfig] Falling back to embedded checks
                 err="failed to download checks bundle ... Get "https://mirror.g...
                 (passed, but 76 s spent waiting for the download to time out)
Pinned digest    ...:1.30.6-patch1 pinned at sha256:791657bd... - matches the registry
Build            WARNING: fetching https://dl-cdn.alpinelinux.org/alpine/v3.24/main/x86_64/APKINDEX.tar.gz:
                 DNS: transient error (try again later)
                 ERROR: process "/bin/sh -c apk upgrade --no-cache" did not complete successfully: exit code: 99
Exception guard, Image gate, SBOM   skipped due to earlier failure(s)
```

The pull of the gitleaks image from ghcr.io had worked, and so had the pin
check, which queries the registry from the Jenkins container. Only processes
running **inside containers started by the dind daemon** could not reach the
network.

**Diagnosis**, from inside the dind container:

```
docker run --rm alpine:3.24 cat /etc/resolv.conf     nameserver 8.8.4.4   # Used default nameservers.
nslookup dl-cdn.alpinelinux.org                      connection timed out; no servers could be reached
  with --dns 8.8.8.8                                 connection timed out
  with --dns 1.1.1.1                                 connection timed out
  with --dns 192.168.65.7  (Docker Desktop)          Address: 151.101.250.132
```

The dind container resolves names through compose's embedded DNS
(`127.0.0.11`), which only exists in its own network namespace. Containers it
starts cannot use it, so Docker falls back to Google's public resolvers - and
this network does not let DNS out to public resolvers. Image pulls worked
because the daemon itself, not a nested container, does those.

**Fix:** the dind service now starts the daemon with
`--dns ${DIND_DNS:-192.168.65.7}` (Docker Desktop's resolver, overridable on a
Linux host).

**Build #2 - SUCCESS in 51 s**, every stage green:

| Stage | Time | Result |
|---|---|---|
| Secrets (gitleaks, whole history) | ~1 s | no leaks found |
| Manifests (trivy config) | ~5 s | clean - 76 s in build #1 |
| Pinned digest | ~2 s | matches the registry |
| Build | ~5 s | `apk upgrade` reached the mirror |
| Exception guard | ~1 s | none of mail, HTTP/2, HTTP/3, TLS or resolver enabled |
| Image gate (trivy, `.trivyignore`) | ~26 s | pass, accepted CVEs suppressed (first run downloads the DB) |
| SBOM (syft, CycloneDX) | ~8 s | archived as a build artifact |

## Lesson

**"Works in CI" is a statement about one network.** The same commands passed
on GitHub's runners and failed here because of where DNS queries were allowed
to go. Nothing in the pipeline changed between build #1 and #2; one line in
the daemon's configuration did.

**Read which process failed, not only which stage.** Pull worked, the registry
query worked, `apk` and trivy's download did not. The split pointed at nested
containers before any packet was captured.

**A fallback that hides an outage still costs time.** Trivy "fell back to
embedded checks" and passed, so the stage was green - but it spent 76 seconds
timing out first. A green stage with an `ERROR` line in it deserves a look.
