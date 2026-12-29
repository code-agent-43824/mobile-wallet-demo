'use strict';
const {createHash, createPublicKey, verify} = require('node:crypto');

// Verify the TON Connect text envelope independently of the Flutter wallet.
// Only the testnet W5 basechain accounts used by this test are accepted.
module.exports = function verifyTon(account, publicKey, message, reply,
    {domain = 'github.com', from = account} = {}) {
  const friendly = Buffer.from(account, 'base64url');
  if (friendly.length !== 36 || friendly[0] !== 0xd1 || friendly[1] !== 0 ||
      !/^[0-9a-f]{64}$/i.test(publicKey)) return false;
  const hash = friendly.subarray(2, 34);
  if (reply.address?.toLowerCase() !== '0:' + hash.toString('hex') ||
      reply.domain !== domain || !Number.isSafeInteger(reply.timestamp) ||
      reply.payload?.type !== 'text' || reply.payload.text !== message ||
      reply.payload.network !== '-3' || reply.payload.from !== from) return false;

  const sized = text => {
    const data = Buffer.from(text);
    const length = Buffer.alloc(4);
    length.writeUInt32BE(data.length);
    return Buffer.concat([length, data]);
  };
  const time = Buffer.alloc(8);
  time.writeBigUInt64BE(BigInt(reply.timestamp));
  const digest = createHash('sha256').update(Buffer.concat([
    Buffer.from([255, 255]), Buffer.from('ton-connect/sign-data/'),
    Buffer.alloc(4), hash, sized(reply.domain), time, Buffer.from('txt'), sized(message)
  ])).digest();
  const key = createPublicKey({
    format: 'jwk',
    key: {kty:'OKP', crv:'Ed25519', x:Buffer.from(publicKey, 'hex').toString('base64url')}
  });
  return verify(null, digest, key, Buffer.from(reply.signature, 'base64'));
};
