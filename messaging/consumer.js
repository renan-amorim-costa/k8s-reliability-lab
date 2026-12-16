// Consumes orders.work with manual acks and a bounded prefetch.
//   valid    -> ack
//   poison   -> nack without requeue: straight to the DLQ (retrying cannot fix it)
//   flaky    -> requeue: retried until x-delivery-limit dead-letters it
// Usage: node consumer.js [prefetch] [reject|nack]
//
// How the flaky message is requeued matters on RabbitMQ 4.3+. Only basic.reject
// (and a crashed consumer) counts as a failed delivery and moves x-delivery-count
// toward the limit; basic.nack with requeue=true only moves x-acquired-count, so
// the message is redelivered forever. 'nack' is kept to reproduce that loop
// (scenario 006, first run). Default: 'reject'.
const amqp = require('amqplib');
const { declare } = require('./topology');

const prefetch = Number(process.argv[2] || 10);
const requeueWith = process.argv[3] || 'reject';
if (!['reject', 'nack'].includes(requeueWith)) {
  console.error(`unknown requeue mode '${requeueWith}', use reject or nack`);
  process.exit(1);
}
const seen = { ack: 0, dlq: 0, retry: 0 };

(async () => {
  const conn = await amqp.connect(process.env.AMQP_URL || 'amqp://localhost');
  const ch = await conn.createChannel();
  await declare(ch);
  await ch.prefetch(prefetch);   // at most N unacked messages in flight for this consumer

  await ch.consume('orders.work', (msg) => {
    let order;
    try {
      order = JSON.parse(msg.content.toString());
    } catch {
      seen.dlq++; ch.nack(msg, false, false); return;
    }
    const headers = msg.properties.headers || {};
    const failed = headers['x-delivery-count'] || 0;     // failed deliveries: what the limit counts
    const acquired = headers['x-acquired-count'] || 0;   // every time it was handed to a consumer
    if (order.poison) {
      seen.dlq++;
      console.log(`order ${order.id}: poison, dead-lettered`);
      ch.nack(msg, false, false);
    } else if (order.flaky) {
      seen.retry++;
      console.log(`order ${order.id}: failed, ${requeueWith} requeue (failed: ${failed}, acquired: ${acquired})`);
      if (requeueWith === 'reject') ch.reject(msg, true);
      else ch.nack(msg, false, true);
    } else {
      seen.ack++;
      ch.ack(msg);
    }
  }, { noAck: false });

  console.log(`consuming orders.work with prefetch=${prefetch}, requeue via ${requeueWith}; Ctrl+C to stop`);
  process.on('SIGINT', async () => {
    console.log('totals', seen);
    await conn.close();
    process.exit(0);
  });
})().catch((err) => { console.error(err); process.exit(1); });
