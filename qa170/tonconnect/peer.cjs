'use strict';
// A real TON Connect dApp. Only the HTTP bridge and manifest are local fixtures.
const http = require('node:http');
const {randomBytes} = require('node:crypto');
const {once} = require('node:events');
const {createInterface} = require('node:readline');
const assert = require('node:assert/strict');
const {TonConnect, UserRejectsError} = require('@tonconnect/sdk');
const verifyTon = require('./verify_ton.cjs');

const report = data => process.stdout.write('TON_QA ' + JSON.stringify(data) + '\n');
let stage = 'bridge';

async function run() {
  const input = createInterface({input: process.stdin})[Symbol.asyncIterator]();
  const {address, publicKey} = JSON.parse((await input.next()).value);
  const streams = new Map(), waiting = new Map();
  let serial = 0, dapp, first, replayed = false;
  function deliver(to, envelope) {
    const event = 'id: ' + (++serial) + '\ndata: ' + JSON.stringify(envelope) + '\n\n';
    const stream = streams.get(to);
    if (stream) stream.write(event);
    else waiting.set(to, (waiting.get(to) || '') + event);
  }

  const server = http.createServer(async (req, res) => {
    const {pathname, searchParams} = new URL(req.url, 'http://127.0.0.1');
    const from = searchParams.get('client_id');
    const to = searchParams.get('to');
    if (pathname === '/list') return res.end('[]');
    if (pathname === '/bridge/events' && from && req.method === 'GET') {
      res.writeHead(200, {'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache'});
      streams.set(from, res);
      res.on('close', () => { if (streams.get(from) === res) streams.delete(from); });
      res.write(': ready\n\n' + (waiting.get(from) || ''));
      waiting.delete(from);
      return;
    }
    if (pathname !== '/bridge/message' || !from || !to || req.method !== 'POST') {
      return res.writeHead(404).end();
    }
    let message = '';
    for await (const chunk of req) message += chunk;
    const envelope = {from, message};
    if (from === dapp) {
      // Deliver the previous, already declined request again before the retry.
      // The bridge only sees opaque ciphertext, never the wallet's session key.
      if (!first) first = envelope;
      else if (!replayed) {
        deliver(to, first);
        replayed = true;
      }
    }
    deliver(to, envelope);
    res.writeHead(200, {'Content-Type': 'application/json'});
    res.end(JSON.stringify({statusCode: 200, message: 'OK'}));
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const port = server.address().port;
  const local = 'http://127.0.0.1:' + port;
  const cache = new Map();
  const connector = new TonConnect({
    manifestUrl: 'https://demo.example/tonconnect-manifest.json',
    walletsListSource: local + '/list',
    analytics: {mode: 'off'},
    storage: {
      getItem: async k => cache.get(k) ?? null,
      setItem: async (k, v) => { cache.set(k, v); },
      removeItem: async k => { cache.delete(k); }
    }
  });
  connector.setConnectionNetwork('-3');
  stage = 'connect';
  const connected = new Promise((resolve, reject) =>
    connector.onStatusChange(w => { if (w) resolve(w); }, reject));
  const link = connector.connect({
    bridgeUrl: local + '/bridge', universalLink: 'https://wallet.example/connect'
  });
  dapp = new URL(link).searchParams.get('id');
  const text = 'Wallet QA ' + randomBytes(16).toString('hex');
  report({link, port, text});
  const {account} = await connected;
  const from = '0:' + Buffer.from(address, 'base64url').subarray(2, 34).toString('hex');
  assert.equal(account.address, from);
  assert.equal(account.chain, '-3');
  assert.equal(account.publicKey, publicKey);

  stage = 'decline';
  const request = {type: 'text', text, network: '-3', from};
  await assert.rejects(connector.signData(request), UserRejectsError);
  stage = 'retry';
  const reply = await connector.signData(request);
  assert.ok(replayed);
  stage = 'verify';
  const options = {domain: 'demo.example', from};
  assert.ok(verifyTon(address, publicKey, text, reply, options));
  assert.ok(!verifyTon(address, publicKey, text + '!', {
    ...reply, payload: {...reply.payload, text: text + '!'}
  }, options));
  assert.ok(!verifyTon(address, publicKey, text, {
    ...reply, domain: 'other.example'
  }, {...options, domain: 'other.example'}));

  stage = 'reject-transaction';
  await assert.rejects(connector.sendTransaction({
    validUntil: Math.floor(Date.now() / 1000) + 360,
    from, network: '-3', messages: [{address, amount: '1'}]
  }), UserRejectsError);
  stage = 'disconnect';
  await connector.disconnect();
  report({verified: true});
  await input.next(); // The wallet confirms it processed the disconnect.
}

run().then(() => process.exit(0), () => {
  report({failed: stage});
  process.exit(1);
});
