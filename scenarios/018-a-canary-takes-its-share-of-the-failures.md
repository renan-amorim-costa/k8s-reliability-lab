---
id: "018"
title: A canary takes 10% of the traffic - and a broken one fails 10% of the users while Kubernetes says it is fine
table_broke: "a canary release that answered 500 on every page while its pod stayed Ready; a misspelled backend name"
table_recovered_by: "a person setting the canary's weight to 0 on the HTTPRoute; nothing in Kubernetes raised an alarm"
table_recovery: "about 10% of requests failed (97 to 106 of 1,000); a weight change reached Envoy in 0.15 s"
blast_radius: the share of requests the route gives the canary, whatever its number of pods
detection: a client inside the cluster counting status codes and the version header of every answer; the HTTPRoute status only for the misspelled name
recovered_by: the weight of the canary set to 0, by hand
recovery_seconds_warm: "0.15"
measurement: "kind v1.37.0, Envoy Gateway v1.10.1, Gateway API v1.6.1; 3 splits of 1,000 requests per case, 3 weight rollbacks timed with the kernel clock (10 ms steps); 2026-12-17"
status: measured
---

## The question

The roadmap had an Ingress. In the meantime the ingress-nginx project was
retired and its repository archived (March 2026), and the Kubernetes answer
for traffic is now Gateway API, where sending a share of the requests to a
new version is part of the standard. So: does a weight of 10 really send 10%
of the requests? And when that 10% is a bad release, who notices?

## How it was measured

Envoy Gateway v1.10.1 runs the Gateway (`gateway/gateway.yaml`): one HTTP
listener, and an HTTPRoute that splits the requests between `web` (three pods)
and `web-canary` (one pod) by weight. The canary (`gateway/canary.yaml`) is the
same image with its own nginx config; a second config makes every page answer
500 while `/healthz`, which its probes check, keeps answering 200.

`scripts/measure-gateway.sh` calls the Gateway from a pod inside the cluster
and records the status code and the `X-Config-Version` header of each answer:
`2` is `web`, `canary` and `canary-broken` are the canary. `split` sends
requests back to back and counts them; `watch` sends one every 0.2 s with the
time on each.

## What happened

**Install.** `kubectl apply --server-side` of the release manifest (checksum
in `gateway/gateway.yaml`): the controller was Available in 32 s. The Gateway
then stayed `Programmed=False`, reason `AddressNotAssigned`: Envoy Gateway
exposes it through a `LoadBalancer` Service, and on kind nothing hands out an
external address. The Envoy pod was up and served all 200 of 200 requests
through the Service's cluster address. The condition reports the external
address, not whether traffic flows.

**The split.** Weights 90 and 10, a healthy canary:

| Run | web | canary |
|---|---|---|
| 1 | 899 | 101 |
| 2 | 898 | 102 |
| 3 | 903 | 97 |

Three pods against one, and the canary still got its 10%. The weight is a
share of requests, not of pods.

**A broken canary.** The canary was switched to the config that answers 500.
The new pod was `1/1 Ready` 2 s later, and `kubectl rollout status` printed
`successfully rolled out`. The first 500 reached the client 4 s after the
change. With the canary at weight 10:

| Run | 200 from web | 500 from the canary |
|---|---|---|
| 1 | 894 | 106 |
| 2 | 903 | 97 |
| 3 | 899 | 101 |

The pod stayed Ready with no restarts the whole time, and the HTTPRoute said
`Accepted=True`, `ResolvedRefs=True`. Every signal Kubernetes has was green
while one request in ten failed.

**Taking it out.** To time the fix, the canary got all the traffic (weight
100, every answer a 500) and then weight 0. The client read the kernel clock
(`/proc/uptime`, 10 ms steps) before each request, and the same clock was read
just before the change was sent:

| Run | Last 500 | First 200 | From the change to the first 200 |
|---|---|---|---|
| 1 | +0.13 s | +0.14 s | 0.14 s |
| 2 | +0.14 s | +0.15 s | 0.15 s |
| 3 | +0.14 s | +0.15 s | 0.15 s |

No request in between, and no 500 after the first 200. With the canary back at
10%, three more rollbacks gave the same picture: the last 500 came in the same
second as the change, or before it.

**A misspelled backend.** The canary's name in the route was changed to
`web-canry`, weight 10. Envoy itself answered 500 for that share, 98 and 116
of 1,000, with no version header, since no pod was ever called. This time the
route knew: `ResolvedRefs=False`, `BackendNotFound: service default/web-canry
not found`. But `kubectl get httproute` showed only the name, no hostnames and
the age. The condition is only in the status.

## Lessons

**Ready means the probe passed, not that users are served.** The probe checked
a page that worked, and the release broke the pages people use. A readiness
probe on `/` would probably have taken this pod out of the Service (not
measured), but a release can break the one page the probe does not check.
Only a check that looks at real traffic catches that.

**The rollback is fast. Noticing is the slow part.** Moving the weight took
0.15 s. The failure ran until a person looked at the client's counts, and no
alert, status or event would have told anyone. What is missing is something
that watches the canary's error rate and moves the weight on its own: the next
item on the roadmap.

**A weight is a promise about blast radius.** 10% of requests failed, never
more, whatever the pod count. That is the reason to start a canary small.

**Read the conditions, not the table.** `Programmed=False` on a Gateway that
was serving, and a broken backend that `kubectl get` did not show: the truth
was in `status.conditions` both times, and both times it was more specific
than the summary.

## Not measured

- Retries and outlier detection in Envoy, which could hide or eject a failing
  backend. Both were left at Envoy Gateway's defaults, and the counts show no
  retry: about 10% of requests failed, not fewer.
- HTTPS, more than one route, and the Gateway reached from outside the
  cluster.
- An automatic rollback. That is the next scenario.
