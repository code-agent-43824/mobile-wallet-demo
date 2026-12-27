// What a wallet of v1.70.0 goes through on an update, played on an emulator
// by run.sh. The app starts this file instead of lib/main.dart:
//
// * QA_PHASE=before, built from the v1.70.0 tag: imports the test phrase under
//   a PIN that the unlock keypad cannot type;
// * QA_PHASE=after, built from the fixed code and installed over it: changes
//   that PIN; after a restart without a network goes on with the network
//   choice and the WalletConnect relay.
//
// Only the markers below reach the log.
import 'dart:convert';

// Flutter 3.50 migration is tracked in docs/PLAN.md.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
// The library Reown logs with; it comes with reown_walletkit.
// ignore: depend_on_referenced_packages
import 'package:logger/logger.dart';
import 'package:mobile_wallet_demo/src/app.dart';
import 'package:mobile_wallet_demo/src/key_storage/secure_key_value_store.dart';
import 'package:mobile_wallet_demo/src/phrase/phrase_keys.dart';

import '../test/fixtures/phone_wallet_fixture.dart' show phoneTestPhrase;

/// Four digits, the shortest allowed, with a leading zero.
const _newPin = '0123';
const _stepKey = 'qa.upgrade.step';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('update from v1.70.0', (tester) async {
    await UpgradeScenario(
      tester,
      phase: const String.fromEnvironment('QA_PHASE'),
      earlierPin: const String.fromEnvironment('QA_PIN'),
      store: FlutterSecureKeyValueStore(),
    ).run();
  }, timeout: const Timeout(Duration(minutes: 45)));
}

class UpgradeScenario {
  UpgradeScenario(
    this.t, {
    required this.phase,
    required this.earlierPin,
    required this.store,
    this.app = const MobileWalletDemoApp(locale: Locale('ru')),
  });

  final WidgetTester t;
  final String phase;
  final String earlierPin;
  final SecureKeyValueStore store;
  final Widget app;
  var stage = 'START';

  /// The pairing topic of the dApp's link, once there is one.
  String? _topic;

  void mark(String status, String id) => debugPrint('QAUP_${status}_$id');

  Future<void> step(String id, Future<void> Function() body) async {
    stage = id;
    mark('BEGIN', id);
    await body();
    mark('PASS', id);
  }

  Future<void> run() async {
    try {
      final String done;
      if (phase == 'before') {
        await before();
        done = 'BEFORE_DONE';
      } else if (await store.read(_stepKey) == null) {
        await changePin();
        done = 'PIN_DONE';
      } else {
        await networks();
        done = 'AFTER_DONE';
      }
      // Without the name of the exception: it can quote what was on screen.
      final hidden = t.takeException();
      if (hidden != null) mark('CHECK', 'UI_EXCEPTION_${hidden.runtimeType}');
      mark('PASS', done);
    } catch (error, stack) {
      final line = RegExp(
        r'upgrade_scenario\.dart:(\d+)',
      ).allMatches('$stack').map((match) => match.group(1)).take(4).join('_');
      mark('FAIL', '${stage}_${error.runtimeType}_LINE_$line');
      rethrow;
    }
  }

  Future<void> before() async {
    await start();
    await step('IMPORT', () async {
      await tap('Импортировать seed-фразу');
      await fill(find.byType(TextField).first, phoneTestPhrase);
      await tap('Найти средства');
      // Nothing is on this phrase, so the search is over at once online and
      // «Пропустить поиск» may never be seen.
      await tap('Сохранить на этом телефоне', 420);
      for (final index in [0, 1]) {
        await fill(find.byType(EditableText).at(index), earlierPin);
      }
      await tap('Импортировать кошелёк');
      await tap('Пока без биометрии', 480);
    });
    await step('LOCKED_OUT', () async {
      await lock();
      // What the report found: the keypad cannot type this PIN.
      final digits = earlierPin.replaceAll(RegExp(r'\D'), '');
      await keypad(digits);
      if (digits.length >= 4) {
        await tap('Разблокировать');
        await wait(find.text('Неверный PIN.'), 420);
      }
      await wait(find.text('Кошелёк заблокирован'));
    });
  }

