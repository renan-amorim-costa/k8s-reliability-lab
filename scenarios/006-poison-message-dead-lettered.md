---
id: "006"
title: A message that can never succeed - does it block the queue?
blast_radius: one consumer stuck retrying forever, the rest of the queue starved
detection: node messaging/queue-depth.js (exit 2 when the DLQ is not empty)
recovered_by: nack without requeue + dead-letter exchange; x-delivery-limit for the retry loop
recovery_seconds_warm: "n/a"
measurement: TO MEASURE - counts in orders.work and orders.dlq after one run
status: to-measure
---

## The question

A malformed message that is requeued on failure comes straight back to the
consumer, forever. Does the topology park it where a human can see it, and does
a message that keeps failing stop being retried?

## What to do

```powershell
cd messaging
docker compose up -d
docker compose ps                               # wait for healthy
npm install
node consumer.js                                # terminal 1
node producer.js 20 7 9                         # terminal 2: 20 orders, every 7th poison, every 9th flaky
node queue-depth.js 100 0                       # ALERT on orders.dlq, exit code 2
echo $LASTEXITCODE
docker exec lab-rabbitmq rabbitmqctl list_queues name type messages_ready messages_unacknowledged
```

Expected: orders 7 and 14 dead-lettered at once (poison); order 9 and 18
retried until the delivery limit and then dead-lettered; the other 16 acked.

## What the broker did

TO FILL with the real output.

## Lesson

TO FILL.
