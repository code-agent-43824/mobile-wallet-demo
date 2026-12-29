'use strict';
const {Secp256k1, Signature, TypedData} = require('ox');

// No deployed token, no valid allowance. The deadline is deliberately past.
function buildPermit(owner, challenge) {
  const match = /^Wallet QA 170 ([0-9a-f]{24})$/.exec(challenge);
  if (!match) throw Error('Invalid challenge');
  return {
    types: {
      EIP712Domain: [
        {name:'name', type:'string'},
        {name:'chainId', type:'uint256'},
        {name:'verifyingContract', type:'address'}
      ],
      Permit: [
        {name:'owner', type:'address'},
        {name:'spender', type:'address'},
        {name:'value', type:'uint256'},
        {name:'nonce', type:'uint256'},
        {name:'deadline', type:'uint256'}
      ]
    },
    primaryType: 'Permit',
    domain: {
      name: 'Wallet QA',
      chainId: 11155111,
      verifyingContract: '0x' + '0'.repeat(40)
    },
    message: {
      owner: owner.toLowerCase(), spender: '0x' + '2'.repeat(40),
      value: '170', nonce: BigInt('0x' + match[1]).toString(), deadline: 1767225600
    }
  };
}

function verifyPermit(account, data, signature) {
  if (typeof signature !== 'string' || !/^0x[0-9a-f]{128}1[bc]$/i.test(signature)) return false;
  try {
    const payload = TypedData.getSignPayload(data);
    const signer = Secp256k1.recoverAddress({payload, signature: Signature.fromHex(signature)});
    return signer.toLowerCase() === account.toLowerCase();
  } catch {
    return false;
  }
}
module.exports = {buildPermit, verifyPermit};
