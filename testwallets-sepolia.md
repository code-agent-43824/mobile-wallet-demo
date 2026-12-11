# Тестовые кошельки (Sepolia)

Тестовые EVM-кошельки для ручного тестирования приложения в сети **Sepolia**.
Не использовать для реальных средств!

## Кошелёк 1

- Адрес: `0x25d47340624e4d187a0d3963db8ad21713335026`
- Мнемоника:

```
present endorse hobby crew escape child need claw resource cloth hollow toe
```

## Кошелёк 2

- Адрес: `0xFcf9418751060B574FdaF082FBBEA06772808D6a`
- Мнемоника:

```
drill share usage priority wire clever army hard dentist client infant avoid
```

## TON Testnet (GRAM)

Адреса Wallet V5R1 из тех же фраз по мультичейн-схеме TON: сид BIP-39 → SLIP-10 Ed25519 `m/44'/607'/0'`
(сверено 2026-12-09, `docs/JOURNAL.md`).

| Тестовый кошелёк | Адрес TON Testnet |
| --- | --- |
| Первый | `0QCHFvex_61lZBvEPwYWCkFl2gU0n3BurUeHvBDsmhO9Maw8` |
| Второй | `0QCx67uwYzLond0sonNTiB57uhnEksRbrMYeCfBspdnMC-fD` |

## TON Mainnet (Wallet V5R1)

Адреса тех же ключей SLIP-10 Ed25519 `m/44'/607'/0'` с идентификатором TON Mainnet.

| Тестовый кошелёк | Адрес TON Mainnet |
| --- | --- |
| Первый | `UQBG8l7lglh3Z3Kv1UHkc5nYPSjs89ZuFRfmIxHtai1RNSPb` |
| Второй | `UQAKcuT5aYy64mP_3WJILJJji3ETYaJXSaKorS9kgyeYSiWQ` |

## Bitcoin testnet4

Первые адреса получения аккаунтов BIP-44 (P2PKH) и BIP-84 (P2WPKH) тех же фраз, тип монеты 1 — тестовые
сети. Адреса сверены с embit; поиск средств по фразе находит оба аккаунта (проверено вживую 2026-12-09).

| Тестовый кошелёк | BIP-44 `m/44'/1'/0'/0/0` | BIP-84 `m/84'/1'/0'/0/0` |
| --- | --- | --- |
| Кошелёк 1 | `miTJ3UJgcNyTAPHvNjseHieDJxnK53e8An` | `tb1qpq6f2cns7dfwn6czya7qdtjz5c05jl02fyzlpz` |
| Кошелёк 2 | `mg4zDi1wyDZhkpkHXuqFEFm1KF6sAv5GMU` | `tb1qg3gxl29g2jnvy5kkh92wqr3rukhrpnlqtdvkp2` |

На 2026-12-09: у Кошелька 1 на BIP-44 — 178 321 sat (перевод `6083ef0c…7f8d`), на BIP-84 — 307 928 sat;
у Кошелька 2 на BIP-44 — 54 094 sat (`999c646d…ea58`), BIP-84 использован и пуст. Переводы 2026-12-09
забрали всё с адресов P2WPKH ключа Ethereum (`m/44'/60'/0'/0/0`: `tb1qyzydv…30u3u6`, `tb1qxxhs9…da6f7`),
которые Bitcoin больше не использует (решения — `docs/JOURNAL.md` 2026-12-09).

## Bitcoin Mainnet

Первые адреса получения обоих аккаунтов из тех же фраз. Тип монеты для Bitcoin Mainnet — 0.

| Тестовый кошелёк | BIP-44 `m/44'/0'/0'/0/0` | BIP-84 `m/84'/0'/0'/0/0` |
| --- | --- | --- |
| Кошелёк 1 | `1Rib3cw1c9cV2QBaYvzLKXM2BHF7T863D` | `bc1qfldjzy4qdftzrj8me2wrrmepy6ulr0jltgsg09` |
| Кошелёк 2 | `1EPvi6n51wa1rmRf47D57y3hYVih2hUMDn` | `bc1qftd4fkrdkyzl8qf9xk563l82zxwduv085j6mzs` |
