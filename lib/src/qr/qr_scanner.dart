import '../errors/app_error.dart';

/// Injectable seam for obtaining a QR payload — a WalletConnect `wc:` pairing
/// URI or an EIP-4527 BC-UR request — from one of two sources:
///
/// - **camera scan** (`scanWithCamera`): live camera; not available on every
///   platform (notably Windows x64, a CI build target) so it stays deferred for
///   now (see the docs in `file_qr_scanner.dart`);
/// - **file load** (`loadFromFile`): decode a QR from a picked image file; works
///   on **every** platform and is the only option on Windows.
///
/// [FileQrScanner] (in `file_qr_scanner.dart`) is the production default;
/// [UnavailableQrScanner] is the inert fallback and [FakeQrScanner] drives tests.
abstract interface class QrScanner {
  /// Whether live camera scanning is wired on this platform/build.
  bool get isCameraScanAvailable;

  /// Whether loading a QR from an image file is available (all platforms).
  bool get isFileLoadAvailable;

  /// Opens the camera scanner; resolves with the decoded text or null when
  /// cancelled. Throws [QrScannerException] when camera scanning is unavailable.
  Future<String?> scanWithCamera({String title});

  /// Opens a camera scanner that keeps collecting BC-UR fountain frames until
  /// a complete canonical single-part UR has been reconstructed.
  Future<String?> scanUrWithCamera({String title, String? expectedType});

  /// Picks an image file and decodes the QR in it; resolves with the decoded
  /// text or null when the user cancels. Throws [QrScannerException] when file
  /// loading is unavailable or the image holds no readable QR.
  Future<String?> loadFromFile();

  /// Picks one or more image files holding the frames of a BC-UR — one image
  /// for a single-part UR, every frame for a multipart one — and resolves with
  /// the reconstructed single-part UR, or null when the user cancels. Throws
  /// when the frames are not enough, or not a UR of [expectedType].
  Future<String?> loadUrFromFiles({String? expectedType});
}

/// Collects protocol frames until [accept] returns a complete QR string.
abstract interface class FramedQrScanner {
  Future<String?> scanFramesWithCamera({
    required String? Function(String) accept,
    String title,
  });

  Future<String?> loadFramesFromFiles(String? Function(String) accept);
}

class QrScannerException implements Exception, CodedError {
  /// A failure whose text comes from outside the app; shown as is.
  const QrScannerException(String message)
    : _message = message,
      errorCode = null,
      errorArgs = const <String, Object>{};

  const QrScannerException.coded(
    AppErrorCode this.errorCode, [
    this.errorArgs = const <String, Object>{},
  ]) : _message = null;

  final String? _message;

  @override
  final AppErrorCode? errorCode;

  @override
  final Map<String, Object> errorArgs;

  @override
  String get message => _message ?? debugDescribeError(errorCode!, errorArgs);

  @override
  String toString() => 'QrScannerException: $message';
}

/// Inert [QrScanner]: no camera, no file load. Used as an explicit "disabled"
/// option and in tests that don't exercise scanning.
class UnavailableQrScanner implements QrScanner {
  const UnavailableQrScanner();

  static const QrScannerException _unavailable = QrScannerException.coded(
    AppErrorCode.qrScannerUnavailable,
  );

  @override
  bool get isCameraScanAvailable => false;

  @override
  bool get isFileLoadAvailable => false;

  @override
  Future<String?> scanWithCamera({String title = ''}) async {
    throw _unavailable;
  }

  @override
  Future<String?> scanUrWithCamera({
    String title = '',
    String? expectedType,
  }) async {
    throw _unavailable;
  }

  @override
  Future<String?> loadFromFile() async {
    throw _unavailable;
  }

  @override
  Future<String?> loadUrFromFiles({String? expectedType}) async {
    throw _unavailable;
  }
}

/// In-memory [QrScanner] for tests/DI: both sources resolve with [nextResult]
/// (null = cancelled) and each call is recorded in [events].
class FakeQrScanner implements QrScanner {
  FakeQrScanner({
    this.nextResult,
    this.cameraAvailable = true,
    this.fileLoadAvailable = true,
  });

  /// The value the next call returns; null simulates a cancelled pick/scan.
  String? nextResult;
  bool cameraAvailable;
  bool fileLoadAvailable;
  final List<String> events = <String>[];

  @override
  bool get isCameraScanAvailable => cameraAvailable;

  @override
  bool get isFileLoadAvailable => fileLoadAvailable;

  @override
  Future<String?> scanWithCamera({String title = ''}) async {
    events.add('camera:$title');
    return nextResult;
  }

  @override
  Future<String?> scanUrWithCamera({
    String title = '',
    String? expectedType,
  }) async {
    events.add('camera-ur:$title:${expectedType ?? ''}');
    return nextResult;
  }

  @override
  Future<String?> loadFromFile() async {
    events.add('file');
    return nextResult;
  }

  @override
  Future<String?> loadUrFromFiles({String? expectedType}) async {
    events.add('files-ur:${expectedType ?? ''}');
    return nextResult;
  }
}
