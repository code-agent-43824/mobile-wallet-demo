'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {Address, Secp256k1, Signature, TypedData} = require('ox');
const {buildPermit, verifyPermit} = require('./permit.cjs');

test('only a signature for the exact Sepolia fixture and signer is accepted', () => {
  const privateKey = Secp256k1.randomPrivateKey();
  const account = Address.fromPublicKey(Secp256k1.getPublicKey({privateKey}));
  const data = buildPermit(account, 'Wallet QA 170 ' + 'c'.repeat(24));
  assert.equal(data.domain.verifyingContract, '0x' + '0'.repeat(40));
  assert.equal(data.domain.chainId, 11155111);
  assert.equal(data.message.deadline, 1767225600);
  const payload = TypedData.getSignPayload(data);
  const signature = Signature.toHex(Secp256k1.sign({payload, privateKey}));
  assert.equal(verifyPermit(account, data, signature), true);
  const other = '0x' + '5'.repeat(40);
  for (const [section, changes] of Object.entries({
    domain: {chainId: 1, verifyingContract: other, name: 'Other'},
    message: {spender: other, owner: other, nonce: '0', value: '171', deadline: 0}
  })) {
    for (const [key, value] of Object.entries(changes)) {
      const altered = structuredClone(data);
      altered[section][key] = value;
      assert.equal(verifyPermit(account, altered, signature), false, key);
    }
  }
  assert.equal(verifyPermit(other, data, signature), false);
  assert.equal(verifyPermit(account, data, signature.slice(0,-2)), false);
  assert.equal(verifyPermit(account, data, undefined), false);
});
