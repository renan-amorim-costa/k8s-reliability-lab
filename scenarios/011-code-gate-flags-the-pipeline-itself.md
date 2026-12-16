---
id: "011"
title: A code and dependency gate - its first finding is the pipeline itself
table_broke: "none in the cluster; 12 actions pulled by a movable tag"
table_recovered_by: "actions pinned by commit SHA; SCA runs even when SAST failed"
table_recovery: "gate red in 23 s, green in 32 s; bad PR blocked"
blast_radius: none in the cluster; the risk is code or a dependency that nobody scanned reaching main
detection: security workflow, job "code and dependencies (semgrep, trivy fs)" - Semgrep (SAST) and Trivy filesystem scan (SCA)
recovered_by: pin every action by commit SHA; run SCA even when SAST failed; the bad pull request is never merged
recovery_seconds_warm: "n/a"
measurement: "GitHub Actions runs 49859320845 (gate added, red), 49860064710 (fixed, green), 49861746727 and 49862513436 (pull request #3, red, blocked); local Semgrep runs on Windows for the line-ending check; 2026-12-16"
status: measured
---

## The question

The pipeline already scanned secrets (gitleaks), manifests (Trivy config) and
the built image (Trivy). Nothing read the code the repository runs, or the
dependencies it declares in lock files. Add SAST and SCA: what do they find on
the repository as it is, and do they block a pull request that adds a
vulnerable script and a vulnerable dependency?

## What was added

A `code` job in `.github/workflows/security.yml`:

- **SAST - Semgrep 1.189.0**, image pinned by digest, `p/default` rules,
  `--error` so any finding fails the job. The rules are downloaded from the
  Semgrep registry at run time and are **not** pinned: a new rule can fail a
  commit that passed yesterday.
- **A file Semgrep could not fully parse also fails the job.** Semgrep reports
  what it read and says nothing about the rest; the step counts `.errors` in
  its JSON output and fails if there is any.
- **SCA - Trivy filesystem scan** of the lock files, `--scanners vuln`, HIGH
  and CRITICAL with a fix available.

## What happened, run by run

| Run | Commit | Result | What it showed |
|---|---|---|---|
| [49859320845](https://github.com/renan-amorim-costa/k8s-reliability-lab/actions/runs/49859320845) | `9adeee7` gate added | red, 23 s | 12 findings, all `github-actions-mutable-action-tag`: every `uses:` in both workflows (10 before the new job, 2 in the new job itself) pointed at a tag, not a commit. Trivy fs skipped |
| [49860064710](https://github.com/renan-amorim-costa/k8s-reliability-lab/actions/runs/49860064710) | `861049f` actions pinned by SHA | green, 32 s | Semgrep 0 findings in 245 rules on 41 files; Trivy fs 0 CVEs in `messaging/package-lock.json` |
| [49861746727](https://github.com/renan-amorim-costa/k8s-reliability-lab/actions/runs/49861746727) | PR #3 `0cdb41c` injected: `messaging/purge.js` + lodash 4.17.15 | red, 23 s, `BLOCKED` | Semgrep `detect-child-process` on `purge.js:8`. Trivy fs **skipped** - the lodash CVEs did not appear |
| [49862513436](https://github.com/renan-amorim-costa/k8s-reliability-lab/actions/runs/49862513436) | PR #3 after `ef3c115` (SCA runs even when SAST failed) | red, 37 s, `BLOCKED` | Semgrep: the same finding. Trivy fs: 4 HIGH in lodash 4.17.15 (CVE-2020-8203, CVE-2021-23337, CVE-2026-4800, NSWG-ECO-516) |

The ruleset on `main` was updated to require the new check (five checks now).
Pull request #3 was read as `mergeStateStatus: BLOCKED` from the GitHub API,
closed without merging, and its branch deleted. The other four checks passed on
it: the injected code is not a secret, not a manifest and not in the image, so
only this job could see it.

## The injected change

`purge.js` passes a queue name from the command line straight into a shell:

```js
exec(`docker compose exec -T rabbitmq rabbitmqctl purge_queue ${queue}`, ...)
```

`node purge.js "orders; whoami"` runs `whoami` too. The fix is `execFile` with
an argument array, so there is no shell to inject into. lodash 4.17.15 was
pinned on purpose; nothing in the lab uses it.

## Lessons

- **The first finding was in the pipeline, not in the code.** Scenario 009
  pinned the image by digest because a tag is a name that can move. The
  workflows still pulled every action by tag. A moved action tag is a real
  attack: in March 2025 the tags of `tj-actions/changed-files` were pointed at
  code that printed CI secrets to the logs (CVE-2025-30066). Every action is now
  pinned by commit SHA, with the version in a comment.
- **A gate that stops at the first failure hides the second.** On the first
  push of pull request #3 the SCA step was skipped because SAST had failed, so
  the pull request showed one finding out of five. Whoever fixed the injection
  would have pushed again and only then met the lodash CVEs. The SCA step now
  runs with `if: ${{ !cancelled() }}`: every finding in one round trip.
- **The scanner read different bytes on the laptop.** Before the gate went to
  CI, a local Semgrep run on a fresh Windows clone reported
  `last-user-is-root` on `jenkins/Dockerfile` and a `PartialParsing` error on
  the same file. CI, on the same commit, reported neither. The difference was
  the line endings: Git on Windows (`core.autocrlf=true`) checked the file out
  with CRLF, and Semgrep could not parse the Dockerfile with CRLF - it stopped
  after `USER root` and never saw `USER jenkins` at the end. Measured with the
  two variables apart: CRLF gives the error and the false finding whether the
  `&&` is at the start or the end of the continued lines; LF gives neither.
  `.gitattributes` now checks out LF on every OS.
  *The first explanation was wrong:* comparing an original file with a
  rewritten one, the `&&` position looked like the cause. The rewrite had also
  changed CRLF to LF. CI disagreeing with the laptop is what exposed it.
- **A partial parse is a blind spot, not a pass.** That is why the job fails
  when Semgrep reports a file it could not read, and not only when it reports a
  finding.

## What this does not cover

- `p/default` is a general rule set, not tuned to this code; no custom rules.
- The Semgrep rules are fetched at run time, so the gate is not reproducible
  rule for rule. Pinning would mean vendoring the rules.
- SCA covers what the lock files declare. The image's own packages are covered
  by the image scan (scenario 007).
- No Sonar or Snyk; the same questions with open-source tools.
- The Jenkins pipeline (scenario 010) does not run this job yet.
