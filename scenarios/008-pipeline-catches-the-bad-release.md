---
id: "008"
title: The pipeline is green on a broken release - make it catch one
blast_radius: none if caught; scenario 005 shows what it costs when it is not
detection: smoke workflow - kubectl rollout status on a throwaway kind cluster fails
recovered_by: the pull request is never merged
recovery_seconds_warm: "n/a"
measurement: TO MEASURE - smoke and security results on a pull request carrying scenario 005's bad change; run time of the smoke job
status: to-measure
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

TO FILL with the real output.

## Lesson

TO FILL.