  Future<void> changePin() async {
    await start();
    await step('SAME_WALLET', () async {
      await tap('Получить');
      final address = PhraseKeys.deriveSync(phoneTestPhrase).ethereumAddress!;
      await wait(find.text(address));
      await tap('Закрыть');
    });
    await step('CHANGE_PIN', () async {
      await lock();
      await tap('PIN с буквами или длиннее 12 цифр');
      await fill(find.byType(TextField).last, '${earlierPin}9');
      await tap('Продолжить');
      await wait(find.text('Неверный PIN.'), 420);
      await fill(find.byType(TextField).last, earlierPin);
      await tap('Продолжить');
      await wait(find.text('Новый PIN'), 420);
      for (final refused in ['123', '1234567890123', '12a4']) {
        await newPin(refused);
        await wait(find.textContaining('PIN — от 4 до 12 цифр'), 10);
      }
      await newPin(_newPin);
      await wait(find.text('PIN изменён'), 420);
      await tap('Продолжить');
      await wait(find.text('Настройки'), 420);
    });
    await step('NEW_PIN_UNLOCKS', () async {
      await lock();
      await unlock();
      // The next start asks for the PIN.
      await tap('Настройки');
      await tap('Запрашивать PIN при открытии');
    });
    await step('TWO_TON_WALLETS', () async {
      await tap('Кошелёк');
      await tap('Ethereum Mainnet');
      await tap('TON');
      await tapOn(find.textContaining('· ключ TON ·'));
      await tapOn(find.textContaining('· SLIP-10 ·'));
      await wait(find.textContaining('· SLIP-10 ·'));
      await tapOn(find.byType(BackButton));
    });
    await step('CHOOSE_SEPOLIA', () async {
      await tap('Ethereum Mainnet');
      await tap('Тестовая сеть Sepolia');
      await wait(find.text('Тестовая сеть Sepolia'));
      // Answered, or given up, before the restart.
      await wait(find.text('SepoliaETH'), 180);
    });
    await store.write(_stepKey, 'network');
  }

  Future<void> networks() async {
    Logger.addLogListener(_reownEvent);
    await start();
    await step('PIN_AFTER_RESTART', () async {
      await wait(find.text('Кошелёк заблокирован'));
      await tap('PIN с буквами или длиннее 12 цифр');
      await fill(find.byType(TextField).last, earlierPin);
      await tap('Продолжить');
      await wait(find.text('Неверный PIN.'), 420);
      await tap('Отмена');
      await unlock();
    });
    await step('SEPOLIA_OFFLINE', () async {
      await wait(find.text('Тестовая сеть Sepolia'));
      await wait(find.text('Данные из локального кэша — сеть недоступна'), 240);
      require(find.text('Ethereum Mainnet').evaluate().isEmpty);
    });
    final rejected = 'wc:${'a' * 64}@2?relay-protocol=irn&symKey=${'b' * 64}';
    await step('RELAY_OFFLINE', () async {
      await tap('Связи');
      await wait(find.text('WalletConnect без связи'), 120);
      await pasteUri(previous: '', next: rejected);
      await tap('Подключить');
      await wait(find.textContaining('ещё не подключился к сети'), 60);
    });
    await step('RELAY_BACK', () async {
      mark('NEED', 'ONLINE_1');
      await relayReady();
    });
    await step('RELAY_DROP', () async {
      mark('NEED', 'OFFLINE');
      await wait(find.text('WalletConnect без связи'), 120);
    });
    await step('RELAY_BACK_AGAIN', () async {
      mark('NEED', 'ONLINE_2');
      await relayReady();
    });
    await step('NEW_URI', () async {
      final uri = (await peer('pair'))['uri'] as String;
      _topic = Uri.parse(uri).path.split('@').first;
      await pasteUri(previous: rejected, next: uri);
      await tap('Подключить');
      await proposal();
      await tap('Одобрить');
      final message = (await peer('request'))['message'] as String;
      await wait(find.textContaining(message));
      await tap('Одобрить и подписать');
      await keypad(_newPin);
      await tap('Подтвердить');
      await tap('Продолжить', 420);
      await peer('done');
    });
  }

