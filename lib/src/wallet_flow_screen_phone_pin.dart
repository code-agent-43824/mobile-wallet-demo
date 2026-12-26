part of 'wallet_flow_screen.dart';

/// The form that sets this phone's PIN, for a new wallet and for a change.
///
/// What breaks the [PhonePin] rule is said under the field as soon as it is
/// typed or pasted — never trimmed away — so what is stored is exactly what
/// was entered, and the keypad can type it later.
class _PinSetupStage extends StatefulWidget {
  const _PinSetupStage({
    required this.title,
    required this.description,
    required this.actionLabel,
    required this.onSubmit,
    required this.onBack,
    this.backLabel,
  });

  final String title;
  final String description;
  final String actionLabel;
  final Future<void> Function({required String pin}) onSubmit;
  final VoidCallback onBack;

  /// «Назад» unless the way out is something else.
  final String? backLabel;

  @override
  State<_PinSetupStage> createState() => _PinSetupStageState();
}

class _PinSetupStageState extends State<_PinSetupStage> {
  final _pinController = TextEditingController();
  final _confirmPinController = TextEditingController();
  bool _ruleBroken = false;
  bool _mismatch = false;

  @override
  void dispose() {
    _pinController.dispose();
    _confirmPinController.dispose();
    super.dispose();
  }

  /// A PIN still being typed is only too short, which is no mistake yet.
  void _onChanged(String _) => setState(() {
    _ruleBroken = !PhonePin.canBegin(_pinController.text);
    _mismatch = false;
  });

  Future<void> _handleSubmit() async {
    final pin = _pinController.text;
    final ruleBroken = !PhonePin.isValid(pin);
    final mismatch = !ruleBroken && pin != _confirmPinController.text;
    setState(() {
      _ruleBroken = ruleBroken;
      _mismatch = mismatch;
    });
    if (ruleBroken || mismatch) return;
    await widget.onSubmit(pin: pin);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionTitle(widget.title),
        const SizedBox(height: 12),
        Text(widget.description),
        const SizedBox(height: 20),
        _PinTextField(
          controller: _pinController,
          label: l10n.pinLabel,
          helper: l10n.pinRuleHint(PhonePin.minLength, PhonePin.maxLength),
          error: _ruleBroken
              ? describeAppError(l10n, AppErrorCode.pinFormat)
              : null,
          onChanged: _onChanged,
        ),
        const SizedBox(height: 12),
        _PinTextField(
          controller: _confirmPinController,
          label: l10n.pinConfirmLabel,
          error: _mismatch ? l10n.pinMismatch : null,
          onChanged: _onChanged,
        ),
        const SizedBox(height: 20),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            FilledButton(
              onPressed: _handleSubmit,
              child: Text(widget.actionLabel),
            ),
            TextButton(
              onPressed: widget.onBack,
              child: Text(widget.backLabel ?? l10n.actionBack),
            ),
          ],
        ),
      ],
    );
  }
}

/// A hidden PIN field that asks the system keyboard to learn nothing from it.
class _PinTextField extends StatelessWidget {
  const _PinTextField({
    required this.controller,
    required this.label,
    this.helper,
    this.error,
    this.digits = true,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String label;
  final String? helper;
  final String? error;

  /// The number keyboard. Off for an earlier PIN, which may hold letters.
  final bool digits;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    obscureText: true,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    keyboardType: digits ? TextInputType.number : TextInputType.text,
    onChanged: onChanged,
    onSubmitted: onSubmitted,
    decoration: InputDecoration(
      labelText: label,
      helperText: helper,
      errorText: error,
      errorMaxLines: 3,
      border: const OutlineInputBorder(),
    ),
  );
}

/// The way in for a PIN the keypad cannot type: one with letters or longer
/// than [PhonePin.maxLength], stored before the rule. [onPin] gets the PIN to
/// go on with — the new one, or the earlier one when the user keeps it.
class _EarlierPinButton extends StatelessWidget {
  const _EarlierPinButton({required this.vault, required this.onPin});

