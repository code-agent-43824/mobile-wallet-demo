"""Run in the disposable pinned checkout. Do not copy fixture output into CI logs."""
import json, os, re, secrets, shutil, subprocess
from pathlib import Path
assert os.environ.get('GITHUB_ACTIONS') == 'true'
assert subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip() == '8e224c90301e95a4d8242ce61689678ad039b017'
root = Path(__file__).resolve().parent
target=Path('integration_test/testnet171_test.dart')
os.umask(0o077)
shutil.copyfile(root.parent/'qa_upgrade'/'verified_paste.dart',target.with_name('verified_paste.dart'))
shutil.copyfile(root/'transfer_checks.dart',target.with_name('transfer_checks.dart'))
if os.environ['NET'] == 'w5':
    # The release's BIP-39 + native TON fixture has two independently checked public keys.
    target.write_text((root/'w5.dart.in').read_text())
    raise SystemExit(0)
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
if selected['net'] == 'pin':
    # Exercise both inclusive boundaries and preserve a leading zero.
    selected['pin'] = '0' + ''.join(secrets.choice('0123456789') for _ in range(3 if i == 0 else 11))
# Reuse the tag's PSBT coordinator. A fictional outpoint cannot spend real coins.
fixture=Path('test/bitcoin_wallet_ui_test.dart').read_text().split('String _coordinatorPsbt(')[1].split('void main()')[0]
fixture='String _coordinatorPsbt('+fixture.replace('tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx',selected['peerBtc'])
assert selected['peerBtc'] in fixture
target.write_text((root/'case.dart.in').read_text()+'\n'+fixture+'\nconst q = <String,String>'+json.dumps(selected)+';\n')