  // Invoke the same actions as the field's context menu. TestTextInput and
  // a connected Android IME must not compete to replace the previous link.
  Future<void> pasteUri({
    required String previous,
    required String next,
  }) async {
    final field = find.widgetWithText(TextField, 'wc: URI');
    await tapOn(field);
    final state = t.state<EditableTextState>(
      find.descendant(of: field, matching: find.byType(EditableText)),
    );
    state.requestKeyboard();
    await pump(500);
    require(state.widget.focusNode.hasFocus);
    require(state.textEditingValue.text == previous && previous != next);
    try {
      await Clipboard.setData(ClipboardData(text: next));
      require((await Clipboard.getData(Clipboard.kTextPlain))?.text == next);
      if (previous.isNotEmpty) {
        state.selectAll(SelectionChangedCause.toolbar);
        await pump(300);
        require(
          state.textEditingValue.selection.textInside(previous) == previous,
        );
      }
      await state.pasteText(SelectionChangedCause.toolbar);
      await pump(500);
      require(state.textEditingValue.text == next);
      state.widget.focusNode.unfocus();
      await pump(1000);
      require(t.widget<TextField>(field).controller!.text == next);
      mark('PASS', previous.isEmpty ? 'PASTED_OFFLINE' : 'REPLACED_URI');
    } finally {
      // Only a disposable URI ever reaches this isolated emulator's clipboard.
      await Clipboard.setData(const ClipboardData(text: ''));
    }
  }

  Future<void> start() async {
    await t.pumpWidget(app);
    await pump(1000);
  }

  Future<void> lock() async {
    await tap('Настройки');
    await tap('Заблокировать снова');
    await wait(find.text('Кошелёк заблокирован'));
  }

  Future<void> unlock() async {
    await keypad(_newPin);
    await tap('Разблокировать');
    await wait(find.text('Настройки'), 420);
  }

  Future<void> newPin(String pin) async {
    final fields = find.byType(TextField);
    await fill(fields.at(fields.evaluate().length - 2), pin);
    await fill(fields.last, pin);
    await tap('Сменить PIN');
  }

  /// The link comes back by itself or on the retry the app offers.
  Future<void> relayReady() async {
    final deadline = DateTime.now().add(const Duration(minutes: 3));
    final retry = find.text('Подключиться снова');
    while (find.text('WalletConnect доступен').evaluate().isEmpty) {
      require(DateTime.now().isBefore(deadline));
      if (retry.evaluate().isNotEmpty) {
        try {
          await tapOn(retry);
        } catch (_) {
          // The link came back by itself and took the button away.
        }
      }
      await pump(3000);
    }
  }

  /// Waits for the dApp's proposal and names what the screen shows until then.
  Future<void> proposal() async {
    final deadline = DateTime.now().add(const Duration(minutes: 2));
    final error = find.byWidgetPredicate(
      (widget) => '${widget.runtimeType}' == '_ErrorBanner',
    );
    var seen = '';
    while (find.text('QA170').evaluate().isEmpty) {
      require(DateTime.now().isBefore(deadline));
      final now = [
        for (final (id, finder) in [
          ('LINK_UP', find.text('WalletConnect доступен')),
          ('LINK_DOWN', find.text('WalletConnect без связи')),
          ('BUSY', find.byType(LinearProgressIndicator)),
          ('ERROR', error),
        ])
          if (finder.evaluate().isNotEmpty) id,
      ].join('_');
      if (now != seen) mark('CHECK', 'WAITING_$now');
      seen = now;
      await pump(500);
    }
  }

