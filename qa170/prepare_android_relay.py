"""Generate a private integration target only in a disposable copy of Wallet Demo."""
import json
import os
import re
from pathlib import Path

os.umask(0o077)
root = Path(__file__).resolve().parent
if Path.cwd().resolve() == root.parent:
    raise SystemExit("Run in a separate disposable checkout")
source = Path('testwallets-sepolia.md').read_text()
phrases = re.findall(r'^```\n([a-z]+(?: [a-z]+){11})\n```', source, re.M)
addresses = re.findall(r'`(tb1q[a-z0-9]{38})`', source)
if len(phrases) != 2 or len(addresses) != 2 or len(set(addresses)) != 2:
    raise SystemExit("Expected two repository test wallets")
target = Path('integration_test/android_btc_test.dart')
with target.open('x') as out:
    out.write((root / 'android_btc.dart.in').read_text())
    out.write('\nconst wallets = [\n')
    for words, address in zip(phrases, addresses):
        out.write(f'  (words: {json.dumps(words)}, address: {json.dumps(address)}),\n')
    out.write('];\n')
