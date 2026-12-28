'use strict';
// Local testnet4 dApp only. No explorer or broadcast API. The outpoint
// is fictional and the payee is the same example as in the Flutter UI test.
const {secp256k1} = require('@noble/curves/secp256k1');
const {Address, OutScript, SigHash, TEST_NETWORK, Transaction, p2pkh, p2wpkh} =
  require('@scure/btc-signer');
const {base64} = require('@scure/base');

const payee = 'tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx';
const amount = 50000n;
function same(a, b) { return Buffer.from(a).equals(b); }

function psbtCase(account) {
  const owner = Address(TEST_NETWORK).decode(account);
  if (owner.type !== 'wpkh' || account === payee) throw Error('Expected testnet P2WPKH');
  const script = OutScript.encode(owner);
  const tx = new Transaction();
  tx.addInput({txid:'dd'.repeat(32), index:0, witnessUtxo:{amount, script}});
  tx.addOutputAddress(payee, 30000n, TEST_NETWORK);
  tx.addOutputAddress(account, 19800n, TEST_NETWORK);
  const params = {
    account,
    psbt:base64.encode(tx.toPSBT()),
    signInputs:[{address:account, index:0, sighashTypes:[SigHash.ALL]}],
    broadcast:false
  };
  function verify(reply) {
    if (!reply || typeof reply.psbt !== 'string' || Object.hasOwn(reply, 'txid')) return false;
    const signed = Transaction.fromPSBT(base64.decode(reply.psbt));
    if (!same(tx.unsignedTx, signed.unsignedTx)) return false;
    const input = signed.getInput(0);
    if (input.witnessUtxo?.amount !== amount || !same(input.witnessUtxo.script, script) ||
        input.partialSig?.length !== 1 || input.finalScriptWitness ||
        (input.sighashType !== undefined && input.sighashType !== SigHash.ALL)) return false;
    const [[key, sig]] = input.partialSig;
    if (sig.at(-1) !== SigHash.ALL || p2wpkh(key, TEST_NETWORK).address !== account) return false;
    // BIP-143 over our original transaction, independent of the wallet's decoder.
    const digest = tx.preimageWitnessV0(0, p2pkh(key).script, SigHash.ALL, amount);
    return secp256k1.verify(sig.subarray(0, -1), digest, key, {format:'der', lowS:true});
  }
  return {params, verify};
}

module.exports = psbtCase;
