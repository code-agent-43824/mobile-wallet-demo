part of 'wallet_flow_screen.dart';

enum _PhraseStep { enter, searching, found, phonePin }

/// «У меня есть фраза»: the phrase (and, under «Дополнительно», its BIP-39
/// passphrase) → the search for its funds on the selected networks → what
/// was found, with the TON question when the phrase allows
/// both schemes and the chain does not settle it → this phone (a PIN) or a
/// card (its PIN and a tap). One flow for both, so the user decides where
/// the keys live after seeing what the phrase holds.
class _PhraseImportStage extends StatefulWidget {
  const _PhraseImportStage({
    required this.controller,
    required this.ethereum,
    required this.chainData,
    this.bitcoinClient,
    this.tonClient,
  });

  final WalletFlowController controller;
  final BlockchainProvider ethereum;

  /// Holds the Ethereum network choice.
  final ChainDataController chainData;
  final BitcoinExplorerClient? bitcoinClient;
  final TonCenterClient? tonClient;

  @override
  State<_PhraseImportStage> createState() => _PhraseImportStageState();
}

class _PhraseImportStageState extends State<_PhraseImportStage> {
  final _phrase = TextEditingController();
  final _passphrase = TextEditingController();
  late final BitcoinExplorerClient _bitcoin =
      widget.bitcoinClient ?? BitcoinExplorerClient();
  late final TonCenterClient _ton = widget.tonClient ?? TonCenterClient();
  late final PhraseDiscoverer _discoverer = PhraseDiscoverer(
    bitcoin: _bitcoin,
    ton: _ton,
    ethereum: widget.ethereum,
  );

  PhraseAnalysis _analysis = WalletPhrase.analyze('');
  _PhraseStep _step = _PhraseStep.enter;
  bool _showPassphrase = false;
  BitcoinChain _chain = BitcoinChainPreference.defaultChain;
  TonNetwork _network = TonNetworkPreference.defaultNetwork;

  /// A network choice being read or saved: a search must not start on
  /// another one.
  bool _choosingNetwork = true;
  PhraseKeys? _keys;
  PhraseDiscovery? _discovery;
  TonKeyScheme? _tonScheme;
  Object? _error;

  /// Counts searches, so a skipped or abandoned one lands nowhere.
  int _search = 0;

  WalletFlowController get _controller => widget.controller;
  EvmNetwork get _ethereumNetwork => widget.chainData.selectedNetwork;

  @override
  void initState() {
    super.initState();
    _phrase.addListener(_analyze);
    unawaited(
      _chooseNetwork(() async {
        final (chain, network) = await _controller.phraseSearchNetworks();
        _chain = chain;
        _network = network;
      }),
    );
  }

  /// Runs one read or save of the network choices; what fails is shown and
  /// leaves the networks as they were.
  Future<void> _chooseNetwork(Future<void> Function() action) async {
    setState(() {
      _choosingNetwork = true;
      _error = null;
    });
    try {
      await action();
    } catch (failure) {
      _error = failure;
    }
    if (mounted) setState(() => _choosingNetwork = false);
  }

  @override
  void dispose() {
    _search++;
    _phrase.dispose();
    _passphrase.dispose();
    if (widget.bitcoinClient == null) _bitcoin.close();
    if (widget.tonClient == null) _ton.close();
    super.dispose();
  }

  void _analyze() {
    final analysis = WalletPhrase.analyze(_phrase.text);
    if (analysis.words.join(' ') == _analysis.words.join(' ')) return;
    setState(() => _analysis = analysis);
  }

  void _replaceWord(int index, String word) {
    final words = List.of(_analysis.words)..[index] = word;
    _phrase.text = words.join(' ');
  }

  Future<void> _find() async {
    final search = ++_search;
    setState(() {
      _step = _PhraseStep.searching;
      _error = null;
      _keys = null;
      _discovery = null;
    });
    try {
      final keys = await WalletFlowController.derivePhraseKeys(
        _phrase.text,
        _passphrase.text,
      );
      if (!mounted || search != _search) return;
      setState(() => _keys = keys);
      final discovery = await _discoverer.discover(
        keys,
        bitcoinChain: _chain,
        tonNetwork: _network,
        ethereumNetwork: _ethereumNetwork,
      );
      if (!mounted || search != _search) return;
      _show(discovery);
    } catch (failure) {
      if (!mounted || search != _search) return;
      setState(() {
        _step = _PhraseStep.enter;
        _error = failure;
      });
    }
  }

  /// Leaves the search; the pages look for funds when they open.
  void _skip() {
    _search++;
    _show(null);
  }

