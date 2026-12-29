'use strict';
// Supply only the scanning bridge. MetaMask pairs, creates each request,
// checks the response id and assembles the signed transaction itself.
const {createInterface} = require('node:readline');
const {QrKeyring} = require('@metamask/eth-qr-keyring');
const {recoverPersonalSignature, recoverTypedSignature, SignTypedDataVersion} =
  require('@metamask/eth-sig-util');
const {Common, Sepolia} = require('@ethereumjs/common');
const {createFeeMarket1559Tx} = require('@ethereumjs/tx');

const lines = createInterface({input:process.stdin, terminal:false});
const input = lines[Symbol.asyncIterator]();
async function receive() {
  const {done, value} = await input.next();
  if (done) throw Error();
  return JSON.parse(value);
}
function send(data) {
  process.stdout.write(JSON.stringify(data) + '\n');
}

async function run() {
  const keyring = new QrKeyring({bridge: {
    async requestScan({type, request}) {
      if (type !== 'sign' || request.payload.type !== 'eth-sign-request') throw Error();
      send(request.payload);
      const response = await receive();
      if (response.type !== 'eth-signature') throw Error();
      return response;
    }
  }});
  const {account, address} = await receive();
  keyring.pairDevice(account);
  const [owner] = await keyring.addAccounts(1);
  function verify(actual) {
    if (actual.toLowerCase() !== address.toLowerCase()) throw Error();
  }
  verify(owner);
  const data = '0x' + Buffer.from('Wallet QA • Sepolia '.repeat(30)).toString('hex');
  const personal = await keyring.signPersonalMessage(owner, data);
  verify(recoverPersonalSignature({data, signature: personal}));
  const typed = {
    types: {
      EIP712Domain: [{name:'name',type:'string'}, {name:'chainId',type:'uint256'}],
      Note: [{name:'contents',type:'string'}]
    },
    primaryType:'Note',
    domain:{name:'Wallet QA', chainId:11155111},
    message:{contents:'Offline QA'}
  };
  const signature = await keyring.signTypedData(owner, typed);
  verify(recoverTypedSignature({data:typed, signature, version:SignTypedDataVersion.V4}));

  const tx = createFeeMarket1559Tx({
    chainId:11155111n, nonce:0n, gasLimit:21000n,
    to:'0x' + '1'.repeat(40), value:0n, maxFeePerGas:0n, maxPriorityFeePerGas:0n,
  }, {common:new Common({chain:Sepolia})});
  const signed = await keyring.signTransaction(owner, tx);
  if (!signed.verifySignature() ||
      !Buffer.from(signed.getMessageToSign()).equals(Buffer.from(tx.getMessageToSign()))) throw Error();
  verify(signed.getSenderAddress().toString());
  send({verified:['personal_sign','eth_signTypedData_v4','EIP-1559']});
}
run().catch(() => {process.exitCode = 1;}).finally(() => lines.close());
