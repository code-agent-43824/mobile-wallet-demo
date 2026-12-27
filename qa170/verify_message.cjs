'use strict';
const {createHash} = require('node:crypto');
const {secp256k1} = require('@noble/curves/secp256k1');
const {keccak_256} = require('@noble/hashes/sha3');
const {bech32} = require('@scure/base');

function recover(digest, compact, id, compressed) {
  return secp256k1.Signature.fromCompact(compact).addRecoveryBit(id)
    .recoverPublicKey(digest).toRawBytes(compressed);
}

// personal_sign over the exact UTF-8 bytes sent by this dApp (EIP-191).
exports.verifyEth = function(account, message, reply) {
  if (!/^0x[0-9a-f]{130}$/i.test(reply)) return false;
  const signature = Buffer.from(reply.slice(2), 'hex');
  const v = signature[64];
  if (v !== 27 && v !== 28) return false;
  const body = Buffer.from(message);
  const prefix = Buffer.from('\x19Ethereum Signed Message:\n' + body.length);
  const digest = keccak_256(Buffer.concat([prefix, body]));
  const key = recover(digest, signature.subarray(0, 64), v - 27, false);
  const address = Buffer.from(keccak_256(key.subarray(1))).subarray(-20);
  return account.toLowerCase() === '0x' + address.toString('hex');
};

// The QA client requests only short messages under a testnet P2WPKH key.
exports.verifyBtc = function(account, message, reply) {
  if (reply.address !== account || !/^(27|28|29|2a)[0-9a-f]{128}$/i.test(reply.signature)) return false;
  const body = Buffer.from(message);
  if (body.length >= 253) return false;
  const signature = Buffer.from(reply.signature, 'hex');
  const sha256 = bytes => createHash('sha256').update(bytes).digest();
  const digest = sha256(sha256(Buffer.concat([
    Buffer.from('\x18Bitcoin Signed Message:\n'), Buffer.from([body.length]), body
  ])));
  const key = recover(digest, signature.subarray(1), signature[0] - 39, true);
  const hash = createHash('ripemd160').update(sha256(key)).digest();
  return account === bech32.encode('tb', [0, ...bech32.toWords(hash)]);
};
