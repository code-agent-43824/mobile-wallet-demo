// Flutter 3.50 deprecates the library in favour of package:material_ui;
// see docs/PLAN.md for the migration.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../l10n/app_localizations.dart';
import '../error_text.dart';
import '../errors/app_error.dart';
import 'file_qr_scanner.dart';
import 'qr_scanner.dart';
import 'ur_qr.dart';

/// Production [QrScanner] on Android/iOS: live **camera** QR scanning via
/// `mobile_scanner` (Apple Vision on iOS, ML Kit on Android), with **file**
/// loading delegated to a composed [FileQrScanner] so both sources work and the
/// pure-Dart file decode isn't duplicated.
///
/// `mobile_scanner` declares android/ios/macos/web only — on Windows x64 the DI
/// keeps a plain [FileQrScanner] (camera unavailable), so this class is never
/// instantiated there. Its Dart still compiles on every platform (the 9.9a CI
/// probe confirmed the native side builds/excludes cleanly).
///
/// [scanWithCamera] takes no `BuildContext` (the seam is UI-agnostic), so it
/// pushes the scanner route through the global [navigatorKey] installed on the
/// app's `MaterialApp`.
class CameraQrScanner implements QrScanner, FramedQrScanner {
  CameraQrScanner({
    required GlobalKey<NavigatorState> navigatorKey,
    QrScanner? fileDelegate,
  }) : _navigatorKey = navigatorKey,
       _fileDelegate = fileDelegate ?? FileQrScanner();

  final GlobalKey<NavigatorState> _navigatorKey;
  final QrScanner _fileDelegate;

  @override
  bool get isCameraScanAvailable => true;

  @override
  bool get isFileLoadAvailable => _fileDelegate.isFileLoadAvailable;

  @override
  Future<String?> scanWithCamera({String title = ''}) =>
      _open(_CameraScannerScreen(title: title));

  @override
  Future<String?> scanUrWithCamera({String title = '', String? expectedType}) =>
      _open(_CameraScannerScreen(title: title, expectedUrType: expectedType));

  @override
  Future<String?> scanFramesWithCamera({
    required String? Function(String) accept,
    String title = '',
  }) => _open(_CameraScannerScreen(title: title, accept: accept));

  Future<String?> _open(_CameraScannerScreen screen) async {
    final navigator = _navigatorKey.currentState;
    if (navigator == null) {
      throw const QrScannerException.coded(AppErrorCode.qrCameraOpenFailed);
    }
    return navigator.push<String>(
      MaterialPageRoute<String>(
        fullscreenDialog: true,
        builder: (context) => screen,
      ),
    );
  }

  @override
  Future<String?> loadFromFile() => _fileDelegate.loadFromFile();

  @override
  Future<String?> loadUrFromFiles({String? expectedType}) =>
      _fileDelegate.loadUrFromFiles(expectedType: expectedType);

  @override
  Future<String?> loadFramesFromFiles(String? Function(String) accept) async {
    final delegate = _fileDelegate;
    if (delegate is FramedQrScanner) {
      return (delegate as FramedQrScanner).loadFramesFromFiles(accept);
    }
    final result = await delegate.loadFromFile();
    return result == null ? null : accept(result);
  }
}

