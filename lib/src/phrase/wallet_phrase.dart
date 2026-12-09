import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:bip39/bip39.dart' as bip39;
import 'package:blockchain_utils/blockchain_utils.dart' hide hex;
import 'package:convert/convert.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// How a phrase reads as a TON mnemonic.
enum TonPhraseKind {
  /// Not 24 known words, or not a TON phrase.
  none,

  /// A TON phrase without a password: the native TON scheme applies.
  basic,

  /// A TON phrase made with a TON password, which the wallet does not take.
  needsPassword,
}

/// A word outside the BIP-39 English list, with the list words it may be.
final class PhraseWordHint {
  const PhraseWordHint({
    required this.index,
    required this.word,
    required this.suggestions,
  });

  /// Zero-based position in the phrase.
  final int index;
  final String word;
  final List<String> suggestions;
}

/// What a phrase is, each reading checked on its own: a phrase can be valid
/// BIP-39 and TON at once, and the interface decides what to ask.
final class PhraseAnalysis {
  const PhraseAnalysis({
    required this.words,
    required this.unknownWords,
    required this.bip39,
    required this.ton,
    required this.electrum,
  });

  final List<String> words;
  final List<PhraseWordHint> unknownWords;

  /// Known words, a BIP-39 length and a valid checksum.
  final bool bip39;
  final TonPhraseKind ton;

  /// An Electrum seed (old or new format); the wallet does not derive these.
  final bool electrum;

  /// The wallet can derive keys from it: BIP-39 or a TON phrase without a
  /// password.
  bool get usable => bip39 || ton == TonPhraseKind.basic;
}

/// Wallet phrases: normalising, recognising and generating them.
abstract final class WalletPhrase {
  /// A new phrase: 24 words, so the card and native TON wallets take it.
  static const int generatedWordCount = 24;
  static const List<int> bip39WordCounts = <int>[12, 15, 18, 21, 24];
  static const int tonWordCount = 24;

  /// The BIP-39 English list; TON phrases use the same words.
  static final List<String> wordList = List.unmodifiable(
    Bip39Languages.english.wordList,
  );

  static final Set<String> _words = wordList.toSet();

  /// Lower case, NFKD (as BIP-39 seeds it), single spaces.
  /// The BIP-39 seed of [phrase] with the optional BIP-39 [passphrase],
  /// both NFKD-normalized as BIP-39 asks. The caller clears it.
  static Uint8List bip39Seed(String phrase, {String passphrase = ''}) => bip39
      .mnemonicToSeed(normalize(phrase), passphrase: unorm.nfkd(passphrase));

  static String normalize(String phrase) => unorm
      .nfkd(phrase)
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((word) => word.isNotEmpty)
      .join(' ');

  static PhraseAnalysis analyze(String phrase) {
    final normalized = normalize(phrase);
    final words = normalized.isEmpty
        ? const <String>[]
        : List<String>.unmodifiable(normalized.split(' '));
    final unknown = <PhraseWordHint>[
      for (var i = 0; i < words.length; i++)
        if (!_words.contains(words[i]))
          PhraseWordHint(
            index: i,
            word: words[i],
            suggestions: suggestionsFor(words[i]),
          ),
    ];
    final known = words.isNotEmpty && unknown.isEmpty;
    return PhraseAnalysis(
      words: words,
      unknownWords: List.unmodifiable(unknown),
      bip39:
          known &&
          bip39WordCounts.contains(words.length) &&
          bip39.validateMnemonic(normalized),
      ton: known && words.length == tonWordCount
          ? tonKind(normalized)
          : TonPhraseKind.none,
      electrum: words.isNotEmpty && _isElectrum(normalized),
    );
  }

  /// Up to five list words a mistyped [word] may be: the same first four
  /// letters (unique in the BIP-39 list), then one edit away.
  static List<String> suggestionsFor(String word, {int limit = 5}) {
    if (word.isEmpty) return const <String>[];
    final prefix = word.length > 4 ? word.substring(0, 4) : word;
    final result = <String>[
      for (final candidate in wordList)
        if (candidate.startsWith(prefix)) candidate,
    ];
    for (final candidate in wordList) {
      if (result.length >= limit) break;
      if (!result.contains(candidate) && _oneEditApart(word, candidate)) {
        result.add(candidate);
      }
    }
    return List.unmodifiable(result.take(limit));
  }

  /// The TON reading of a normalised phrase of known words, as `ton-crypto`
  /// checks it: entropy = HMAC-SHA512(phrase, password), then a version byte
  /// from PBKDF2 over it.
  static TonPhraseKind tonKind(String normalized) {
    final entropy = QuickCrypto.hmacSha512Hash(
      utf8.encode(normalized),
      const <int>[],
    );
    if (TonEntropyGeneratorUtils.isBasicSeed(entropy)) {
      return TonPhraseKind.basic;
    }
    return TonEntropyGeneratorUtils.isPasswordSeed(entropy)
        ? TonPhraseKind.needsPassword
        : TonPhraseKind.none;
  }

  /// A new [generatedWordCount]-word phrase valid for BIP-39 and for TON
  /// without a password; about one random phrase in 256 qualifies.
  static Future<String> generate() =>
      Isolate.run(() => generateWith(Random.secure()));

  /// [generate] on the calling isolate, with [random].
  static String generateWith(Random random) {
    while (true) {
      final entropy = List<int>.generate(32, (_) => random.nextInt(256));
      final phrase = bip39.entropyToMnemonic(hex.encode(entropy));
      if (tonKind(phrase) == TonPhraseKind.basic) return phrase;
    }
  }

  // Electrum's new seeds carry their version in HMAC-SHA512("Seed version",
  // phrase): standard, segwit, 2FA, 2FA segwit. Old seeds use their own list.
  static const List<String> _electrumPrefixes = <String>[
    '01',
    '100',
    '101',
    '102',
  ];

  static bool _isElectrum(String normalized) {
    final version = hex.encode(
      QuickCrypto.hmacSha512Hash(
        utf8.encode('Seed version'),
        utf8.encode(normalized),
      ),
    );
    if (_electrumPrefixes.any(version.startsWith)) return true;
    try {
      return ElectrumV1MnemonicValidator().isValid(
        Mnemonic.fromString(normalized),
      );
    } catch (_) {
      return false;
    }
  }

  /// One insertion, deletion, substitution or swap of neighbours.
  static bool _oneEditApart(String a, String b) {
    if (a.length == b.length) {
      final diff = <int>[
        for (var i = 0; i < a.length; i++)
          if (a[i] != b[i]) i,
      ];
      return diff.length == 1 ||
          (diff.length == 2 &&
              diff[1] == diff[0] + 1 &&
              a[diff[0]] == b[diff[1]] &&
              a[diff[1]] == b[diff[0]]);
    }
    final (long, short) = a.length > b.length ? (a, b) : (b, a);
    if (long.length - short.length != 1) return false;
    for (var i = 0; i < long.length; i++) {
      if (long.substring(0, i) + long.substring(i + 1) == short) return true;
    }
    return false;
  }
}
