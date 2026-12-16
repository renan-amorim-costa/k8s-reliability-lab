---
id: "007"
title: The security gate blocks the official image - what does it take to ship?
table_broke: "none in the cluster"
table_recovered_by: "upgrade, rebuild, expiring risk acceptance with a guard"
table_recovery: "n/a"
blast_radius: none in the cluster; the image never left CI until it passed
detection: trivy image scan in .github/workflows/security.yml (HIGH and CRITICAL with a fix fail the build)
recovered_by: base line upgrade, rebuild with Alpine fixes, expiring risk acceptance guarded by a config check
recovery_seconds_warm: "n/a"
measurement: Trivy totals per CI run, 2026-12-16 (runs linked below)
status: measured
---

## The question

The image gate fails the build on any HIGH or CRITICAL vulnerability that
already has a fix. The first image this lab used was the official
`nginxinc/nginx-unprivileged:1.29-alpine`. Does an official image pass its own
consumer's gate? And if it does not, what is the smallest honest change that
does?

## What happened, run by run

| Run | Image scanned | HIGH | CRITICAL | What changed before this run |
|---|---|---|---|---|
| [49812355868](https://github.com/renan-amorim-costa/k8s-reliability-lab/actions/runs/49812355868) | `nginx-unprivileged:1.29-alpine` | 70 | 1 | first run of the gate |
| [49812874823](https://github.com/renan-amorim-costa/k8s-reliability-lab/actions/runs/49812874823) | `nginx-unprivileged:1.30.6-alpine3.24` | 28 | 5 | the 1.29 tag had stopped receiving updates in May; moved to the supported 1.30 line |
| [49813196770](https://github.com/renan-amorim-costa/k8s-reliability-lab/actions/runs/49813196770) | own build: 1.30.6 + `apk upgrade` | 2 | 4 | the upstream image is two months old and Alpine fixed its packages since; rebuilt with those fixes and scanned the result, not the download |
| [49813495567](https://github.com/renan-amorim-costa/k8s-reliability-lab/actions/runs/49813495567) | same | - | - | risk acceptance added; the new config guard failed the build (false positive, below) |
| [49813688842](https://github.com/renan-amorim-costa/k8s-reliability-lab/actions/runs/49813688842) | same | 0 open | 0 open | guard fixed; gate passed, SBOM generated, image published to GHCR |

## The six that a rebuild could not fix

All six are in nginx itself (1.30.6-r1, fixed in 1.30.7-r0). `apk upgrade`
does not reach them: the nginx package comes from the nginx.org repository,
which the upstream image removes after installing it. The fix arrives with the
next upstream release.

Each one needs a feature this deployment does not enable:

| CVE | Severity | Needs | Here |
|---|---|---|---|
| CVE-2026-113425 | CRITICAL | mail proxy module | no mail block |
| CVE-2026-121810 | CRITICAL | HTTP/3 (QUIC) | not enabled |
| CVE-2026-123007 | CRITICAL | HTTP/2 | not enabled |
| CVE-2026-123633 | CRITICAL | HTTP/2 | not enabled |
| CVE-2026-118899 | HIGH | TLS | plain HTTP on 8080; TLS would end at the ingress |
| CVE-2026-123634 | HIGH | `resolver` directive | not configured |

They are accepted in `.trivyignore` with a reason and an expiry
(2027-01-31): on that date the gate fails again, so the acceptance cannot
outlive its review.

An exception that is only written down is a promise. So every build runs
`nginx -T` on the built image and fails if any of those features appears in the
effective configuration. If someone turns on HTTP/2 later, the build breaks and
the six CVEs are back on the table.

## The guard's first false positive

The first version of the guard matched the substring `quic` and fired on line
136 of the effective config: `video/quicktime mov;`, a MIME type. Nothing
dangerous was enabled. The pattern now matches whole words
(`\<(http2|http3|quic)\>`), and it was tested both ways before shipping:
`video/quicktime` does not match; `listen 443 quic` and `http2 on` do.

## Lessons

- **An official image is not a scanned image.** The tag that looked pinned and
  safe had stopped receiving updates seven months earlier. Pinning a tag pins
  its CVEs too; the base line has to be supported, not just fixed.
- **Scan what you publish, not what you download.** The rebuild took the count
  from 33 to 6 with one line, and the gate scans the result of that line.
- **A risk acceptance needs an expiry and a check.** The reason says why the
  CVE does not apply; the guard proves it still does not apply on every build;
  the expiry forces the review.
- **A gate that blocks by mistake costs trust.** The fix for a false positive
  is a tighter rule tested on the case it must catch and the case it must not,
  never turning the gate off.
