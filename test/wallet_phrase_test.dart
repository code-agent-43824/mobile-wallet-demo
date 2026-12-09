import 'dart:math';

import 'package:bip39/bip39.dart' as bip39;
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/phrase/wallet_phrase.dart';

// Expected readings were checked with independent code (2026-12-09): embit
// for BIP-39, Python hashlib for TON's HMAC/PBKDF2 checks and Electrum's
// "Seed version" HMAC.
const _abandonAbout =
    'abandon abandon abandon abandon abandon abandon '
    'abandon abandon abandon abandon abandon about';

// Random words that happen to be a TON phrase but fail the BIP-39 checksum.
const _tonOnly =
    'skate achieve plate stereo noise scrub aspect online winter figure beef '
    'prison crunch release expire senior record twenty federal turn bone junk '
    'kick gun';

// Random words that TON reads as a phrase made with a TON password.
const _tonPassword =
    'slice mixed sight manual climb flower disagree adapt produce arrange '
    'mandate tilt vanish type casual few kind dress butter wait essence box '
    'dinner limit';

// Electrum's own test seeds: standard and segwit.
const _electrumStandard =
    'cycle rocket west magnet parrot shuffle foot correct salt library feed '
    'song';
const _electrumSegwit =
    'bitter grass shiver impose acquire brush forget axis eager alone wine '
    'silver';

void main() {
  test('normalises case, spacing and NFKD', () {
    expect(
      WalletPhrase.normalize('  Abandon\tABOUT \n zoo  '),
      'abandon about zoo',
    );
    expect(WalletPhrase.normalize('Ｚｏｏ'), 'zoo');
  });

  test('a 12-word BIP-39 phrase is BIP-39 only', () {
    final analysis = WalletPhrase.analyze(_abandonAbout.toUpperCase());
    expect(analysis.words, hasLength(12));
    expect(analysis.unknownWords, isEmpty);
    expect(analysis.bip39, isTrue);
    expect(analysis.ton, TonPhraseKind.none);
    expect(analysis.electrum, isFalse);
    expect(analysis.usable, isTrue);
  });

  test('a bad checksum is not BIP-39', () {
    final analysis = WalletPhrase.analyze(List.filled(12, 'abandon').join(' '));
    expect(analysis.unknownWords, isEmpty);
    expect(analysis.bip39, isFalse);
    expect(analysis.usable, isFalse);
  });

  test('a TON phrase without a password is TON only', () {
    final analysis = WalletPhrase.analyze(_tonOnly);
    expect(analysis.bip39, isFalse);
    expect(analysis.ton, TonPhraseKind.basic);
    expect(analysis.usable, isTrue);
  });

  test('a TON phrase that needs a TON password is not usable', () {
    final analysis = WalletPhrase.analyze(_tonPassword);
    expect(analysis.bip39, isFalse);
    expect(analysis.ton, TonPhraseKind.needsPassword);
    expect(analysis.usable, isFalse);
  });

  test('TON is read only from 24 words', () {
    final words = _tonOnly.split(' ');
    expect(
      WalletPhrase.analyze(words.take(23).join(' ')).ton,
      TonPhraseKind.none,
    );
  });

  test('Electrum seeds are recognised and not usable', () {
    for (final phrase in [_electrumStandard, _electrumSegwit]) {
      final analysis = WalletPhrase.analyze(phrase);
      expect(analysis.electrum, isTrue, reason: phrase);
      expect(analysis.bip39, isFalse, reason: phrase);
      expect(analysis.usable, isFalse, reason: phrase);
    }
  });

  test('unknown words come with suggestions and block every reading', () {
    final analysis = WalletPhrase.analyze(
      _abandonAbout.replaceFirst('about', 'abuot'),
    );
    expect(analysis.unknownWords, hasLength(1));
    final hint = analysis.unknownWords.single;
    expect(hint.index, 11);
    expect(hint.word, 'abuot');
    expect(hint.suggestions, contains('about'));
    expect(analysis.bip39, isFalse);
    expect(analysis.usable, isFalse);
  });

  test('suggestions: the first four letters, then one edit away', () {
    expect(WalletPhrase.suggestionsFor('abando'), ['abandon']);
    expect(WalletPhrase.suggestionsFor('zo'), ['zone', 'zoo']);
    expect(WalletPhrase.suggestionsFor('wlak'), contains('walk'));
    expect(WalletPhrase.suggestionsFor('qqqqqq'), isEmpty);
    expect(WalletPhrase.suggestionsFor('a').length, 5);
  });

  test('an empty phrase is nothing', () {
    final analysis = WalletPhrase.analyze('   ');
    expect(analysis.words, isEmpty);
    expect(analysis.usable, isFalse);
    expect(analysis.electrum, isFalse);
  });

  test('generated phrases are 24 words valid for BIP-39 and TON', () {
    final random = Random(7);
    for (var i = 0; i < 3; i++) {
      final phrase = WalletPhrase.generateWith(random);
      final analysis = WalletPhrase.analyze(phrase);
      expect(analysis.words, hasLength(WalletPhrase.generatedWordCount));
      expect(analysis.bip39, isTrue);
      expect(analysis.ton, TonPhraseKind.basic);
      expect(bip39.validateMnemonic(phrase), isTrue);
    }
  });

  test('generate runs in an isolate with a secure random source', () async {
    final phrase = await WalletPhrase.generate();
    final analysis = WalletPhrase.analyze(phrase);
    expect(analysis.bip39 && analysis.ton == TonPhraseKind.basic, isTrue);
  });
}
