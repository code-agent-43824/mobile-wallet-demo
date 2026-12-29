// Ephemeral dApp. No broadcasts or token approvals.
'use strict';
const http = require('node:http');
const {randomBytes} = require('node:crypto');
const {SignClient} = require('@walletconnect/sign-client');
const verifyTon = require('./verify_ton.cjs');
const {verifyEth, verifyBtc} = require('./verify_message.cjs');
const {WC_PROJECT_ID:projectId} = require(process.cwd()+'/dart_defines.json');
const table = {
  permit:['eip155:11155111','eth_signTypedData_v4'],
  eth:['eip155:11155111','personal_sign'],
  ton:['ton:-3','ton_signData'],
  btc:['bip122:00000000da84f2bafbbc53dee25a72ae','signMessage']
};
const dual = process.env.NET === 'w5';
const net = dual ? 'ton' : process.env.NET;
const index = dual || (net==='btc' && process.env.LOCAL_BTC_PSBT==='1')
  ? Number(process.argv[2] ?? 0) : 0;
if (index!==0 && index!==1) throw Error('Expected peer index 0 or 1');
const name = dual ? 'W5 QA ' + index : 'QA170';
const [chainId, method] = table[net];
const ns=chainId.split(':')[0];
// Only the explicit local Bitcoin run requests a synthetic, sign-only PSBT.
const withPsbt=net==='btc' && process.env.LOCAL_BTC_PSBT==='1';
let state='idle', account='', uri='', publicKey='';
const message='Wallet QA 170 '+randomBytes(12).toString('hex');
async function start(){
  state='init';
  const client=await SignClient.init({projectId,logger:'error',metadata:{
    name,description:'Wallet testnet sign-only check',
    url:'https://github.com/code-agent-43824/mobile-wallet-demo',icons:[]
  }});
  const requiredNamespaces={[ns]:{chains:[chainId],methods:withPsbt?[method,'signPsbt']:[method],events:net==='btc'?['bip122_addressesChanged']:[]}};
  const pair=await client.connect({requiredNamespaces});
  if (!pair.uri) throw Error();
  uri=pair.uri; state='pair';
  const session=await pair.approval();
  const accounts=session.namespaces[ns].accounts;
  if (accounts.length!==1 || !accounts[0].startsWith(chainId+':')) throw Error();
  account=accounts[0].slice(chainId.length+1);
  if(net==='ton') publicKey=session.sessionProperties?.ton_getPublicKey;
  state='request';
  const permit=net==='permit'?require('./permit.cjs').buildPermit(account,message):null;
  const params=permit?[account,JSON.stringify(permit)]:net==='eth'?['0x'+Buffer.from(message).toString('hex'),account]:
    net==='ton'?{type:'text',text:message,network:'-3',from:account}:{account,message};
  try {
    const response=await client.request({topic:session.topic,chainId,request:{method,params}});
    const valid=permit?require('./permit.cjs').verifyPermit(account,permit,response):
      net==='eth'?verifyEth(account,message,response):
      net==='ton'?verifyTon(account,publicKey,message,response):
      verifyBtc(account,message,response);
    if (!valid) throw Error();
    if (withPsbt) {
      const fixture=require('./bitcoin_psbt.cjs')(account);
      state='psbt';
      const signed=await client.request({
        topic:session.topic,chainId,request:{method:'signPsbt',params:fixture.params}
      });
      if (!fixture.verify(signed)) throw Error('Invalid PSBT reply');
    }
    state='reply';
  } catch (error) {
    state='failed';
    throw error;
  } finally {
    await client.disconnect({topic:session.topic,reason:{code:6000,message:'Test finished'}});
  }
  state='done';
}
http.createServer((req,res)=>{
  if(req.url!=='/check'||req.method!=='GET'){res.writeHead(404);res.end();return}
  if(state==='idle') start().catch(()=>{state='failed'});
  res.setHeader('Cache-Control','no-store');
  res.end(JSON.stringify({state,uri:state==='pair'?uri:'',account,message,publicKey}));
}).listen(18374 + index,'127.0.0.1');