  void _show(PhraseDiscovery? discovery) {
    final keys = _keys!;
    setState(() {
      _discovery = discovery;
      _tonScheme = keys.tonPublicKeys.isEmpty
          ? null
          : discovery?.tonDefaultScheme ??
                PhraseKeys.defaultTonScheme(keys.analysis);
      _step = _PhraseStep.found;
    });
  }

  /// Both TON schemes are possible and nothing on the chain picks one.
  bool get _tonQuestion =>
      (_keys?.tonPublicKeys.length ?? 0) > 1 &&
      (_discovery?.tonSchemesFound.length ?? 0) != 1;

  Future<void> _saveOnPhone({required String pin}) =>
      _controller.savePhraseOnPhone(
        phrase: _phrase.text,
        passphrase: _passphrase.text,
        pin: pin,
        keys: _keys!,
        discovery: _discovery,
        tonScheme: _tonScheme,
      );

  Future<void> _saveOnCard() {
    final l10n = AppLocalizations.of(context);
    return _confirmOperation(
      context,
      controller: _controller,
      reason: l10n.cardWritePinReason,
      phoneVault: null,
      biometricsOffered: false,
      run: (pin, _) => _controller.savePhraseOnCard(
        phrase: _phrase.text,
        passphrase: _passphrase.text,
        pin: pin ?? '',
        keys: _keys!,
        discovery: _discovery,
        tonScheme: _tonScheme,
      ),
      successBody: () =>
          _controller.rutokenProvisioningResult ?? l10n.cardConnectSuccess,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (_step == _PhraseStep.phonePin) {
      return _PinSetupStage(
        title: l10n.phrasePinTitle,
        description: l10n.phrasePinBody,
        actionLabel: l10n.importWalletAction,
        onSubmit: _saveOnPhone,
        onBack: () => setState(() => _step = _PhraseStep.found),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: switch (_step) {
        _PhraseStep.enter => _enter(l10n),
        _PhraseStep.searching => _searching(l10n),
        _PhraseStep.found => _found(l10n),
        _PhraseStep.phonePin => const [],
      },
    );
  }

  List<Widget> _enter(AppLocalizations l10n) => [
    _SectionTitle(l10n.phraseImportTitle),
    const SizedBox(height: 12),
    Text(l10n.phraseImportBody),
    const SizedBox(height: 20),
    TextField(
      controller: _phrase,
      minLines: 3,
      maxLines: 5,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.multiline,
      decoration: InputDecoration(
        labelText: l10n.seedPhraseLabel,
        border: const OutlineInputBorder(),
      ),
    ),
    const SizedBox(height: 8),
    ..._hints(l10n),
    ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 8),
      title: Text(l10n.phraseAdvanced),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.phrasePassphraseHint),
        const SizedBox(height: 12),
        TextField(
          controller: _passphrase,
          obscureText: !_showPassphrase,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: l10n.passphraseOptional,
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              tooltip: l10n.phraseShowPassphrase,
              icon: Icon(
                _showPassphrase ? Icons.visibility_off : Icons.visibility,
              ),
              onPressed: () =>
                  setState(() => _showPassphrase = !_showPassphrase),
            ),
          ),
        ),
      ],
    ),
    ..._networks(l10n),
    if (_error case final Object failure) ...[
      _ErrorBanner(message: describeError(l10n, failure)),
      const SizedBox(height: 12),
    ],
    const SizedBox(height: 8),
    Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        FilledButton(
          onPressed:
              !_choosingNetwork &&
                  (_analysis.bip39 || _analysis.ton == TonPhraseKind.basic)
              ? _find
              : null,
          child: Text(l10n.phraseFindFunds),
        ),
        TextButton(
          onPressed: _controller.leaveCardSetup,
          child: Text(l10n.actionBack),
        ),
      ],
    ),
  ];

  /// Where the search looks, and where the wallet opens after it.
  List<Widget> _networks(AppLocalizations l10n) {
    Widget choice<T extends Object>({
      required String label,
      required T value,
      required Map<T, String> options,
      required Future<void> Function(T) onSelected,
    }) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: DropdownButtonFormField<T>(
        // Rebuilt around every choice, so the field always shows the network
        // in use, also when the new one was not saved.
        key: ValueKey(('phrase-network', label, value, _choosingNetwork)),
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        items: [
          for (final MapEntry(key: option, value: name) in options.entries)
            DropdownMenuItem(
              value: option,
              child: Text(name, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: _choosingNetwork
            ? null
            : (selected) {
                if (selected == null || selected == value) return;
                unawaited(_chooseNetwork(() => onSelected(selected)));
              },
      ),
    );

    return [
      const SizedBox(height: 8),
      Text(
        l10n.phraseNetworksTitle,
        style: Theme.of(context).textTheme.titleSmall,
      ),
      const SizedBox(height: 4),
      Text(l10n.phraseNetworksBody),
      choice(
        label: 'Ethereum',
        value: _ethereumNetwork,
        options: {
          for (final network in EvmNetwork.values)
            network: _networkLabel(l10n, network),
        },
        onSelected: widget.chainData.selectNetwork,
      ),
      if (widget.chainData.networkPreferenceUnavailable) ...[
        const SizedBox(height: 8),
        _ErrorBanner(message: l10n.ethereumNetworkPreferenceUnavailable),
      ],
      choice(
        label: 'Bitcoin',
        value: _chain,
        options: {
          for (final chain in BitcoinChain.values)
            chain: _btcChainLabel(l10n, chain),
        },
        onSelected: (chain) async {
          await _controller.selectBitcoinNetwork(chain);
          _chain = chain;
        },
      ),
      choice(
        label: 'TON',
        value: _network,
        options: {
          for (final network in TonNetwork.values)
            network: _tonNetworkLabel(l10n, network),
        },
        onSelected: (network) async {
          await _controller.selectTonNetwork(network);
          _network = network;
        },
      ),
      const SizedBox(height: 12),
    ];
  }

  /// What the phrase reads as so far: unknown words with the list words they
  /// may be, then which chains it suits or why it does not.
  List<Widget> _hints(AppLocalizations l10n) {
    final analysis = _analysis;
    if (analysis.words.isEmpty) return const [];
    final error = Theme.of(context).colorScheme.error;
    Widget note(String text, {bool ok = false}) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            ok ? Icons.check_circle_outline : Icons.info_outline,
            size: 18,
            color: ok ? null : error,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(text)),
        ],
      ),
    );
    final count = analysis.words.length;
    final complete =
        WalletPhrase.bip39WordCounts.contains(count) ||
        count == WalletPhrase.tonWordCount;
    return [
      Text(l10n.phraseWordCount(count)),
      for (final hint in analysis.unknownWords) ...[
        note(l10n.phraseUnknownWord(hint.index + 1, hint.word)),
        if (hint.suggestions.isNotEmpty)
          Wrap(
            spacing: 8,
            children: [
              for (final suggestion in hint.suggestions)
                ActionChip(
                  label: Text(suggestion),
                  onPressed: () => _replaceWord(hint.index, suggestion),
                ),
            ],
          ),
      ],
      if (analysis.unknownWords.isEmpty && complete) ...[
        if (analysis.bip39) note(l10n.phraseSuitsBip39, ok: true),
        if (analysis.ton == TonPhraseKind.basic)
          note(l10n.phraseSuitsTon, ok: true),
        if (analysis.ton == TonPhraseKind.needsPassword)
          note(l10n.phraseTonPassword),
        if (analysis.electrum) note(l10n.phraseElectrum),
        if (!analysis.bip39 &&
            analysis.ton == TonPhraseKind.none &&
            !analysis.electrum)
          note(l10n.phraseChecksumBad),
      ],
      const SizedBox(height: 4),
    ];
  }

  List<Widget> _searching(AppLocalizations l10n) => [
    _SectionTitle(l10n.phraseSearchingTitle),
    const SizedBox(height: 16),
    const LinearProgressIndicator(),
    const SizedBox(height: 16),
    if (_keys case final keys?)
      Text(
        l10n.phraseSearching(
          [
            if (keys.ethereumAddress != null)
              _networkLabel(l10n, _ethereumNetwork),
            if (keys.bitcoinAccounts.isNotEmpty) _btcChainLabel(l10n, _chain),
            _tonNetworkLabel(l10n, _network),
          ].join(', '),
        ),
      ),
    const SizedBox(height: 12),
    if (_keys != null)
      TextButton(onPressed: _skip, child: Text(l10n.phraseSkipSearch)),
  ];

  List<Widget> _found(AppLocalizations l10n) {
    final keys = _keys!;
    final discovery = _discovery;
    final chain = _chain;
    final network = _network;
    final theme = Theme.of(context);
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 4),
      child: Text(text, style: theme.textTheme.titleSmall),
    );

    List<Widget> bitcoin() {
      final accounts = discovery?.bitcoin;
      if (discovery == null) return const [];
      if (accounts == null) return [Text(l10n.phraseNotChecked)];
      final found = accounts.where((account) => account.found).toList();
      if (found.isEmpty) return [Text(l10n.phraseEmpty)];
      return [
        for (final account in found)
          Text(
            'BIP-${account.account.purpose.number} · '
            '${_formatBtc(account.confirmed + account.pending)} ${chain.symbol}',
          ),
      ];
    }

    List<String> tonFound(TonKeyScheme scheme) => [
      for (final wallet in discovery?.ton ?? const <TonWalletDiscovery>[])
        if (wallet.found && wallet.wallet.scheme == scheme)
          [
            wallet.wallet.version.label,
            '${formatGram(wallet.balance)} GRAM',
            if (wallet.hasJettons) l10n.tonJettons,
          ].join(' · '),
    ];

    String tonAddress(TonKeyScheme scheme) => TonWalletCandidate(
      scheme: scheme,
      version: TonWalletVersion.v5r1,
      publicKey: keys.tonPublicKeys[scheme]!,
    ).address(network);

    String schemeText(TonKeyScheme scheme) => switch (scheme) {
      TonKeyScheme.native => l10n.phraseTonNative,
      TonKeyScheme.slip10 => l10n.phraseTonSlip10,
    };

    List<Widget> ton() {
      final schemes = [
        for (final scheme in TonKeyScheme.values)
          if (keys.tonPublicKeys.containsKey(scheme)) scheme,
      ];
      if (schemes.isEmpty) return const [];
      final notChecked = discovery != null && discovery.ton == null;
      if (_tonQuestion) {
        return [
          Text(l10n.phraseTonQuestion),
          if (notChecked) Text(l10n.phraseNotChecked),
          RadioGroup<TonKeyScheme>(
            groupValue: _tonScheme,
            onChanged: (scheme) => setState(() => _tonScheme = scheme),
            child: Column(
              children: [
                for (final scheme in schemes)
                  RadioListTile<TonKeyScheme>(
                    contentPadding: EdgeInsets.zero,
                    value: scheme,
                    title: Text(schemeText(scheme)),
                    subtitle: Text(
                      [tonAddress(scheme), ...tonFound(scheme)].join('\n'),
                    ),
                  ),
              ],
            ),
          ),
        ];
      }
      final scheme = _tonScheme!;
      final found = tonFound(scheme);
      return [
        SelectableText(tonAddress(scheme)),
        if (notChecked)
          Text(l10n.phraseNotChecked)
        else if (discovery != null && found.isEmpty)
          Text(l10n.phraseEmpty),
        for (final line in found) Text(line),
      ];
    }

    return [
      _SectionTitle(l10n.phraseFoundTitle),
      const SizedBox(height: 12),
      if (discovery == null)
        Text(l10n.phraseSearchSkipped)
      else if (discovery.complete && !discovery.anythingFound)
        Text(l10n.phraseNothingFound),
      if (keys.ethereumAddress case final address?) ...[
        heading(
          _networkLabel(l10n, discovery?.ethereumNetwork ?? _ethereumNetwork),
        ),
        SelectableText(address),
        if (discovery?.ethereum case final snapshot?) ...[
          if (snapshot.loadedFromCache) const _OfflineCacheBanner(),
          Text(
            '${snapshot.nativeBalanceFormatted} '
            '${evmNetworkConfigs[snapshot.network]!.nativeSymbol}',
          ),
          for (final token in snapshot.tokenBalances)
            if (token.rawBalance > BigInt.zero)
              Text('${token.balanceFormatted} ${token.symbol}'),
        ] else if (discovery != null)
          Text(l10n.phraseNotChecked),
      ],
      if (keys.bitcoinAccounts.isNotEmpty) ...[
        heading(_btcChainLabel(l10n, chain)),
        ...bitcoin(),
      ],
      if (keys.tonPublicKeys.isNotEmpty) ...[
        heading(_tonNetworkLabel(l10n, network)),
        ...ton(),
      ],
      const SizedBox(height: 24),
      Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          if (_controller.phraseOnPhone)
            FilledButton(
              onPressed: () => setState(() => _step = _PhraseStep.phonePin),
              child: Text(l10n.phraseSaveOnPhone),
            ),
          if (_controller.phraseOnCard)
            OutlinedButton.icon(
              onPressed: _saveOnCard,
              icon: const Icon(Icons.nfc),
              label: Text(l10n.phraseSaveOnCard),
            ),
          TextButton(
            onPressed: () => setState(() => _step = _PhraseStep.enter),
            child: Text(l10n.actionBack),
          ),
        ],
      ),
    ];
  }
}