  final PhoneSecureVault vault;
  final ValueChanged<String> onPin;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: () async {
        final style = PlatformStyle.of(context);
        final pin = await showModalBottomSheet<String>(
          context: context,
          isScrollControlled: true,
          isDismissible: false,
          enableDrag: false,
          backgroundColor: context.nocturne.surface,
          shape: RoundedRectangleBorder(borderRadius: style.sheetBorderRadius),
          builder: (_) => _EarlierPinSheet(vault: vault),
        );
        if (pin != null && context.mounted) onPin(pin);
      },
      child: Text(
        AppLocalizations.of(context).pinEarlierLink(PhonePin.maxLength),
        textAlign: TextAlign.center,
      ),
    );
  }
}

enum _EarlierPinStep { current, change, changed }

/// Checks the earlier PIN against the vault — the same attempt limit as any
/// unlock — then offers a new one. A failed change leaves the earlier PIN
/// working, so the user can go on with it.
class _EarlierPinSheet extends StatefulWidget {
  const _EarlierPinSheet({required this.vault});

  final PhoneSecureVault vault;

  @override
  State<_EarlierPinSheet> createState() => _EarlierPinSheetState();
}

class _EarlierPinSheetState extends State<_EarlierPinSheet> {
  final _current = TextEditingController();
  _EarlierPinStep _step = _EarlierPinStep.current;
  String _pin = '';
  bool _busy = false;
  Object? _error;

  @override
  void dispose() {
    _current.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _check() => _run(() async {
    final pin = _current.text;
    if (pin.isEmpty) return;
    _current.clear();
    await widget.vault.verifyAccess(pin: pin);
    if (!mounted) return;
    // Nothing to change in a PIN the keypad can type.
    if (PhonePin.isValid(pin)) {
      Navigator.of(context).pop(pin);
      return;
    }
    setState(() {
      _pin = pin;
      _step = _EarlierPinStep.change;
    });
  });

  Future<void> _change({required String pin}) => _run(() async {
    await widget.vault.changePin(current: _pin, next: pin);
    if (!mounted) return;
    setState(() {
      _pin = pin;
      _step = _EarlierPinStep.changed;
    });
  });

  void _goOn() => Navigator.of(context).pop(_pin);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return PopScope(
      canPop: !_busy,
      child: _SheetSafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            NocturneSpacing.gutter,
            NocturneSpacing.x8,
            NocturneSpacing.gutter,
            NocturneSpacing.x8 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error case final Object error) ...[
                _ErrorBanner(message: describeError(l10n, error)),
                const SizedBox(height: NocturneSpacing.x6),
              ],
              // Kept in place while the vault works, so a failed change does
              // not lose what was typed.
              IgnorePointer(
                ignoring: _busy,
                child: switch (_step) {
                  _EarlierPinStep.current => _buildCurrent(l10n),
                  _EarlierPinStep.change => _PinSetupStage(
                    title: l10n.pinChangeTitle,
                    description: l10n.pinChangeBody,
                    actionLabel: l10n.pinChangeAction,
                    onSubmit: _change,
                    onBack: _goOn,
                    backLabel: l10n.pinKeepEarlier,
                  ),
                  _EarlierPinStep.changed => _OperationResult(
                    success: true,
                    title: l10n.pinChangedTitle,
                    body: l10n.pinChangedBody,
                    primaryLabel: l10n.actionContinue,
                    onPrimary: _goOn,
                  ),
                },
              ),
              if (_busy) ...[
                const SizedBox(height: NocturneSpacing.x6),
                const LinearProgressIndicator(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCurrent(AppLocalizations l10n) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _SectionTitle(l10n.pinEarlierTitle),
      const SizedBox(height: 12),
      Text(l10n.pinEarlierBody(PhonePin.maxLength)),
      const SizedBox(height: 20),
      _PinTextField(
        controller: _current,
        label: l10n.pinEarlierLabel,
        digits: false,
        onSubmitted: (_) => _check(),
      ),
      const SizedBox(height: 20),
      Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          FilledButton(onPressed: _check, child: Text(l10n.actionContinue)),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.actionCancel),
          ),
        ],
      ),
    ],
  );
}
