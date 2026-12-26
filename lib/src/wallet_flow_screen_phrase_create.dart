part of 'wallet_flow_screen.dart';

enum _CreateStep { intro, show, check, where, phonePin }

/// «Создать кошелёк»: a new 24-word phrase (and, under «Дополнительно», a
/// BIP-39 passphrase) → its words, shown once → three of them typed back by
/// number → this phone (a PIN) or a card (its PIN and a tap), as for an
/// entered phrase. A new phrase has nothing to search for.
class _PhraseCreateStage extends StatefulWidget {
  const _PhraseCreateStage({required this.controller});

  final WalletFlowController controller;

  @override
  State<_PhraseCreateStage> createState() => _PhraseCreateStageState();
}

class _PhraseCreateStageState extends State<_PhraseCreateStage> {
  static const int _checkedWords = 3;

  final _passphrase = TextEditingController();
  final _passphraseConfirm = TextEditingController();
  final _random = Random.secure();

  _CreateStep _step = _CreateStep.intro;
  bool _generating = false;
  String? _phrase;
  String _savedPassphrase = '';
  Future<PhraseKeys>? _keys;

  /// The checked positions (from 0) and what the user typed for each.
  Map<int, TextEditingController> _checks = {};
  String? _localError;
  Object? _error;

  WalletFlowController get _controller => widget.controller;

  List<String> get _words => _phrase?.split(' ') ?? const [];

  /// A passphrase protects every key only if TON's key uses it too: the TON
  /// scheme ignores BIP-39 passphrases, so with one the TON key is SLIP-10's
  /// (docs/JOURNAL.md 2026-12-09).
  TonKeyScheme get _tonScheme =>
      _savedPassphrase.isEmpty ? TonKeyScheme.native : TonKeyScheme.slip10;

  @override
  void dispose() {
    _phrase = null;
    _passphrase.dispose();
    _passphraseConfirm.dispose();
    _disposeChecks();
    super.dispose();
  }

  void _disposeChecks() {
    for (final field in _checks.values) {
      field.dispose();
    }
    _checks = {};
  }

