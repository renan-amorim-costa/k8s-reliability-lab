---
id: "001"
title: Pod deleted by hand
blast_radius: one of three replicas
detection: kubectl get pods
recovered_by: replicaset-controller + default-scheduler + kubelet
recovery_seconds: null
status: reproduced
lesson: 1
---

## What was done

With a Deployment declaring three replicas, one pod was deleted directly:

```bash
kubectl delete pod web-5fc9f4bf66-74l8x
```

## What the cluster did

No human action followed. The desired state was still three, so:

1. **replicaset-controller** noticed two pods against a desired three and
   created a new Pod object - `SuccessfulCreate: Created pod: web-5fc9f4bf66-tnd4l`.
   The object is created with no node assigned.
2. **default-scheduler** picked the node for the new pod -
   `Scheduled: Successfully assigned default/web-5fc9f4bf66-tnd4l to lab-control-plane`.
3. **kubelet** on that node pulled the image and started the container.

The ReplicaSet reported `DESIRED 3 / CURRENT 3 / READY 3` again, and the pod
list showed a pod with a **new name** and an age of seconds next to the two
survivors.

## Why it matters

Deleting a pod is not an outage, it is a test of the reconciliation loop. The
same loop is what brings pods back when a node dies, and it is the mechanism
Argo CD later points at a Git repository instead of at a replica count.

A pod has an owner: `kubectl describe pod` shows `Controlled By:
ReplicaSet/<name>`. Deleting the pod does not remove the intent, so the owner
rebuilds it.

## Open

Recovery time was not measured - the scenario was observed, not timed. To be
re-run with timing once the cluster has three nodes, so that scheduling to a
*different* node is part of the measurement.
