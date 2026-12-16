---
id: "009"
title: One tag, ten different images - which one is running?
table_broke: "every node that pulls the tag later"
table_recovered_by: "pin by digest, checked in CI; publish each tag once"
table_recovery: "60s push to pinned pods"
blast_radius: every node that pulls the tag later gets bytes nobody tested; a rollback by tag may not return what ran before
detection: CI push logs (one digest per push) against the pods' imageID
recovered_by: manifest pinned by digest, checked against the registry in CI; CI publishes a tag once and refuses to overwrite it
recovery_seconds_warm: "n/a"
measurement: "digests from the docker push lines of ten security runs; pods' imageID before and after; publish and pin-check lines from the first runs with the fix; Pulled events"
status: measured
---

## The question

The deployment said `k8s-reliability-lab-web:1.30.6-patch1`, and a pinned tag
looked like a fixed version. Scenario 005 noticed that the pipeline rebuilds
and re-pushes that tag on every push to `main`. Does the same tag still mean
the same image?

## What was there before the fix

The `image/` directory last changed in commit `e950013`. After that, ten
pushes to `main` touched only documentation, scenarios and workflows. Each one
rebuilt the image and pushed it under the same tag. From the logs of those ten
`security` runs (`docker push` prints the digest it wrote):

| Push (UTC, 2026-12-16) | Commit | Digest written to `1.30.6-patch1` |
|---|---|---|
| 13:58:18 | `dbdaca9` | `sha256:9bccf349...` |
| 14:00:54 | `0ff0bdf` | `sha256:051c8cab...` |
| 14:04:35 | `6ede49e` | `sha256:194e0f07...` |
| 14:16:35 | `73d5adf` | `sha256:432c4e02...` |
| 14:25:15 | `fcaef22` | `sha256:535fce97...` |
| 14:30:04 | `9fbc293` | `sha256:2daa7d5d...` |
| 14:36:53 | `bf74b75` | `sha256:4b41d69e...` |
| 14:49:05 | `d0b930f` | `sha256:a4eb44e5...` |
| 14:56:28 | `0552c29` | `sha256:9c00447a...` |
| 15:05:38 | `ee8ec7f` | `sha256:791657bd...` |

**Ten pushes, ten different images, one tag**, with the same Dockerfile every
time. The build is not reproducible: `apk upgrade` installs whatever Alpine
published that minute, and every build stamps new timestamps into the layers.

And the cluster:

```
kubectl get pods -l app=web -o jsonpath='{...}{.status.containerStatuses[0].imageID}'
web-7b5b5dbdd-m9bbm  lab-worker2  created 14:01:00Z  ...@sha256:9bccf349...
web-7b5b5dbdd-nfswr  lab-worker   created 14:23:15Z  ...@sha256:9bccf349...
web-7b5b5dbdd-tfdp2  lab-worker2  created 14:23:15Z  ...@sha256:9bccf349...

docker buildx imagetools inspect ...:1.30.6-patch1   Digest: sha256:791657bd...
```

The pods were running the first of the ten builds. Two of them were created
25 minutes later, after the tag had moved four times, and still got
`9bccf349`: the image was already on their nodes and the default pull policy
for a non-`latest` tag is `IfNotPresent`, so the kubelet never asked the
registry. All three agreeing was luck of the cache. A new node, or a node that
had evicted the image, would have pulled `791657bd` under the same name - a
build no scenario ever ran.

## What changed

- `apps/web-deployment.yaml` pins `...:1.30.6-patch1@sha256:791657bd...`. With
  a digest the tag is a label for humans; the kubelet pulls those exact bytes
  or nothing.
- `smoke.yml` fails if the manifest is not pinned by digest, or if the digest
  is not the one the registry has for that tag. The throwaway cluster pulls
  the image by that digest, so smoke tests byte for byte what Argo CD runs.
- `image/TAG` names what `image/` builds. On `main`, `security.yml` publishes
  a tag **once**: if it already exists and `image/` did not change, nothing is
  pushed; if `image/` changed and the tag exists, the run fails with "bump
  image/TAG".
- Changing the image is now two steps: a commit that changes `image/` and
  bumps `image/TAG` (CI builds, scans and publishes it once), then a commit
  that pins the new digest the publish step prints. The second one is what
  Argo CD rolls out.

## What to do

```powershell
git add image/TAG apps/web-deployment.yaml .github/workflows scenarios README.md
git commit -m "..."
git push
# security: "already published and image/ did not change: nothing to publish"
# smoke:    "pinned at sha256:791657bd... - matches the registry"
# Argo CD applies the pinned manifest: a rolling update to the digest
kubectl get pods -l app=web -o jsonpath='{range .items[*]}{.metadata.name} {.status.containerStatuses[0].imageID}{"\n"}{end}'
```

## What happened

Push of `eab9092` at 15:09:47 UTC.

```
security  ...:1.30.6-patch1 is already published and image/ did not change: nothing to publish
smoke     ...:1.30.6-patch1 pinned at sha256:791657bd... - matches the registry
          HTTP 200 in 0.001634s
```

The tag stopped moving: for the first time since `e950013`, a push to `main`
did not write a new image under `1.30.6-patch1`.

Argo CD applied the pinned manifest at 15:10:34 (automated sync, 47 s after
the push - this time the poll came early). The pod template changed, so it was
a rolling update to a new ReplicaSet:

```
web-74474b86dc-kfmf4  lab-worker2  Ready 15:10:39  ...@sha256:791657bd...
web-74474b86dc-q2tvv  lab-worker   Ready 15:10:44  ...@sha256:791657bd...
web-74474b86dc-z5nbp  lab-worker2  Ready 15:10:47  ...@sha256:791657bd...

Pulled  kfmf4  Successfully pulled image "...:1.30.6-patch1@sha256:791657bd..." in 3.035s   (lab-worker2)
Pulled  q2tvv  Successfully pulled image "...:1.30.6-patch1@sha256:791657bd..." in 3.094s   (lab-worker)
Pulled  z5nbp  already present on machine                                           (lab-worker2)
```

- All three pods now run the digest the manifest names, the registry holds
  and smoke tested.
- With the tag, the nodes had answered from cache for an hour. With the
  digest, each node pulled once (32 MB, about 3 s), because a digest it did
  not have cannot be satisfied by an image that merely has the same name.
  The second pod on `lab-worker2` found the digest already there.
- From push to three Ready pods on the pinned image: 60 s.

## Lesson

**A tag is a name, a digest is the thing.** `1.30.6-patch1` looked like a
pinned version and held ten different images in one afternoon. Nothing broke,
which is the dangerous part: the cluster ran an image that no longer existed
under that name, and the next node would have run one that no scenario had
tested. Rollback by tag has the same flaw - "go back to the previous tag" may
not give back the previous bytes.

**The cache hides it.** `IfNotPresent` is why every pod agreed: they never
asked the registry. Drift between what is published and what runs stays
invisible until a node is replaced, which is exactly when nobody is looking.

**Make the pin checked, not just written.** A digest typed into a manifest can
go stale too. Smoke compares it with the registry on every pull request and
deploys by it, and the security workflow refuses to overwrite a published tag,
so the two cannot drift apart silently.

**What is still open:** the build itself is not reproducible (`apk upgrade`
at build time), so rebuilding the same commit gives a new digest. That is now
harmless - a tag is published once - but it means "rebuild from source" is not
a way to recover a lost image. Signing the digest (cosign) and verifying it at
admission would be the next layer; not done here.