  Future<void> _generate() async {
    final l10n = AppLocalizations.of(context);
    if (_passphrase.text != _passphraseConfirm.text) {
      setState(() => _localError = l10n.passphraseMismatch);
      return;
    }
    setState(() {
      _generating = true;
      _localError = null;
      _error = null;
    });
    try {
      final phrase = await WalletFlowController.generatePhrase();
      if (!mounted) return;
      final passphrase = _passphrase.text;
      // Derived while the words are being written down.
      final keys = WalletFlowController.derivePhraseKeys(phrase, passphrase)
        ..ignore();
      setState(() {
        _phrase = phrase;
        _savedPassphrase = passphrase;
        _keys = keys;
        _step = _CreateStep.show;
      });
    } catch (failure) {
      if (mounted) setState(() => _error = failure);
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  void _startCheck() {
    final positions = <int>{};
    while (positions.length < _checkedWords) {
      positions.add(_random.nextInt(_words.length));
    }
    _disposeChecks();
    setState(() {
      _checks = {
        for (final position in positions.toList()..sort())
          position: TextEditingController(),
      };
      _localError = null;
      _step = _CreateStep.check;
    });
  }

  void _check() {
    final words = _words;
    final matches = _checks.entries.every(
      (entry) => WalletPhrase.normalize(entry.value.text) == words[entry.key],
    );
    if (!matches) {
      setState(
        () => _localError = AppLocalizations.of(context).phraseCheckWrong,
      );
      return;
    }
    setState(() {
      _localError = null;
      _step = _controller.phraseOnCard || !_controller.phraseOnPhone
          ? _CreateStep.where
          : _CreateStep.phonePin;
    });
  }

  Future<void> _saveOnPhone({required String pin}) async {
    final phrase = _phrase;
    final keys = _keys;
    if (phrase == null || keys == null) return;
    await _controller.savePhraseOnPhone(
      phrase: phrase,
      passphrase: _savedPassphrase,
      pin: pin,
      keys: await keys,
      tonScheme: _tonScheme,
    );
  }

  Future<void> _saveOnCard() {
    final l10n = AppLocalizations.of(context);
    return _confirmOperation(
      context,
      controller: _controller,
      reason: l10n.cardWritePinReason,
      phoneVault: null,
      biometricsOffered: false,
      run: (pin, _) async {
        final phrase = _phrase;
        final keys = _keys;
        if (phrase == null || keys == null) return;
        await _controller.savePhraseOnCard(
          phrase: phrase,
          passphrase: _savedPassphrase,
          pin: pin ?? '',
          keys: await keys,
          tonScheme: _tonScheme,
        );
      },
      successBody: () =>
          _controller.rutokenProvisioningResult ?? l10n.cardConnectSuccess,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (_step == _CreateStep.phonePin) {
      return _PinSetupStage(
        title: l10n.phrasePinTitle,
        description: l10n.phrasePinBody,
        actionLabel: l10n.createPhoneWalletAction,
        onSubmit: _saveOnPhone,
        onBack: () => setState(() => _step = _CreateStep.show),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: switch (_step) {
        _CreateStep.intro => _intro(l10n),
        _CreateStep.show => _show(l10n),
        _CreateStep.check => _checkWords(l10n),
        _CreateStep.where => _where(l10n),
        _CreateStep.phonePin => const [],
      },
    );
  }

  Widget? _errorText() => switch (_localError) {
    final String message => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        message,
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    ),
    null => null,
  };

  List<Widget> _intro(AppLocalizations l10n) => [
    _SectionTitle(l10n.phraseCreateTitle),
    const SizedBox(height: 12),
    Text(l10n.phraseCreateBody),
    const SizedBox(height: 8),
    ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 8),
      title: Text(l10n.phraseAdvanced),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.phraseCreatePassphraseHint),
        const SizedBox(height: 12),
        TextField(
          controller: _passphrase,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: l10n.passphraseOptional,
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _passphraseConfirm,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: l10n.passphraseConfirm,
            border: const OutlineInputBorder(),
          ),
        ),
      ],
    ),
    ?_errorText(),
    if (_error case final Object failure) ...[
      const SizedBox(height: 12),
      _ErrorBanner(message: describeError(l10n, failure)),
    ],
    const SizedBox(height: 20),
    if (_generating) ...[
      Text(l10n.phraseCreating),
      const SizedBox(height: 12),
      const LinearProgressIndicator(),
    ] else
      Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          FilledButton(
            onPressed: _generate,
            child: Text(l10n.phraseCreateAction),
          ),
          TextButton(
            onPressed: _controller.leaveCardSetup,
            child: Text(l10n.actionBack),
          ),
        ],
      ),
  ];

  List<Widget> _show(AppLocalizations l10n) {
    final theme = Theme.of(context);
    final words = _words;
    return [
      _SectionTitle(l10n.phraseShowTitle),
      const SizedBox(height: 12),
      Text(l10n.phraseShowBody),
      const SizedBox(height: 20),
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (index, word) in words.indexed)
              SizedBox(
                width: 136,
                child: Row(
                  children: [
                    SizedBox(
                      width: 28,
                      child: Text(
                        '${index + 1}',
                        textAlign: TextAlign.end,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        word,
                        key: ValueKey('phrase-word-$index'),
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
      if (_savedPassphrase.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text(l10n.phrasePassphraseTitle, style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(
          _savedPassphrase,
          key: const ValueKey('phrase-passphrase'),
          style: theme.textTheme.titleMedium,
        ),
      ],
      const SizedBox(height: 20),
      Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          FilledButton(
            onPressed: _startCheck,
            child: Text(l10n.phraseWrittenAction),
          ),
          TextButton(
            onPressed: () => setState(() => _step = _CreateStep.intro),
            child: Text(l10n.actionBack),
          ),
        ],
      ),
    ];
  }

  List<Widget> _checkWords(AppLocalizations l10n) => [
    _SectionTitle(l10n.phraseCheckTitle),
    const SizedBox(height: 12),
    Text(l10n.phraseCheckBody),
    const SizedBox(height: 20),
    for (final MapEntry(key: position, value: field) in _checks.entries) ...[
      TextField(
        key: ValueKey('phrase-check-$position'),
        controller: field,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: l10n.phraseCheckWord(position + 1),
          border: const OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 12),
    ],
    ?_errorText(),
    const SizedBox(height: 8),
    Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        FilledButton(onPressed: _check, child: Text(l10n.phraseCheckAction)),
        TextButton(
          onPressed: () => setState(() {
            _localError = null;
            _step = _CreateStep.show;
          }),
          child: Text(l10n.phraseShowAgain),
        ),
      ],
    ),
  ];

  List<Widget> _where(AppLocalizations l10n) => [
    _SectionTitle(l10n.phraseWhereTitle),
    const SizedBox(height: 12),
    Text(l10n.phraseWhereBody),
    const SizedBox(height: 20),
    Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        if (_controller.phraseOnPhone)
          FilledButton(
            onPressed: () => setState(() => _step = _CreateStep.phonePin),
            child: Text(l10n.phraseSaveOnPhone),
          ),
        if (_controller.phraseOnCard)
          OutlinedButton.icon(
            onPressed: _saveOnCard,
            icon: const Icon(Icons.nfc),
            label: Text(l10n.phraseSaveOnCard),
          ),
        TextButton(
          onPressed: () => setState(() => _step = _CreateStep.show),
          child: Text(l10n.actionBack),
        ),
      ],
    ),
  ];
}
