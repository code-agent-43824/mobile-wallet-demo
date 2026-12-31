# Physical-device and live-service test matrix

Automated tests cover deterministic logic with fakes. This checklist is the release evidence for boundaries that
CI cannot reproduce: platform secure storage, biometrics, public RPCs, Reown relay, camera optics, and NFC.
Record the app version, date, OS/device, result, and evidence or issue for every executed row. Never place PINs,
mnemonics, WalletConnect credentials, or private transaction data here.

Result values: `PASS`, `FAIL`, `PARTIAL`, `RETEST`, `BLOCKED`, or `NOT RUN`.

## Current evidence

| Area | Platform | Version / date | Result | Evidence / remaining gap |
| --- | --- | --- | --- | --- |
| Проверка карты до входа | Android ARM64, тестовые карты | после v1.71.1 | NOT RUN | Сверить флаги PIN и доступный счётчик. Проверить подмену, снятие и повторное прикладывание во время подтверждения. При блокировке нет входа. При требовании смены PIN нет автоматического входа. На последней попытке биометрия, «Назад» и «Отмена» не расходуют попытку. С верным PIN подтвердить вход вручную. |
| Прерванное сохранение профиля | Android ARM64, тестовая карта | после v1.71.1 | NOT RUN | После проверки карты прервать приложение до записи профиля. При перезапуске сверить адреса BTC, ETH и TON, отсутствие дубликатов и повторных команд записи на карту. При обрыве связи до завершения проверки подключить готовую карту заново. |
| Прерванная подпись ETH и BTC | Android ARM64, тестовый Рутокен | после v1.71.1 | NOT RUN | На отдельной тестовой карте прервать связь после создания дочернего ключа. Перезапустить приложение. Другая карта с тем же кошельком не должна запускать удаление. После входа на исходной карте сверить мастер, публичные ключи и число объектов. Повторить обрыв во время удаления. Проверить доступную ёмкость, если её показывает SDK, и новую подпись тестового сообщения без перевода средств. |
| Повторное подключение готовой карты | Android ARM64, Рутокен | после v1.71.1 | NOT RUN | На чистом телефоне сверить адрес ETH, публичный экспорт для MetaMask, первые адреса и сдачу BIP-84 и BIP-44 в обеих сетях, ключ и адреса TON. Проверить время удержания карты и отказ чтения при обрыве связи. |
| Две карты одного кошелька с разными PIN | Android ARM64, Рутокен | после v1.71.1 | NOT RUN | Проверить серийный номер до входа. На тестовых картах убедиться, что предъявление другой карты для сохранённого PIN не уменьшает счётчик попыток. Выбрать вторую карту, повторить после перезапуска, сверить отдельные решения о биометрии и подпись TON с разными CKA_ID. |
| Комплект BTC и ETH без фразы | Android ARM64, Рутокен v2 | после v1.71.1 | BLOCKED | Нужна реализация обмена. Проверить [порядок прикладываний](rutoken-v2-questions.md) для двух и трёх разных карт, отказ при подмене и завершение на каждой карте. На чистом телефоне с каждой картой по отдельности сверить счета и адреса BTC и ETH и подписи без перевода средств. Комплект не требует ключа TON и не обещает его резервную копию. |
| Обрыв и отмена создания комплекта | Android ARM64, тестовые карты v2 | после v1.71.1 | BLOCKED | Прервать после приёма мастера, после завершения на одной резервной карте и до ответа первой карты. Перезапустить приложение. Проверить отсутствие дубликатов и ложного подтверждения готовности. При отмене проверить сохранность ключей и исключить повторную инициализацию занятой карты. |
| Восстановление PIN через комплект | Android ARM64, тестовые карты v2 | после v1.71.1 | BLOCKED | Для каждой карты проверить восстановление через одну другую, в том числе между двумя резервными. Проверить штатную смену прикладываемых карт, обрыв, неверную карту и отдельный остаток попыток. Сверить адреса, подписи и статус. Сохранённый PIN сбрасывается только у целевой карты. Проверить сценарий на новом телефоне. |
| Локальная матрица двух кошельков | AOSP API 34 x86_64, profile, Sepolia, testnet4, TON Testnet | v1.71.0 с новыми проверками / 2026-12-29–30 | PASS | 11 из 11 с повторами. Шесть предпросмотров, копирование адресов, оба PIN с холодным стартом. Для обеих фраз пройдены экспорт ETH и BTC, подпись EIP-1559, PSBT и W5 через AirGap. В WalletConnect v2 клиенты проверили подписи сообщений и отключение. Два W5 получили ответы в обратном порядке. Без отправки переводов. [Проверка журналов и ограничения](JOURNAL.md#сверка-локальной-матрицы-android). |
| Формы первого кошелька, локальный повтор | AOSP API 34 x86_64, profile, тестовые сети | v1.71.0 с новыми проверками / 2026-12-30 | PASS | Сначала `ETH_FORM_SEND_DISABLED`. После синхронизации времени пройдены получение, буфер, ошибки адреса и суммы и предпросмотр ETH, BTC и TON, отмена на PIN, блокировка и вход. Нет `INCOMPLETE`. Особенности сборки в [журнале](JOURNAL.md#повтор-первого-сценария-после-синхронизации-часов). |
| Первый PIN, локальный повтор | AOSP API 34 x86_64, profile, хранилище Android | v1.71.0 / 2026-12-29 | PASS | Отклонены неверная длина, буква и несовпадение. После принудительной остановки процесса подтверждены блокировка, сохранённый выбор сетей, вход и адрес. Число итераций сокращено только в тестовой сборке. |
| Новые пакеты Flutter в отдельной копии | Flutter 3.50.4, Linux x64, Android x86_64 | после v1.71.0 / 2026-12-29 | PARTIAL | Анализ, 579 тестов и сборка profile прошли. В тесте со старыми импортами потеряны обе локализации и тёмная тема. Подключение делегатов и темы из SDK проверено на ru и en. Проверка экрана на устройстве не проводилась. |
| Правила проверки форм ETH, BTC и TON | Flutter 3.50.4 на Linux x64 | после v1.71.0 / 2026-12-30 | PASS | Шесть тестов правил. Проверены ошибки другой сети, комиссия ERC-20, отказы транспорта, подмены значений всех трёх предпросмотров и ставки BTC. |
| Предпросмотр ETH, BTC и TON | Flutter 3.50.4 на Linux x64, локальные данные | после v1.71.0 / 2026-12-29 | PASS | Три экрана и два теста правил проверки. Неверный получатель, сумма, единица, комиссия, итог или пропущенное значение дают ошибку. Доступность внешних RPC здесь не проверялась. |
| EIP-712 Permit по WalletConnect v2 | Flutter на Linux x64, Sepolia, публичный relay | v1.71.0 / 2026-12-29 | PASS | Два запроса от отдельных клиентов на двух кошельках. Получены две подписи от нужных аккаунтов и штатное отключение. Клиент проверил EIP-712 через ox. Тестовый домен, истёкший срок, нулевой контракт, хранилище в памяти, имитация RPC. |
| Bitcoin AirGap в окне Sparrow | Sparrow 2.5.7, Linux x64, отдельный профиль testnet4 Offline | после v1.71.0 / 2026-12-29 | PASS | По два дескриптора BIP-84 и BIP-44 для двух фраз. Сверены четыре адреса по QR, четыре файла v0 после открытия v2, четыре ответа с подписями и четыре итоговых txid. С модулями проверены все восемь сочетаний. Камера и отправка в сеть не использовались. [Повтор](../qa170/README.md#повтор-в-графическом-интерфейсе-sparrow). |
| Bitcoin AirGap и Sparrow | Linux x64, модули официального Sparrow 2.5.7, testnet4 | v1.71.0 / 2026-12-29 | PASS | По два аккаунта BIP-44 и BIP-84 для двух фраз. Проверены импорт дескрипторов, ключи из UR, получение и сдача, PSBT от Sparrow, ответ и итоговый txid. Запуск без графического интерфейса и без отправки. |
| Интерфейс MetaMask | MetaMask 13.61.1 в Chrome for Testing 151, Linux x64 | v1.71.0 / 2026-12-30 | PASS | Два публичных экспорта, два `personal_sign` и два EIP-712. Локальный сайт сверил оба адреса по всем четырём подписям. При чтении QR потребовались повтор и изменение положения кода. Виртуальная камера, без публичного RPC и без транзакций. [Повтор](../qa170/README.md#повтор-в-расширении-metamask). |
| Ethereum AirGap и MetaMask QR Keyring | Linux x64, Flutter, Node.js 24, @metamask/eth-qr-keyring 4.0.1 | v1.71.0 / 2026-12-29 | PASS | По два запроса каждого вида. Пройдены импорт аккаунта, длинный personal_sign, EIP-712 и EIP-1559 через PNG в обратном порядке. Клиент проверил ответы. Без браузерного интерфейса, камеры и отправки. |
| TON Connect, запросы dApp | Linux x64, @tonconnect/sdk 5.1.2, W5 testnet | v1.71.0 / 2026-12-29 | PASS | Два программных кошелька. Локальный HTTP-мост с SSE и шифрованием. Отказ signData, повторная доставка старого запроса, новый запрос, проверка подписи, отказ sendTransaction, отключение. Без RPC и подписи перевода. |
| Ввод ETH и TON в Android profile | AOSP API 34 x86_64 без KVM, Flutter 3.50.4 | v1.71.0 / 2026-12-29 | PASS | После возврата системного фокуса на том же APK прошли обычное и скрытое поля, замена текста и ссылки, сверка и очистка буфера. В эмуляторе использованы контрольные строки. Экраны Tonkeeper и переподключения Ethereum проверены отдельно в тестах Flutter. |
| Bitcoin WalletConnect v2, signMessage и signPsbt | AOSP API 34 x86_64 без KVM, Flutter profile, testnet4, публичный relay | v1.71.0 / 2026-12-29 | PASS | По две подписи у каждого из двух кошельков. Клиенты подтвердили BIP-137 и PSBT с BIP-143. До подписи сверены сессия, адреса, вход, обе суммы и комиссия. Получены два `LOCAL_BTC_DONE`, `LOCAL_BTC_BOTH_DONE` и `All tests passed`. Хранилище в памяти, вымышленный вход, имитация обозревателя, без отправки. |
| Bitcoin AirGap и WalletConnect v2 подряд | AOSP API 34 x86_64 без KVM, Flutter profile, testnet4 | v1.71.0 / 2026-12-28 | PASS | Два кошелька в одной интеграционной сборке исходников тега. После подписания PSBT и показа QR для каждого через буфер Android вставлена ссылка отдельного клиента. Сверены сеть, аккаунт и текст. Два клиента проверили BIP-137 через публичный relay и отключились. Сессий, запросов и отправок не осталось. Два `PASS_ANDROID_CASE`, `PASS_DONE` и `All tests passed`. Хранилище в памяти, тестовые параметры PIN, имитация обозревателя Bitcoin и сканера. |
| Bitcoin AirGap и системный буфер | AOSP API 34 x86_64, Flutter profile, локальный эмулятор без KVM | v1.71.0 / 2026-12-28 | PASS | Оба кошелька прошли контроль буфера и копирование адреса, закрытие панели координатора, фокус, вставку PSBT, сверку сумм, обоих адресов и комиссии. Две подписи, два экрана ответа QR, два `PASS_OFFLINE_CASE`, `PASS_DONE` и `All tests passed`. Хранилище в памяти, тестовые параметры PIN, имитация обозревателя и сканера. Рассылки нет. |
| WalletConnect v2, BIP-137, PSBT и закрытие сессии | Flutter на Linux x64, testnet4, Reown WalletKit и отдельный Node.js-клиент | v1.71.0 / 2026-12-28 | PASS | [Локальная команда](../qa170/README.md) прошла для двух адресов BIP-84. Через публичный relay проверены подписи сообщения и вымышленного PSBT в одной сессии. До подписи сверены получатель, сдача и комиссия. В Node.js проверены исходная транзакция и подпись входа. Отправки не было. После отключения нет активных сессий и ожидающих запросов. Использованы тестовые плагины, имитация обозревателя Bitcoin и хранилище в памяти. |
| Обновление Android и WalletConnect после второго обрыва связи | Эмулятор Android API 34 x86_64, Sepolia | v1.70.0 → `7d27334` / 2026-12-27 | PASS | [Оба варианта старого PIN](https://github.com/code-agent-43824/mobile-wallet-demo/actions/runs/52075437588) прошли установку поверх тестовой сборки, смену PIN, проверку новой ссылки и ответа на сообщение. Первый эмулятор отдельно проверил чистый запуск release APK. У опубликованных версий разные подписи. |
| Получение адреса, формы, блокировка, подписи ETH и TON | Эмулятор Android API 34 x86_64, Sepolia, Bitcoin testnet4 и TON Testnet | v1.71.0 / 2026-12-27 | PASS | [Оба кошелька](https://github.com/code-agent-43824/mobile-wallet-demo/actions/runs/52075888742) прошли сверку адресов из буфера во всех трёх сетях, предпросмотр без отправки, холодный запуск с PIN и проверку каждой подписи ETH и TON внешним клиентом. Сценарии исполнялись в интеграционной сборке кода тега. |
| AirGap PSBT и подпись сообщения через WalletConnect для BTC | Эмулятор Android API 34 x86_64, Bitcoin testnet4 | v1.71.0 / 2026-12-27 | RETEST | [Второй кошелёк в №10](https://github.com/code-agent-43824/mobile-wallet-demo/actions/runs/52072540901/job/161010430454) прошёл AirGap, BIP-137 и отключение dApp. В [№11](https://github.com/code-agent-43824/mobile-wallet-demo/actions/runs/52075888742) оба задания остановились на вставке PSBT, до подключения WalletConnect. |
| Блокировка PIN после перезапуска | Симулятор iPhone 18 Pro Max, iOS 27.2, Xcode 27.1 | `750b55b` / 2026-12-27 | PASS | [Симулятор №7](https://github.com/code-agent-43824/mobile-wallet-demo/actions/runs/52045087452). После создания включили PIN. Следующий процесс показал блокировку, отказал при неверном PIN и открыл тот же адрес при верном. На вкладку настроек переходили через обработчик UIKit. Физический телефон и iPhone Duo в этом прогоне не проверялись. |
| Два W5 одной фразы, WalletConnect v2 | Android API 34 x86_64, эмулятор, TON Testnet | v1.71.0 / 2026-12-27 | PASS | [Два клиента](https://github.com/code-agent-43824/mobile-wallet-demo/actions/runs/52043478962/job/160917458959) по одному в каждой сессии проверили Ed25519 под разными текстами. Обе строки одновременно появились в «Связях», подтверждены в обратном порядке. Сеть не изменилась. Проверен код тега в интеграционной сборке. |
| Повторное подключение WalletConnect и смена старого PIN | Эмулятор Android, Sepolia | v1.70.0 → код v1.71.0 / 2026-12-27 | PASS | [Два варианта PIN](https://github.com/code-agent-43824/mobile-wallet-demo/actions/runs/52035930541). После обрыва связи проверены замена ссылки через буфер, подключение нового клиента и подпись сообщения. Использован общий отладочный ключ только для сборок прогона. |
| Живой перевод Jetton программными Wallet V5R1 | Flutter, Linux x64, TON Testnet | `cfd06f8` / 2026-11-30 | PASS | Выпущен WQAT с 6 знаками. Кошельки подписали переводы с PIN, первый перевод развернул Jetton-кошелёк получателя. Приложение подтвердило 1,250001 WQAT туда и 0,250001 обратно. Итоговые балансы 8 и 1 WQAT, история и точность совпали в TonAPI и резервном TON Center v3. [Контракт WQAT](https://testnet.tonscan.org/address/kQBP4hbqsA5IPi2olzXSvzej5TWkUeEnUCM0XcsMcwKJm7Vn) · [Перевод туда](https://testnet.tonviewer.com/transaction/6aaba84f7018a7b55fd8f09f1a110b5c48b0adc4d44964025c58a2f0b79832d0) · [Перевод обратно](https://testnet.tonviewer.com/transaction/8ea790b24a48fbe9b2efe0edc7a695ccab28313f86b4457979f5bc471140c97e) |
| Чтение двух адресов TON Testnet и оценка комиссии GRAM | TON Center и TonAPI, Linux x64 | `3a019fe` / 2026-11-30 | PASS | На обоих адресах из `testwallets-sepolia.md` прочитаны баланс и история GRAM. Списки Jetton и их переводов пусты. Комиссия неподписанного перевода 0,01 GRAM с первого адреса на второй составила 0,000514875 GRAM. |
| Программный кошелёк TON, переводы GRAM и Jetton | Flutter и TON Sandbox, Linux x64 | `3a019fe` / 2026-11-30 | PASS | Свежая TON-мнемоника зашифрована в тестовом хранилище. Повторно открытый PhoneTonVault сохранил адрес и подписал переводы с PIN. В локальной TVM подтверждены 0,01 GRAM на первый адрес и 1,250001 Jetton на второй, проверены развёртывание кошелька Jetton и балансы. |
| Живой перевод Jetton | Android/iOS с программным хранилищем и Android arm64 с Рутокеном | 2026-11-30 | NOT RUN | Повторить перевод и проверить баланс после перезапуска приложения на устройстве. |
| TON Wallet V5R1 restore, QR and GRAM transfer | Android / iOS phone vault | 2026-11-27 | NOT RUN | Widget test covers the flow with a fake endpoint. Verify a real Testnet transfer and restore after restart. |
| TON Ed25519 generate, restore, sign, cancel and NFC loss | Android arm64 / Rutoken | 2026-11-27 | NOT RUN | Record card model, firmware, app build and GRAM Testnet confirmation. Compare the restored address and verify rejected signatures on the wrong card. |
| WalletConnect pair/disconnect + `personal_sign` | mobile owner device | v1.29 / 2026-06-16 | PASS | Owner dogfood recorded in worklog; exact device/OS not recorded. |
| WalletConnect transaction + per-op auth | iOS Simulator | v1.33 / 2026-06-16 | PASS | Approval/sign flow passed; simulator is not secure-storage hardware evidence. |
| WalletConnect Sepolia broadcast + cold-start vault persistence | Android owner device | v1.36 / 2026-07-21 | PASS | Owner dogfood recorded in worklog; capture device/OS on next repetition. |
| MetaMask EIP-4527 account import/signature return/Sepolia broadcast | Android owner device | v1.38 / 2026-07-22 | PASS | Broadcast appeared successful; transaction hash was not recorded. |
| Dense MetaMask QR live camera after scanner hardening | Nothing Phone 3a / Android 16 | v1.51.0+62 / 2026-08-17 | PASS | Live-camera decode of MetaMask's on-screen request QR succeeded during the EIP-4527 signing run; file/screenshot decode had already passed. |
| Rutoken custody/NFC discovery | Android owner device | v1.43 / 2026-07-22 | PASS | The same phone/card that timed out in v1.41–v1.42 is detected after moving the complete bridge bootstrap to `Application.onCreate`. An empty card then correctly reached the zero-master check. |
| Rutoken public-address/raw-signature probe | Android owner device | v1.46 / 2026-07-23 | PASS | Owner confirms the complete diagnostic succeeds: discovery, PIN/login, public address derivation, raw 64-byte `CKM_ECDSA`, and session teardown. Earlier v1.43–v1.45 failures drove the reference-alignment fixes. |
| Rutoken recoverable create/import provisioning | Android owner device | v1.47 / 2026-07-23 | PASS | Owner confirms existing-seed import returns the expected address and new recoverable creation returns its shown seed phrase/address. No secret test material is recorded here. |
| Rutoken ready-card adoption + biometric Sepolia send | Android owner device | v1.49 / 2026-07-25 | PASS | Owner confirms ready-card adoption, biometric PIN opt-in/release, and one Sepolia send. The subsequently available second-card rejection passed on v1.51 (separate row below). |
| Rutoken × WalletConnect `personal_sign` + EIP-712 + transaction | Nothing Phone 3a / Android 16 | v1.51.0+62 / 2026-08-17 | PASS | `personal_sign` and the transaction ran on `react-app.walletconnect.com`; EIP-712 required a dApp that actually requests typed data (Reown AppKit Lab) because the classic test dApp advertises only `eth_sendTransaction`/`personal_sign`. Sepolia broadcast independently verified on-chain: `0xe22d7a8491bd0d08eb2b7d257b5d1f5400e4e3e99d41f02a31202d56418847e5` — status `0x1`, block 11507550, `type 0x2`, `yParity 0x0`, low-s, `from` = the registered card address. Session disconnect also passed. |
| Rutoken × EIP-4527 AirGap + dense live-camera QR | Nothing Phone 3a / Android 16 | v1.51.0+62 / 2026-08-17 | PASS | MetaMask imported the exported `crypto-hdkey` account and derived exactly the registered card address; the sign request was scanned with the **live camera** (closing the v1.39 dense-QR gap), signed on the card, and MetaMask broadcast the returned signature. Verified on-chain: `0x9ff1e06b73143f83f2a8d68a8e1f4f9999a94e0b2716c7d0227005fbcaaf5a6e` — status `0x1`, block 11507643, `type 0x2`, `yParity 0x0`, low-s, 0.1 ETH, `from` = the registered card address, nonce sequential after the WalletConnect send. |
| Rutoken negative paths: cancel / timeout / NFC loss | Nothing Phone 3a / Android 16 | v1.51.0+62 / 2026-08-17 | PARTIAL | Cancel shows «Ожидание Рутокена отменено.» and timeout shows the 30-second message as specified. Removing the card mid-operation surfaces the generic «Ошибка нативного модуля Рутокена.» instead of the specified «Связь с Рутокеном потеряна. Поднесите карту заново.», so the native layer does not classify that case as `rutoken_nfc_lost`. Teardown is correct: the next operation succeeds. **Fix shipped in v1.55.0+66, not yet re-run:** classification no longer pattern-matches the vendor diagnostic — a failed operation asks the slot-event listener whether the card is still present. RETEST this row on hardware. |
| Rutoken different-card rejection | Nothing Phone 3a / Android 16 | v1.51.0+62 / 2026-08-17 | PASS | A second physical card is now available. Presenting the non-registered card (using that card's own PIN, because PIN login precedes the address check) is rejected with «Поднесён другой Рутокен: адрес карты не совпадает с активным кошельком.»; the registered card still works afterwards. Closes the check deferred since v1.49. |
| Rutoken invalid PIN | Nothing Phone 3a / Android 16 | v1.51.0+62 / 2026-08-17 | PASS | A single deliberate wrong PIN returns «Неверный PIN Рутокена.»; a subsequent correct authorization succeeds and resets the retry counter. Only one attempt was made, to avoid blocking the card. |
| Bitcoin testnet4 live PSBT from an external coordinator (app code, software key) | Flutter, Linux x64, testnet4 | `d6dd986` / 2026-12-08 | PASS | embit, knowing only the two addresses, built an unsigned PSBT (witness and non-witness UTXO) spending Кошелёк 1's `f4ab5c15…9ba8:0`: 20 000 sat to Кошелёк 2, change 193 915 sat back, fee 250 sat. The app's `BitcoinPsbt.read` showed exactly those outputs, signed with the phone signer, finalized; embit finalized the app-signed PSBT to the same raw transaction; the app's explorer client broadcast it: txid `f269e969…e9bd` matched; confirmed in block 165463. Camera QR, device UI and Rutoken not run. |
| Bitcoin testnet4 live "send everything" with the Ethereum key (app code, software key) | Flutter, Linux x64, testnet4 | `91f109a` / 2026-12-08 | PASS | After the switch to the Ethereum key `m/44'/60'/0'/0/0`, the app's send-all plan and phone signer moved both test wallets' coins from their old BIP84 addresses to the new ones: `f4ab5c15…9ba8` (214 165 sat to Кошелёк 1) and `85209005…656a` (19 891 sat to Кошелёк 2), fee 109 sat each, no change output; txids matched the local ones; both confirmed in block 165448. Device UI and Rutoken not run. |
| Bitcoin testnet4 live P2WPKH send (app code, software key) | Flutter, Linux x64, testnet4 | `b601f1f` / 2026-12-08 | PASS | Faucet funded Кошелёк 1 (234 416 sat). The app's explorer client, transfer builder and phone signer sent 20 000 sat to Кошелёк 2: txid `f8519e2a…eccc51` matched the local one, 141 vB, fee 142 sat at 1.01 sat/vB, change 214 274 sat back to the same address, RBF sequence; confirmed in block 165432. Device UI and Rutoken not run. |
| Lock screen and PIN keys off the fold | iPhone Duo (owner) | v1.64.0–v1.64.1 / 2026-11-26 | PASS | v1.64.0: the new lock screen «works as it should», but half-folded open on its side the keys sat on the fold (owner screenshot). v1.64.1 keeps the window middle clear; the owner found it acceptable. Other screens still cross the fold in the open landscape pose — see `PLAN.md`. |

## Phone-vault release checks

Run on every supported mobile platform after secure-storage, auth, lifecycle, or platform-plugin changes.

| Check | Android | iOS | Acceptance |
| --- | --- | --- | --- |
| Create wallet, record address, cold restart | NOT RUN | NOT RUN | Same backend/address loads; no onboarding reset. |
| Import known test mnemonic | NOT RUN | NOT RUN | Address matches the reference vector. |
| Wrong PIN and lockout | NOT RUN | NOT RUN | Attempts fail safely; cooldown is visible and later expires. |
| Biometric approve and cancel | NOT RUN | NOT RUN | Approve signs once; cancel signs nothing and returns to a safe state. |
| Per-operation relock | NOT RUN | NOT RUN | Two consecutive private operations each require fresh auth. |
| Network switch during refresh | NOT RUN | NOT RUN | No stale-network balance or asset selection appears. |
| Background/kill/restart during operation | NOT RUN | NOT RUN | No held authorization; wallet reloads read-only. |

## Live transports

| Check | Android | iOS | Acceptance |
| --- | --- | --- | --- |
| Mainnet/Sepolia public RPC refresh and fallback | NOT RUN | NOT RUN | Live or documented cache fallback; network identity stays correct. |
| WalletConnect pair/reconnect/disconnect | PASS v1.36 | PARTIAL v1.33 sim | Session state and namespace match supported accounts/chains/methods. |
| WC transaction preflight and broadcast | PASS v1.36 | PARTIAL v1.33 sim | Simulation/fee preview precedes auth; accepted tx is broadcast once. |
| WC `personal_sign` | PASS v1.29 | PARTIAL v1.33 sim | Exact message/account shown; one fresh auth; valid signature. |
| WC EIP-712 | PASS v1.51 | NOT RUN | Domain/type summary matches request; valid signature after fresh auth. Needs a dApp that requests typed data (Reown AppKit Lab); the classic WalletConnect test dApp does not. |
| AirGap account export + MetaMask import | PASS v1.51 | NOT RUN | First derived MetaMask account equals Wallet Demo address; re-confirmed on the Rutoken-backed account. |
| AirGap dense single/multipart QR by camera | PASS v1.51 | NOT RUN | Reliable decode from live display; progress and cancel are safe. |
| AirGap EIP-1559 sign/return/broadcast | PASS v1.51 | NOT RUN | Preview matches exact request; MetaMask accepts signature and tx hash is recorded (`0x9ff1e06b…5a6e`, verified on-chain). |

`PARTIAL` is historical simulator evidence and must be replaced by physical-device evidence before making a
platform hardware/security claim.

### Real dApp over WalletConnect v2 — owner's run, 2026-10-29 (device and app version not recorded)

| Check | Result | Observation |
| --- | --- | --- |
| dApp requires `eth_signTypedData` | FAIL | The method is unsupported: Approve stays blocked behind a red warning; a request for it gets an error and no card. |
| `wallet_switchEthereumChain` to Mainnet | FAIL | Tapping «Switch network» silently closes the card; the dApp gets an unclear error (code 5) instead of a standard EIP-1193/EIP-3326 code. |
| Pairing with a dApp whose relay connection died | FAIL | Pairing hangs silently; the wallet approves but no session appears, and nothing tells the user why. The cause is on the dApp side. |
| Request left unanswered ~5 min | PASS | The dApp gets «Request expired. Please try again.» |
| Transaction from another account | PASS | Approve is disabled with a clear explanation. |

The three failures are fixed in code on 2026-10-29 (`dfe7a6c`, `65ebf9b` and the timeout commit after them) and need
the same dApp run again before they count as PASS.

### Re-run on v1.60.0 — owner's report, received 2026-11-03 (device not recorded)

WalletConnect with a real dApp, and EIP-4527 AirGap against MetaMask on Sepolia. The rows restate the report; the
report's own reproduction notes were not handed over.

| Check | Result | Observation |
| --- | --- | --- |
| Pairing with `eth_signTypedData` and `wallet_switchEthereumChain` required | PASS | Closes the 2026-10-29 `eth_signTypedData` row. |
| `personal_sign`, `eth_signTypedData` | PASS | ecrecover gives the wallet address. |
| `wallet_switchEthereumChain` Sepolia ↔ Mainnet | FAIL | The switch happens (`chainChanged`, session updated), but the dApp's request gets no answer and expires. Cause: Reown rejects a response whose result is null. Fixed in `ba17be3` (answers `true`); needs a re-run. |
| Pairing timeout | PASS | «dApp did not answer the pairing» after 30 s. Closes the 2026-10-29 relay row. |
| User rejection, request expiry, disconnect | PASS | Rejection arrives as code 5000. |
| AirGap negatives T1–T5 | PASS | Every one fails closed. |
| AirGap T2: `personal_sign` / `eth_signTypedData_v4` | PASS | Refused, including a 4-frame multipart UR; message signing stays out of scope by the owner's decision. The refusal now names it (`3953331`). |
| AirGap T6: transaction with data | PASS | Full round trip, confirmed on-chain. |
| AirGap T7: the same request loaded again | FAIL | Loaded and signable again with nothing said. A notice with the earlier signing time was added in `3953331`; needs a re-run. |
| AirGap T8: envelope chainId 1 over a Sepolia transaction | FAIL | The mismatch is refused, but the request loaded before it stayed on screen and Sign signed that one. Fixed in `e937083`; needs a re-run. |
| AirGap `personal_sign` from MetaMask (added after this run, `06b89e7`) | PASS | Live 2026-11-25 on Windows v1.62.0+75 (Legion): 7-frame multipart UR loaded from image files, full readable 518-byte message in the preview, PIN sign, 2-frame signature QR assembled, offline EIP-191 `ecrecover` == the wallet address (see the 2026-11-25 section below). |
| AirGap multipart request from image files (added after this run, `def4852`) | PASS | Live 2026-11-25 on Windows v1.62.0+75: all frames picked at once via the file dialog (multiple names in quotes) rebuild the request; three runs (8-frame EIP-712, 7-frame personal_sign, 2-frame ERC-20) all assembled. |
| WalletConnect EIP-712 Permit preview (added after this run, `a7623e4`) | NOT RUN | The card warns that the signature lets someone spend tokens and lists spender, amount and deadline; a domain `chainId` other than the session chain disables Approve. |
| AirGap EIP-712 from MetaMask (added after this run, `22fa735`) | PASS | Live 2026-11-25 on Windows v1.62.0+75: 8-frame multipart UR, preview showed Mail / Ether Mail 1 / Sepolia / full Person fields / «Hello, Bob!»; PIN sign; signature QR ecrecovers the wallet address (section below). |
| AirGap T10: 0-ETH transaction with ERC-20 calldata | PARTIAL | The original T10 receipt was never checked (hash not recorded); the transfer-decode half is now covered live: a crafted typed transaction with a **proper** `transfer()` calldata (`0xa9059cbb`, To 0xFcf9…8D6a, 1.5e18) shows «Перевод токена ERC-20», the recipient and `1500000000000000000` in the preview, signs, and the signature ecrecovers the wallet address (2026-11-25, section below). A malformed-RLP crafted request is correctly refused («Транзакция из MetaMask повреждена (invalid RLP list boundary)»). |

## Phase 10 Rutoken gate

Since v1.57 card errors are coded in Dart and worded without the vendor name, per the redesign's rule that
«Рутокен» never appears in the UI: «Ожидание карты отменено.», «Неверный PIN карты.», «Связь с картой потеряна.
Поднесите карту заново.», «Поднесена другая карта…». Rows above quote what v1.51 showed; a rerun should expect
the new wording.

Add exact token model, firmware, SDK version, device/OS, and issue/evidence link when execution starts.

| Check | Android | iOS | Acceptance |
| --- | --- | --- | --- |
| Vendor stack init, token discovery, login, public-key read, teardown | PASS v1.46 | BLOCKED | Complete physical diagnostic passed on Android. |
| Recoverable create + mandatory backup confirmation | PASS v1.47 | BLOCKED | Empty token receives the reference raw master import; owner confirms creation and backup display succeed with the expected address. |
| Existing mnemonic + optional passphrase import | PASS v1.47 | BLOCKED | Owner confirms import succeeds and the address matches the independent source. |
| Address + software-retained account xpub/chain code | PASS v1.47 | BLOCKED | Address matches token derivation; provisioning metadata is produced from the same software reference without a native xpub query. |
| Adopt existing compatible card | PASS v1.49; card swap PASS v1.51 | BLOCKED | Owner confirms address/path registration without `C_CreateObject`; a second card was physically rejected on 2026-08-17 and the registered card still worked afterwards. |
| Biometric PIN release | PASS v1.49 | BLOCKED | Owner confirms opt-in and a later system-biometric PIN release for signing. |
| Own-send | PASS v1.49 | BLOCKED | Owner confirms a biometric-authorized Sepolia send; earlier manual-PIN send also passed. |
| WalletConnect transaction | PASS v1.51 | BLOCKED | Preflight then tap+PIN/biometric; response/broadcast succeeds once. |
| WalletConnect personal/EIP-712 | PASS v1.51 | BLOCKED | Valid signatures; displayed request matches signed payload. |
| EIP-4527 AirGap transaction | PASS v1.51 | BLOCKED | Public account export and request signature require no secret export; descriptor-only adopted cards cannot export xpub. |
| Cancel, wrong PIN, timeout, NFC loss, SDK error | PARTIAL v1.51 | BLOCKED | Physical cancel, timeout, and one invalid-PIN attempt passed on 2026-08-17; the next valid operation passed. Card removal mid-operation tears down correctly but reported a generic error instead of `rutoken_nfc_lost` on v1.51; the v1.55 presence-based fix needs a hardware RETEST; blocked-PIN and arbitrary SDK-error paths have automated coverage only, not physical evidence. |
| Secret-containment review | PARTIAL v1.51 | BLOCKED | Static source/tests confirm public-profile separation, mutable provisioning-buffer clearing, no native secret logging, and fixed generic platform errors that discard raw vendor diagnostics; physical crash/log-output review remains. |

Phase 10 is complete only when the corresponding exit criteria in `docs/ROADMAP.md` and every
required row above pass on physical Android; iOS support is complete only after its equivalent column passes.

## Phase 14 two-card gate (14.5)

Needs both cards. Everything below is reachable from Настройки → «Переключить кошелёк»; nothing here requires
re-provisioning, so the existing keys stay as they are.

| Check | Android | Acceptance |
| --- | --- | --- |
| Existing profile survives the upgrade | NOT RUN | After installing over v1.53/v1.54, the already-registered card is still there and still selected; no re-adoption, no NFC tap on startup. |
| Register the second card | NOT RUN | «Подключить ещё карту» opens «Новая карта» (v1.57) → «Подключить готовую карту» → that card's PIN → tap, all in one sheet. It is added *alongside* the first (no «уже зарегистрирован» error) and becomes active. |
| Both cards listed with serial and address | NOT RUN | The switcher shows two card rows with different addresses and different serial numbers, exactly one ticked. |
| Switch and sign with each | NOT RUN | Switch to card A, sign one operation with A; switch to card B, sign one with B. The dashboard address follows the switch. |
| **Unselected card cannot sign** | NOT RUN | With card A selected, present card B (using B's own PIN — PIN login precedes the address check). Must be rejected with «Поднесена другая карта…» (v1.57 copy; v1.51–v1.56 said «Поднесён другой Рутокен…»). This is the security property; a PASS here is what re-closes the "different-card rejection" row above. |
| Forget a card | NOT RUN | «Забыть карту» on the inactive card removes only that row; the active card keeps working. Forgetting the active card falls back to the other one. |
| Re-connect a forgotten card | NOT RUN | The forgotten card can be added again with «Подключить ещё карту» and returns with the same address. |

A FAIL on the unselected-card row invalidates the Phase 10 «different-card rejection» evidence recorded for
v1.51.0+62, because that row tested one registered card and this changes what "registered" means.

## v1.57 checks (one-sheet confirmation, lock-on-open)

Automated widget/controller tests cover these with fakes; none of them is physical evidence.

| Check | Android | Acceptance |
| --- | --- | --- |
| Card signature in one sheet | NOT RUN | Send, WalletConnect approve and AirGap sign with a card: PIN → the pulsing tap target *inside the sheet* (no overlay on top) → result. «Отменить ожидание NFC» in the sheet cancels and the sheet offers «Повторить». |
| Card errors read without the vendor name | NOT RUN | Wrong PIN, timeout, cancel and card removal show «Неверный PIN карты.», the 30-second message, «Ожидание карты отменено.», «Связь с картой потеряна…» — in Russian and, after switching the language, in English. |
| Lock-on-open, phone vault | NOT RUN | With the switch on, a cold start opens the lock screen (keypad); the PIN opens the dashboard. A minute in the background locks again; the file picker and the biometric dialog do not. |
| Lock-on-open, card | NOT RUN | The card's PIN + tap opens the dashboard without a signature; a different card is refused with «Поднесена другая карта…». With the card PIN under biometrics, the fingerprint alone opens it. |

## v1.58 checks (launch on every platform/ABI)

| Check | Result | Acceptance |
| --- | --- | --- |
| iOS simulator launch, Xcode 27 SDK | PASS — v1.60.0+72, 2026-10-30, Xcode 27.1 (27A9275), iPhone Duo / iOS 27.1 | [Run 41068885619](https://github.com/code-agent-43824/mobile-wallet-demo/actions/runs/41068885619), artifact `xcode27-simulator-smoke`: simulator build passed, app stayed alive for 30 seconds without an app crash report, then separate create/restore processes reported the same public address. Screenshot capture was unavailable on the runner. This is simulator evidence only; the physical iPhone vault row above remains `NOT RUN`. |
| Android x86_64 emulator launch | PASS (launch) — 2026-10-25, `c3e7785`, [run 8](https://github.com/code-agent-43824/mobile-wallet-demo/actions/runs/40208514724), API 34 debug: «app stayed alive 20s», no fatal marker or `UnsatisfiedLinkError` in logcat. The note on the welcome screen was not looked at (no screenshot); widget tests cover it. | `android-launch-check.yml` (x86_64): «stayed alive», no `UnsatisfiedLinkError`; the welcome screen shows «Аппаратные карты на этом устройстве пока не поддерживаются.» instead of «У меня есть карта». |
| Android arm64 phone, cards still present | NOT RUN | On a real arm64 phone «У меня есть карта» is offered and a card session opens as before (the ABI gate must not hide cards there). |

## v1.59 checks (local_auth 3)

| Check | Android | iOS | Acceptance |
| --- | --- | --- | --- |
| Biometrics enable / unlock / card PIN | NOT RUN | NOT RUN | Turning biometrics on, unlocking with them and releasing a saved card PIN each show the system dialog once and succeed. |
| Cancel and «use PIN» | NOT RUN | NOT RUN | Backing out of the dialog or choosing the fallback shows «Проверка биометрии отменена.» and the PIN path still works. |
| Lockout | NOT RUN | NOT RUN | After repeated failed fingerprints/faces the app shows «Биометрия заблокирована после нескольких неудачных попыток. Используйте PIN.», not a raw code. |


## v1.61 WalletConnect / AirGap regression re-check (2026-11-04, x86_64 emulator, API 34, release APK v1.61.0+73)

Purpose: verify the fixes from v1.61.0 (ba17be3, 9a1b5a4, 81f6f6f, e937083, 3953331, c5e6c9a,
06b89e7/22fa735) against a real dApp (local SignClient 2.17.0) and crafted BC-UR files.

| Check | Result | Evidence |
| --- | --- | --- |
| wallet_switchEthereumChain (ba17be3) | **FAIL — defect remains** | Session updates (session_update + chainChanged eip155:1 reach the dApp, UI shows both networks), but the JSON-RPC respondResult is never published; the dApp promise hangs until «Request expired. Please try again.» (~3–5 min TTL), after which the WC request queue stays blocked until the app is restarted. Cause: the wallet waited for the dApp to acknowledge `chainChanged`, which `sign-client` never does (`JOURNAL.md`, 2026-11-04). Fixed in `9d73466`, released in v1.61.1; PASS on the v1.61.1 re-check below. |
| personal_sign (9a1b5a4) | PASS | ecrecover of the returned signature == account 0x25D47340624e4d187a0d3963dB8aD21713335026. |
| eth_accounts / eth_requestAccounts / eth_chainId (9a1b5a4) | PASS | Accounts `[0x25D4…5026]`, chainId `0xaa36a7`. |
| wallet_getCapabilities (81f6f6a) | PASS | Returns `{"0xaa36a7":{}}` — no EIP-5792 claimed, as designed. |
| AirGap ERC-20 transfer preview (c5e6c9a) | PASS | Preview shows Network Sepolia, EIP-1559, 0.000005 ETH, nonce 40, gas 60000, «ERC-20 transfer», recipient and «1000 in the token's smallest units», origin airgap-e2e. |
| AirGap personal_sign (06b89e7/22fa735) | PASS | Signed request QR (2 frames) assembled; CBOR `{1: requestId b1b2…f91 MATCH, 2: 65-byte sig, 3: 'wallet-demo'}`; ecrecover (v=27, so vrs v−27) == 0x25D47340624E4d187A0d3963dB8aD21713335026. |
| AirGap T7 replay notice (3953331) | PASS | Re-loading an already signed request shows the red banner «This request was already signed on Wed, Nov 4, 02:04. Do not sign it again unless you know why it is needed.»; the request stays signable with the warning (per the fix design). |
| AirGap T8 chain mismatch (e937083) | PASS | Loading a request with embedded chainId 1 against a Sepolia session refuses with «The request's network (1) does not match the transaction's (11155111).» and the previously loaded request is fully cleared (no stale preview/signature state). |
| AirGap T2 other-account refusal (3953331) | PASS | Loading a request addressed to 0xFcf9…8D6a refuses with «The request is addressed to a different account (0xfcf9418751060b574fdaf082fbbea06772808d6a).» — the message names the account. |

Cosmetic notes (not blockers): the «Done» modal says «show the QR to MetaMask» but the QR appears only after
tapping Continue; «Scan the request» label can be clipped at the top; the From address on the preview has no
copy button. Disposition: the result text now points to step 3 (`cbe9181`); the clipping did not reproduce in a
layout test and is closed as not reproducible; the AirGap preview addresses got a copy button in `a60a56d` (after
v1.61.1) — see `docs/PLAN.md`.

The wallet_switchEthereumChain row above was the only open defect carried over from the earlier session
(result is applied and propagated, response to the dApp is lost). It is fixed in `9d73466`, released in v1.61.1,
and passed the re-check below.

## v1.61.1 re-check of the chain-switch fix and AirGap texts (2026-11-04, x86_64 emulator, API 34, release APK v1.61.1+74)

Purpose: verify `9d73466` (respondResult no longer blocked by an awaited `chainChanged` ack) and
`cbe9181` (Done/step-3 wording) on the released v1.61.1 APK. Same stand and method as the v1.61.0 run:
local dApp (`@walletconnect/sign-client` 2.17.0) on :18080, wallet 1 imported, PIN 1234.

| Check | Result | Evidence |
| --- | --- | --- |
| wallet_switchEthereumChain (9d73466) | **PASS** | Switch 0x1 → 0xaa36a7 and back: the dApp receives `respondResult` (`{"result":true}`) within ~5 s of confirming the dialog, the `chainChanged` event arrives, the session network list updates, and subsequent requests (`eth_accounts`, `eth_chainId` → `0xaa36a7`) answer normally — the request queue is never blocked. |
| AirGap «Done» modal text (cbe9181) | PASS | After signing a crafted EIP-1559 request the modal reads «The signature is ready. Tap Continue — the QR for MetaMask is in step 3.» — the promise about a transfer is gone. |
| AirGap step 3 text (cbe9181) | PASS | «Show this code to the MetaMask camera. MetaMask takes it from there: it sends a transaction to the network or hands a signature to the site.» |
| AirGap signature round-trip (regression) | PASS | Crafted `ur:eth-sign-request` (0.0005 ETH, nonce 0, gas 21000) → preview matches → Sign with PIN → 2-frame `ur:eth-signature` QR (frames alternate, both decodable) → assembled UR decodes to a 65-byte sig (r/s/v=1) → offline ecrecover over keccak(signData) == 0x25d47340624e4d187a0d3963db8ad21713335026. |

Process note: an early switch attempt appeared to hang, but it was caused by tapping «Switch network» twice
on a stale dialog (the dialog re-opened with a new timestamp and the first dialog instance's response was
consumed). A single tap on fresh bounds always answers — not a product defect, but double-tapping the
confirm button can silently drop that request's response. Fixed in `0f196ec` (after v1.61.1): a tap acts only on
the request its card shows, and the buttons are off until that request is answered.

Carry-over cosmetics from the v1.61.0 list, re-verified live on v1.61.1 (fresh stand, WC pairing, crafted AirGap request):

| Cosmetic (v1.61.0) | Re-check result |
| --- | --- |
| No copy button on From/To in the AirGap preview | **CONFIRMED on v1.61.1** — live preview (Network Sepolia, From 0x25d4…5026, To 0xfcf9…8d6a, 0.0005 ETH, nonce 0, gas 21000, max fee 0.000042 ETH) shows both addresses as plain text with no copy affordance; matches code inspection (no copy action in `eip4527_transaction_preview.dart`). Copy buttons for From, To and the token counterparty added in `a60a56d` (after v1.61.1). |
| «Scan the request» top clipping at a specific scroll position | **NOT REPRODUCED on v1.61.1** — attempted with collapsed step 2 and with the step-1 account QR expanded (both frames shown), at 5+ scroll positions including hard flicks; the step-2 card never crosses the top edge (it sits near the bottom of the list, so the scroll range does not put it under the header). Text renders fully at every reachable position. Treat as not-reproduced (neither fixed nor refuted — the v1.61.0 layout could not be re-created). Closed as not reproducible (owner, 2026-11-04). |


## AirGap cosmetics on desktop builds v1.61.1 (2026-11-04, Windows x64 on Legion, Linux x64 on ThinkPad)

Scope: only the two carry-over AirGap cosmetics, exercised via the minimal path to the preview screen
(onboarding → Connections tab → AirGap via MetaMask step 2 → load request QR from file → preview card).
Wallet W2 imported on both stands; request crafted with `tool_craft.dart otherAccount` (address W2) and
loaded through the native file dialog. No other checks were run.

Platform notes (test environment, not product defects):
- Windows (Flutter embedder): the mouse wheel does not scroll the app at all — verified with SendInput
  (delivery confirmed: cursor over the FlutterView child HWND) and PostMessage WM_MOUSEWHEEL into both the
  top-level and child windows; the content stays pixel-identical. Mouse drag also does not scroll (desktop
  Flutter does not treat the mouse as a scroll device). Working alternatives used for the check: Tab focus
  traversal auto-scrolls `SingleChildScrollView` to the focused widget.
- Linux (ThinkPad, Xvfb): Impeller renders a black window headless — tested with a TEST-ONLY
  `fl_dart_project_set_enable_impeller(FALSE)` patch in `linux/runner/my_application.cc` (not committed).

| Cosmetic (v1.61.0) | Windows v1.61.1 | Linux v1.61.1 |
| --- | --- | --- |
| No copy button on From/To in the AirGap preview | **CONFIRMED** — full preview captured (From 0xfcf9…8d6a, To 0xfcf9…8d6a, 0.0005 ETH, nonce 0, gas 21000, max fee 0.000042 ETH, origin metamask); zoomed crop of both address rows shows plain text only, no copy affordance next to either address. | **CONFIRMED** — same observation on the zoomed crop of the preview rows (no copy icons at all). |
| «Scan the request» top clipping at a specific scroll position | **NOT REPRODUCED** — observed across 9 frames including a mid-animation scroll frame: the step-2 title is either fully visible or scrolls cleanly out of view; no half-clipped glyphs at the top edge. | **NOT REPRODUCED** — the title scrolls cleanly behind the top edge at all tested positions. |

Bonus finding (Linux stand, import screen, not part of the scoped cosmetics): with exactly 12 valid BIP39
words the red validation «The seed phrase looks incomplete. At least 12 words are needed.» still shows —

looks like an off-by-one/stale validation; worth a separate look. Checked 2026-11-04: the import check rejects
fewer than 12 words and is correct; the error stays on screen until the next tap of «Import», so a message left from
an earlier attempt with fewer words is the likely explanation. Not changed.

Disposition (2026-11-04): copy buttons added in `a60a56d` (after v1.61.1); the clipping is closed as not
reproducible. The Windows mouse wheel was tested with synthetic input only; Flutter scrolls on a real wheel by
default, so it needs a check with a physical mouse before it counts as a defect.

## v1.62.0 re-check of the three v1.61.1 fixes (2026-11-05, x86_64 emulator, release APK v1.62.0+75)

Fresh stand, W1 wallet imported from the `abandon ×11 about` phrase (0x9858EfFD…Eda94), local WC dApp on :18080,
crafted `ur:eth-sign-request` addressed to W1 (To = 0xFcf9…8D6a).

| Fix | Result | Evidence |
| --- | --- | --- |
| Copy buttons in the AirGap preview (a60a56d) | **PASS** | Preview shows copy icons next to both From and To; tapping each copies the exact address (system clipboard preview shows 0x9858…Eda94 for From, 0xfcf9…8D6a for To) with the «Address copied.» toast. |
| Copy button in the Receive sheet (4d8a327) | **PASS** | «Your address» sheet has a «Copy address» button; tapping it shows «Address copied.» and the clipboard preview contains 0x9858EfFD2…Eda94. |
| WC double-tap guard (0f196ec) | **PASS** | Double-tap on **Reject** answers the request exactly once (`5000 User rejected`), the next request arrives with its own untouched card. Double-tap on **Approve and sign** opens the PIN sheet ONCE (no second sheet), one signature produced and delivered (RPC broadcast itself failed with `insufficient funds` — 0-balance wallet, expected). Double-tap on **Switch network** answers `{"result":true}` once; a subsequent `personal_sign` still arrives normally (queue alive). |
| Long balance wrap in the asset row (c7190b2) | **PASS (widget test), not exercised live** | The wallet holds only 4 tokens, longest balance 6 digits (KICK 888888) — the 30-digit spam balance from the v1.58.0 run is no longer present, so the wrap path was not reachable live. Covered by the committed widget test (30-digit balance on a 360 px screen renders wrapped, no overflow); live rows render right-aligned with no overflow. |

Process note: the WC dApp harness expects `chainId` as a decimal integer in `POST /req` (`eip155:NaN` otherwise);
the file pickers filter to images, so both the AirGap request and the WC pairing URI were pushed as QR PNGs.


## v1.62.0 cross-platform re-check (2026-11-05, Windows x64 on Legion, iOS simulator headless on macOS .51)

Android (2026-11-05 run above) is the reference. Same scope: the three fixes plus the preview path.

| Scenario | Android v1.62.0 (reference) | Windows x64 v1.62.0 | iOS simulator v1.62.0 |
| --- | --- | --- | --- |
| AirGap preview copy buttons | PASS | **PASS** — copy icons next to both From and To; clipboard content verified byte-for-byte via the interactive session (`0xfcf9…8d6a` From, `0x25d4…5026` To). | not exercised live (see limitation below); covered by the committed widget test |
| Receive sheet copy button | PASS | **PASS** — «Копировать адрес» → inline «Адрес скопирован.» state; clipboard verified (`0xFcf9…8D6a`). | not exercised live; widget test |
| WC double-tap guard | PASS (Reject/Approve/Switch) | **N/A by design** — WC is intentionally mobile-only: `app.dart` instantiates the real Reown service only when `Platform.isAndroid || Platform.isIOS`; desktop builds show «WalletConnect не настроен» and the Connect button stays disabled. The guard cannot regress on desktop because WC cannot be reached there. | same design; on iOS the Reown service is available, but the check was not exercised live |
| Long balance wrap | PASS (widget test) | not reachable live — same 4-token wallet, longest balance 6 digits; rows render right-aligned, no overflow | same |

Platform notes / findings:
- **WC is disabled on desktop builds by design** (`UnavailableWalletConnectService`): the double-tap guard is a mobile-only surface today. If desktop WC lands later, the guard needs a desktop re-check.
- The WC URI request QR (>200 chars) could not be decoded by the app's file-QR decoder on Windows (zbarimg decodes the same PNG fine) — the AirGap request QR (~150 chars) decodes fine. Same-family decoders on Android handled a >200-char URI in the v1.61.1 run; worth a look if desktop WC pairing ever becomes reachable.
- One transient, unreproduced Windows process exit right after opening a text file via «Загрузить wc: из файла» (the button expects a QR image, shows «На выбранном изображении не найден QR-код»); a later attempt with the same file errored cleanly without exiting. Not counted as a defect.
- iOS limitation: the headless simulator (no GUI session for input injection; simctl has no tap, AppleEvents blocked by TCC over SSH) allows install/launch/screenshots but not interaction, so the interactive scenarios were not exercised live on iOS this time.

## AirGap full round-trip on Windows x64 (2026-11-05, v1.62.0+75 on Legion)

Previously only the *input* half of the AirGap flow had been exercised live on desktop (through the preview);
the output half (sign → signature QR → verification) was verified only on Android. Closed the gap.

Setup: fresh storage (PasswordVault wipe + `flutter_secure_storage.dat` removal), wallet imported from
`abandon ×11 about` with PIN 1234 (address 0x9858EfFD232B4033E47d90003D41EC34EcaEda94), network Sepolia,
crafted `ur:eth-sign-request` (Sepolia, EIP-1559, 0.0005 ETH, To = 0xFcf9…8D6a, nonce 0, gas 21000,
max fee 0.000042 ETH, origin metamask) rendered as a QR PNG.

| Stage | Result | Evidence |
| --- | --- | --- |
| Step 1 — account QR (PIN-protected) | **PASS** | PIN accepted via the modal numpad, «Готово» modal: QR аккаунта готов. |
| Step 2 — load request QR from file | **PASS** | The step-2 card button opened the file dialog (NOT the wc: picker — see the v1.61.1 grab); the crafted PNG decoded and the preview appeared. |
| Preview fidelity | **PASS** | Сеть Sepolia, тип EIP-1559, From 0x9858…eda94 (copy icon present — v1.62.0 fix), To 0xfcf9…8d6a (copy icon present), nonce 0, gas 21000, max fee 0.000042 ETH, данные контракта нет, источник metamask — all fields byte-equal to the crafted `signData` decoded offline. |
| Sign with PIN | **PASS** | «Подписать транзакцию» → PIN numpad modal → «Готово»: Подпись готова. |
| Step 3 — 2-frame signature QR | **PASS** | Animated QR «Кадр 1 из 2 / Кадр 2 из 2»; both frames screen-captured and decoded (`UR:ETH-SIGNATURE/1-2/…`, `UR:ETH-SIGNATURE/2-2/…`). |
| Signature verification | **PASS** | Frames assembled with the repo UR tooling → 65-byte signature (r/s/v=1); offline `ecrecover` over `keccak256(signData)` recovers exactly **0x9858effd232b4033e47d90003d41ec34ecaeda94**. |

Notes:
- Desktop scroll constraint confirmed again: wheel/PgDn do not scroll the Flutter window; keyboard traversal
  does. This run `Tab` cycled inside the step-1/2 area without ever reaching the sign button (it is reachable
  on Android by touch) — arrow keys `{DOWN}` after a click into the page body scrolled reliably. If the sign
  button becomes the only way to finish the flow on desktop, keyboard-reachability of «Подписать транзакцию»
  is worth a follow-up look.
- The animated QR alternates its two frames roughly every ~2 s; screenshots at ~1.1 s intervals caught both.
  Screenshot crops needed binarization (threshold ~128) before `zbar`/`pyzbar` would decode them; the same
  crops decoded at threshold ≥128 consistently.

## AirGap EIP-712, multipart personal_sign and ERC-20 preview on Windows x64 (2026-11-25, v1.62.0+75 on Legion)

Closes the three remaining "cheap on desktops" gaps: EIP-712 through AirGap (full round trip),
a multi-frame `personal_sign` request loaded from image files, and ERC-20 calldata decoding in the
transaction preview. One session, fresh storage, same W1 wallet (`abandon ×11 about`, PIN 1234,
address 0x9858EfFD232B4033E47d90003D41EC34EcaEda94, Sepolia). All requests were crafted offline with
the repo codecs, rendered to QR PNGs (python `qrcode`), and verified before use: each frame decodes
with `pyzbar`, and the frames reassemble (repo `UrQrAssembler`) to the original UR byte-for-byte.

| Scenario | Result | Evidence |
| --- | --- | --- |
| AirGap EIP-712 full round trip | **PASS** | 8-frame `ur:eth-sign-request` (canonical Ether Mail from the spec, `chainId` 11155111, `requestId b2c3…8f91`). Preview: «Тип данных: Mail», «Приложение: Ether Mail 1», «Сеть: Ethereum Sepolia», full Person fields + «Hello, Bob!», from = W1 address, origin metamask. PIN sign → «Готово» → step-3 animated QR (2 frames, ~350 ms per frame) → both frames captured and decoded → assembled → `r/s/v=27`, offline EIP-712 `ecrecover` (digest `0x3a5b1f05…`, reference for the spec example) == **0x9858effd…eda94**. `requestId` matches the request. |
| Multipart `personal_sign` from image files | **PASS** | 7-frame `ur:eth-sign-request` (`rawBytes`, readable 518-byte message, `requestId c3d4…8f92`). Preview: «Проверьте сообщение» with the full text visible, 518 байт, from = W1. PIN sign → 2-frame signature QR → assembled → `v=27`, offline EIP-191 `ecrecover` == the W1 address. |
| ERC-20 calldata in the transaction preview | **PASS** | 2-frame `ur:eth-sign-request` (`typedTransaction`, EIP-1559, To = token contract 0x1f98…F984, data = `transfer(0xFcf9…8D6a, 1.5e18)`). Preview: «Перевод токена ERC-20», data 68 байт, функция `0xa9059cbb`, получатель 0xfcf9…8d6a, «1500000000000000000 в минимальных единицах». Sign → signature QR → `v=0` (yParity, per the EIP-4527 typed-transaction mapping) → offline `ecrecover` over the EIP-1559 signing hash == the W1 address. |
| Negative: malformed RLP is refused | **PASS** | A crafted request whose RLP list prefix was one byte short was rejected with «Транзакция из MetaMask повреждена (invalid RLP list boundary)» — fail-closed, no preview, no sign button. |

Notes:
- The first ERC-20 attempt with a buggy crafted RLP (long-list prefix written as `0xf7` instead of
  `0xf8`) was correctly refused — the earlier T10 «shifted selector» mystery was a craft-side bug all
  along; the wallet decodes proper `transfer()` calldata as expected (`c5e6c9a` behaviour confirmed live).
- Desktop scroll: mouse wheel does not scroll the Flutter window; `{DOWN}` arrows after a click into
  the page body do (same as the 2026-11-05 run; this time the sign buttons were reached and pressed).
- The file dialog accepts multiple files by typing the quoted-name list
  (`"f1.png" "f2.png" …`) into the filename field; Ctrl+A through SendKeys did not work in this dialog.
- Signature-QR animation alternates frames every ~350 ms; a burst of screenshots at ~200–400 ms
  intervals catches both. Crops of the QR area need binarization (threshold ≥128) before pyzbar decodes.
