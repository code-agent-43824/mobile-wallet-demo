"""Run in the disposable pinned checkout. Do not copy fixture output into CI logs."""
import json, os, re, secrets, subprocess
from pathlib import Path
assert os.environ.get('GITHUB_ACTIONS') == 'true'
assert subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip() == '6c32869d496aa55aad775599ae394aab4fbe9dcf'
root = Path(__file__).resolve().parent
src = Path('testwallets-sepolia.md').read_text()
i = int(os.environ['WALLET']) - 1
assert i in (0,1)
data = dict(
    words=re.findall(r'^```\n([a-z]+(?: [a-z]+){11})\n```',src,re.M),
    eth=re.findall(r'0x[0-9a-fA-F]{40}',src),
    ton=re.findall(r'`(0Q[A-Za-z0-9_-]{46})`',src),
    legacy=re.findall(r'`([mn][1-9A-HJ-NP-Za-km-z]{25,34})`',src),
    btc=re.findall(r'`(tb1q[a-z0-9]{38})`',src))
assert all(len(v)==2 for v in data.values())
selected = {k:v[i] for k,v in data.items()}
selected.update(peerTon=data['ton'][1-i],peerBtc=data['btc'][1-i],peerEth=data['eth'][1-i],
                net=os.environ['NET'],pin=str(secrets.randbelow(900000)+100000))
assert selected['net'] in ('eth','ton','btc','pin','flows')
if selected['net']=='pin':
    selected['pin']=selected['pin']+'A' if i==0 else str(secrets.randbelow(9000000000000)+1000000000000)
# In this tag the first EVM choice is hard-coded. Change only the test build.
for file,a,b in [
    ('chain_data_controller.dart','initialNetwork = EvmNetwork.ethereumMainnet','initialNetwork = EvmNetwork.ethereumSepolia'),
    ('ton/ton_network_preference.dart','defaultNetwork = TonNetwork.mainnet','defaultNetwork = TonNetwork.testnet')]:
    p=Path('lib/src')/file
    s=p.read_text()
    assert s.count(a)==1
    p.write_text(s.replace(a,b))
# Reuse the tag's PSBT coordinator. A fictional outpoint cannot spend real coins.
fixture=Path('test/bitcoin_wallet_ui_test.dart').read_text().split('String _coordinatorPsbt(')[1].split('void main()')[0]
fixture='String _coordinatorPsbt('+fixture.replace('tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx',selected['peerBtc'])
target=Path('integration_test/testnet170_test.dart')
target.write_text((root/'case.dart.in').read_text()+'\n'+fixture+'\nconst q = <String,String>'+json.dumps(selected)+';\n')
