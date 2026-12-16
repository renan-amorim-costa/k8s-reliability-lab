// Publishes N orders with publisher confirms: the script only reports success
// after the broker has taken responsibility for every message.
// Usage: node producer.js [count] [poisonEvery] [flakyEvery]
const amqp = require('amqplib');
const { declare } = require('./topology');

const count = Number(process.argv[2] || 20);
const poisonEvery = Number(process.argv[3] || 7);   // malformed: can never succeed
const flakyEvery = Number(process.argv[4] || 0);    // fails every time it is tried

(async () => {
  const conn = await amqp.connect(process.env.AMQP_URL || 'amqp://localhost');
  const ch = await conn.createConfirmChannel();
  await declare(ch);

  for (let i = 1; i <= count; i++) {
    const body = {
      id: i,
      amount: 10 * i,
      poison: poisonEvery > 0 && i % poisonEvery === 0,
      flaky: flakyEvery > 0 && i % flakyEvery === 0,
    };
    ch.publish('orders', 'order', Buffer.from(JSON.stringify(body)), {
      persistent: true,
      contentType: 'application/json',
      messageId: String(i),
    });
  }
  await ch.waitForConfirms();   // throws if the broker nacked any publish
  console.log(`published and confirmed: ${count}`);
  await conn.close();
})().catch((err) => { console.error(err); process.exit(1); });