/// Creates the production camera controller with settings tuned for dense QR
/// payloads. Public only so the native-scanner configuration can be regression
/// tested without opening a camera in a headless widget test.
@visibleForTesting
MobileScannerController createCameraQrScannerController() {
  return MobileScannerController(
    formats: const <BarcodeFormat>[BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
    // mobile_scanner otherwise defaults Android analysis to 640x480, which is
    // too lossy for dense single-frame BC-UR payloads. The plugin selects the
    // closest supported mode and rotates these dimensions with the display.
    cameraResolution: const Size(1920, 1080),
    // ML Kit can zoom towards a QR it detects but cannot yet decode. Unsupported
    // platforms safely ignore this Android-only option.
    autoZoom: true,
  );
}

/// Full-screen camera scanner. Pops with the first decoded QR text, or null
/// when the user backs out (the AppBar back button).
class _CameraScannerScreen extends StatefulWidget {
  const _CameraScannerScreen({
    required this.title,
    this.expectedUrType,
    this.accept,
  });

  /// Short label for what's being scanned (e.g. `wc: URI`), shown as a hint.
  final String title;
  final String? expectedUrType;
  final String? Function(String)? accept;

  @override
  State<_CameraScannerScreen> createState() => _CameraScannerScreenState();
}

class _CameraScannerScreenState extends State<_CameraScannerScreen> {
  // QR only + noDuplicates: scan a single code, ignore other barcode types.
  final MobileScannerController _controller = createCameraQrScannerController();
  late final UrQrAssembler? _urAssembler = widget.expectedUrType == null
      ? null
      : UrQrAssembler(expectedType: widget.expectedUrType);
  bool _handled = false;
  String? _sequenceError;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled) {
      return; // already popping for the first detected code
    }
    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (value != null && value.isNotEmpty) {
        final assembler = _urAssembler;
        if (assembler == null) {
          final accept = widget.accept;
          final payload = accept == null ? value : accept(value);
          if (payload == null) return;
          _handled = true;
          Navigator.of(context).pop(payload);
          return;
        }
        try {
          assembler.add(value);
          if (assembler.isComplete) {
            _handled = true;
            Navigator.of(context).pop(assembler.result);
            return;
          }
          if (mounted) {
            setState(() => _sequenceError = null);
          }
        } on UrQrException catch (error) {
          if (mounted) {
            setState(
              () => _sequenceError = describeError(
                AppLocalizations.of(context),
                error,
              ),
            );
          }
        }
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hint = widget.title.isEmpty
        ? l10n.qrScanHint
        : l10n.qrScanHintFor(widget.title);
    final assembler = _urAssembler;
    final sequenceHint = assembler == null
        ? hint
        : assembler.expectedCount > 0
        ? '$hint\n${l10n.qrScanProgress(assembler.receivedCount, assembler.expectedCount)}'
        : '$hint\n${l10n.qrScanAwaitFirstFragment}';
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(l10n.qrScanTitle),
        actions: [_TorchButton(controller: _controller)],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          // Keep a large centred guide for aiming, but analyze the full native
          // camera frame. Cropping detection to this rectangle throws away
          // useful pixels and made dense MetaMask BC-UR requests intermittent.
          final size = constraints.biggest;
          final dimension = size.shortestSide * 0.84;
          final scanWindow = Rect.fromCenter(
            center: size.center(Offset.zero),
            width: dimension,
            height: dimension,
          );
          return Stack(
            fit: StackFit.expand,
            children: [
              MobileScanner(
                controller: _controller,
                onDetect: _onDetect,
                errorBuilder: (context, error) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      l10n.qrScanCameraError,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ),
              ScanWindowOverlay(
                controller: _controller,
                scanWindow: scanWindow,
                borderColor: Colors.white,
                borderRadius: BorderRadius.circular(12),
                borderWidth: 3,
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 48,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _sequenceError ?? sequenceHint,
                      style: const TextStyle(color: Colors.white),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// AppBar action that toggles the camera torch, reflecting the live torch state
/// from the controller. Hidden when the device reports no torch.
class _TorchButton extends StatelessWidget {
  const _TorchButton({required this.controller});

  final MobileScannerController controller;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<MobileScannerState>(
      valueListenable: controller,
      builder: (context, state, child) {
        if (state.torchState == TorchState.unavailable) {
          return const SizedBox.shrink();
        }
        final on = state.torchState == TorchState.on;
        return IconButton(
          icon: Icon(on ? Icons.flash_on : Icons.flash_off),
          tooltip: on
              ? AppLocalizations.of(context).qrTorchOff
              : AppLocalizations.of(context).qrTorchOn,
          onPressed: () => controller.toggleTorch(),
        );
      },
    );
  }
}