  /// What Reown reports about its link and messages. Only these names and the
  /// kind of an error are printed: the messages carry topics and keys.
  static final _reownEvents = {
    RegExp(r': Connected to relay'): 'LINK_OPEN',
    RegExp(r'Handling relay close, code: (\w+)'): 'LINK_CLOSED',
    RegExp(r'Disconnecting from relay'): 'DISCONNECT',
    RegExp(r'_connect (error|timeout)'): 'CONNECT_FAILED',
    RegExp(r'\] subscribe, '): 'SUBSCRIBE',
    RegExp(r'_onSubscribe: Topic'): 'SUBSCRIBE_FAILED',
    RegExp(r'_onSubscribe, topic'): 'SUBSCRIBED',
    RegExp(r'Resubscribe to pairing'): 'RESUBSCRIBE',
    RegExp(r'_handleSubscription'): 'MESSAGE',
    RegExp(r'Ignoring Message'): 'MESSAGE_IGNORED',
    RegExp(r'_onSessionProposeRequest'): 'PROPOSAL',
    RegExp(r'Connectivity changed'): 'CONNECTIVITY',
    RegExp(r'fetching public error'): 'VERIFY_KEY_FAILED',
    RegExp(r'resolve error'): 'VERIFY_FAILED',
  };

  void _reownEvent(LogEvent event) {
    final text = '${event.message}';
    for (final MapEntry(key: pattern, value: name) in _reownEvents.entries) {
      final match = pattern.firstMatch(text);
      if (match == null) continue;
      final code = switch (name) {
        'LINK_CLOSED' => '_${match.group(1)}',
        'SUBSCRIBE' || 'SUBSCRIBED' || 'RESUBSCRIBE' when _topic != null =>
          text.contains(_topic!) ? '_DAPP_TOPIC' : '_OTHER_TOPIC',
        _ => '',
      };
      final kind = name.endsWith('FAILED')
          ? '_${RegExp(r'\w*(Exception|Error|Bad state)').firstMatch(text)?.group(0)?.replaceAll(' ', '') ?? 'OTHER'}'
          : '';
      mark('CHECK', 'REOWN_$name$code$kind');
      return;
    }
    if (event.level.value >= Level.error.value) {
      final source = RegExp(r'^\[(\w+)\]').firstMatch(text)?.group(1);
      mark('CHECK', 'REOWN_ERROR_IN_${source ?? 'OTHER'}');
    }
  }

  /// Waits for the dApp on the runner to reach [state].
  Future<Map<String, dynamic>> peer(String state) async {
    final deadline = DateTime.now().add(const Duration(minutes: 3));
    while (DateTime.now().isBefore(deadline)) {
      final response = await http.get(
        Uri.parse('http://127.0.0.1:18374/check'),
      );
      final answer = jsonDecode(response.body) as Map<String, dynamic>;
      require(answer['state'] != 'failed');
      if (answer['state'] == state) return answer;
      await pump(500);
    }
    throw StateError(stage);
  }

  Future<void> keypad(String pin) async {
    for (final digit in pin.split('')) {
      await tapOn(find.byKey(ValueKey<String>('pin-key-$digit')));
    }
  }

  Future<void> tap(String text, [int seconds = 90]) =>
      tapOn(find.text(text), seconds);

  Future<void> tapOn(Finder finder, [int seconds = 90]) async {
    await wait(finder, seconds);
    await t.ensureVisible(finder.last);
    await pump(300);
    await t.tap(finder.last);
    await pump(500);
  }

  Future<void> fill(Finder finder, String text) async {
    await wait(finder);
    await t.ensureVisible(finder);
    await t.enterText(finder, text);
    // IntegrationTestWidgetsFlutterBinding does not register TestTextInput.
    FocusManager.instance.primaryFocus?.unfocus();
    await pump(500);
  }

  Future<void> wait(Finder finder, [int seconds = 90]) async {
    final deadline = DateTime.now().add(Duration(seconds: seconds));
    while (finder.evaluate().isEmpty) {
      require(DateTime.now().isBefore(deadline));
      await pump(200);
    }
  }

  Future<void> pump(int milliseconds) async {
    for (var passed = 0; passed < milliseconds; passed += 100) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  void require(bool condition) {
    if (!condition) throw StateError(stage);
  }
}
