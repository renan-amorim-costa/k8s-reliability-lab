---
id: "008"
title: The pipeline is green on a broken release - make it catch one
table_broke: "none, caught before the merge"
table_recovered_by: "smoke test on a throwaway kind cluster in CI"
table_recovery: "red in 3 min 9 s"
blast_radius: none if caught; scenario 005 shows what it costs when it is not
detection: smoke workflow - kubectl rollout status on a throwaway kind cluster fails
recovered_by: the pull request is never merged
recovery_seconds_warm: "n/a"
measurement: "GitHub Actions step timestamps and logs: smoke on main (baseline) and on pull request #1 carrying scenario 005's bad change"
status: measured
---

## The question

In scenario 005 a commit with a readiness probe on a path that returns 404
passed the security pipeline in 39 seconds and reached the cluster. The probe
held it back from traffic, but only after it was deployed. Can the pipeline
refuse it before the merge?

## What changed

`.github/workflows/smoke.yml`, on every pull request and push to `main`:

1. build the image the manifest names (not the one already in GHCR)
2. create a throwaway kind cluster from `cluster/kind-cluster.yaml`
3. load the image into the nodes, `kubectl apply -f apps/`
4. `kubectl rollout status --timeout=120s` - a pod that never becomes Ready fails here
5. call `http://web/` from a pod inside the cluster - DNS, Service and pod together
6. on failure, print pods, the Deployment and the last events

## What to do

```powershell
git switch -c bad-readiness
# readinessProbe path: /  ->  /does-not-exist
git commit -am "Bad release on purpose: readiness probe on a path that returns 404"
git push -u origin bad-readiness
gh pr create --fill
gh pr checks --watch            # expected: security green, smoke red
gh pr close --delete-branch     # never merged
git switch main
```

## What the pipeline did

2026-12-16, GitHub-hosted `ubuntu-latest`, kind v0.33.0.

**Baseline - the good release on `main`** (run 49824364962): green in 1 min 24 s.
The three-node cluster took 47 s to create, the rollout 6 s, and the call
through the Service answered `HTTP 200 in 0.001406s`.

**Pull request #1 - readiness probe on `/does-not-exist`** (same change as
scenario 005, this time on a branch):

| Check | Result | Time |
|---|---|---|
| secret scanning (gitleaks) | pass | 8 s |
| manifest misconfiguration (trivy config) | pass | 13 s |
| build, scan, SBOM (image) | pass | 37 s |
| **smoke: deploy to a throwaway cluster and call it** | **fail** | 3 min 9 s |

```
Waiting for deployment "web" rollout to finish: 0 of 3 updated replicas are available...
error: timed out waiting for the condition                      (after 120 s)

web-77bdfd8bf-2m7ms   0/1   Running   0   2m   lab-worker2
web-77bdfd8bf-fklp8   0/1   Running   0   2m   lab-worker
web-77bdfd8bf-tllt9   0/1   Running   0   2m   lab-worker
Readiness:  http-get http://:http/does-not-exist ... period=5s failureThreshold=2
Warning  Unhealthy  pod/web-77bdfd8bf-fklp8  Readiness probe failed: HTTP probe failed with statuscode: 404
```

- The three security checks passed the bad change, exactly as in scenario 005.
  The smoke check failed it, and the failure step printed the cause without
  anyone opening a terminal: three pods running but never Ready, the probe
  path, and the 404 from the probe.
- The failure cost 3 min 9 s, of which 120 s is the rollout timeout. A broken
  release can only be declared broken after waiting for it to have had a fair
  chance; the timeout is that chance, and the price of a red check.
- Same ReplicaSet name again, `web-77bdfd8bf`, on a cluster that did not exist
  two minutes earlier: the name is a hash of the pod template, so the same bad
  template gets the same name on any cluster.
- Both pull requests were closed without merging. `main` and the local cluster
  never saw the change.

## Lesson

**Test that it works, not only what it is made of.** Scanners answer "is this
release safe to build from"; they cannot answer "does it serve". Deploying to
a throwaway cluster and waiting for the readiness probe turns the health
contract the cluster already enforces (scenario 003) into a check that runs
before the merge, where a failure costs three minutes of CI instead of a
release.

**A red check only protects if it is required.** On pull request #1 nothing
stopped a merge: the check informed and a person decided. A repository ruleset
on `main` now requires all four checks (smoke, image, trivy config, gitleaks)
and blocks force-push and deletion. Pull request #2, carrying the same bad
change, was reported `mergeStateStatus: BLOCKED` while the checks ran and after
smoke failed (3 min 8 s; the three security checks passed again). The
repository admin role can bypass the rule, so the owner can keep pushing
straight to `main` in a one-person repository; that bypass is the documented
exception, and in a team nobody would hold it. The block was read from the
GitHub API; a merge was not attempted. The bypass is not silent: the next direct push to `main`
was accepted with `remote: Bypassed rule violations for refs/heads/main: - 4 of
4 required status checks are expected.`, so every use of the exception leaves
a line in the push output and in the ruleset's insights.

**What this smoke test does not cover.** It proves the pods become Ready and
`/` answers 200 through the Service. It does not test behaviour under load,
other paths, or what happens when the old version is still running next to the
new one - on a fresh cluster there is no old version, so every pod is new.
Scenario 005 covers that side in the real cluster.
