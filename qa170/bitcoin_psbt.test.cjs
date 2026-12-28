'use strict';
// Exercise the verifier without a relay or any wallet file.
const assert = require('node:assert/strict');
const {test} = require('node:test');
const {secp256k1} = require('@noble/curves/secp256k1');
const {base64} = require('@scure/base');
const {Transaction, p2wpkh, TEST_NETWORK} = require('@scure/btc-signer');
const psbtCase = require('./bitcoin_psbt.cjs');

const key = secp256k1.utils.randomPrivateKey();
const owner = p2wpkh(secp256k1.getPublicKey(key), TEST_NETWORK);
const {params, verify} = psbtCase(owner.address);
function signed(change) {
  const tx = Transaction.fromPSBT(base64.decode(params.psbt));
  change?.(tx);
  tx.sign(key);
  return {psbt:base64.encode(tx.toPSBT())};
}

test('accepts a signed testnet PSBT only, with no transaction ID', () => {
  const reply = signed();
  assert.equal(params.broadcast, false);
  assert.equal(verify(reply), true);
  assert.equal(verify({psbt:params.psbt}), false);
  assert.equal(verify({...reply, txid:'unexpected'}), false);
});

test('rejects a valid signature over different outputs or input amount', () => {
  assert.equal(verify(signed(tx => tx.updateOutput(0, {amount:30001n}))), false);
  assert.equal(verify(signed(tx => tx.updateInput(0, {
    witnessUtxo:{amount:50001n, script:owner.script}
  }))), false);
});

test('rejects a damaged signature and a different sighash flag', () => {
  const bytes = Buffer.from(base64.decode(signed().psbt));
  const signature = Transaction.fromPSBT(bytes).getInput(0).partialSig[0][1];
  const start = bytes.indexOf(signature);
  assert.ok(start >= 0);
  for (const offset of [signature.length - 2, signature.length - 1]) {
    const changed = Buffer.from(bytes);
    changed[start + offset] ^= 1;
    assert.equal(verify({psbt:base64.encode(changed)}), false);
  }
});
