import 'dart:async';
import 'dart:io' show Platform;

import 'package:audio_session/audio_session.dart' as audio_session;

import '../logging/app_logger.dart';

/// Ses çıkışının neden durdurulduğu.
enum AudioSuspendReason {
  /// Telefon çalıyor veya görüşme / sesli arama sürüyor.
  phoneCall,

  /// Sistem ses oturumumuzu kesti (iOS kesinti bildirimi).
  systemInterruption,
}

/// Kesinti durumundaki bir değişiklik.
class AudioInterruptionChange {
  const AudioInterruptionChange({required this.suspended, this.reason});

  final bool suspended;
  final AudioSuspendReason? reason;
}

/// Kesinti kararını veren saf kural (platform bağımsız, test edilebilir).
///
/// Android'de ses odağı kaybı **susturma nedeni sayılmaz**: kullanıcı müzik
/// açtığında da odak kaybedilir ve engel uyarılarını susturmak tehlikelidir.
/// Çağrı, telefonun ses donanımı modundan anlaşılır.
class AudioInterruptionPolicy {
  bool _inCall = false;
  bool _systemInterrupted = false;

  bool get suspended => _inCall || _systemInterrupted;

  AudioSuspendReason? get reason {
    if (_inCall) return AudioSuspendReason.phoneCall;
    if (_systemInterrupted) return AudioSuspendReason.systemInterruption;
    return null;
  }

  /// Çağrı durumu değişti. Durum değiştiyse `true`.
  bool updateCallState(bool inCall) {
    final before = suspended;
    _inCall = inCall;
    return before != suspended;
  }

  /// Sistem kesintisi başladı / bitti (yalnızca iOS'ta çağrılır).
  /// Ses kısma (duck) kesintisi susturmaz. Durum değiştiyse `true`.
  bool updateSystemInterruption({
    required bool begin,
    required audio_session.AudioInterruptionType type,
  }) {
    final before = suspended;
    if (begin) {
      if (type != audio_session.AudioInterruptionType.duck) {
        _systemInterrupted = true;
      }
    } else {
      _systemInterrupted = false;
    }
    return before != suspended;
  }
}

/// Telefon çağrısı ve sistem ses kesintilerini izler; ses hattının
/// susturulması / yeniden başlatılması gerektiğinde olay yayar.
class AudioInterruptionService {
  AudioInterruptionService({
    this._isInCall,
    this._readMode = _readAndroidMode,
    this._isOwnMicrophoneOpen = _never,
    bool? useSystemInterruptions,
    this.pollInterval = const Duration(milliseconds: 1500),
  })  : _useSystemInterruptions = useSystemInterruptions ?? Platform.isIOS;

  static const String _tag = 'SesKesinti';

  final Future<bool> Function()? _isInCall;
  final Future<audio_session.AndroidAudioHardwareMode?> Function() _readMode;

  /// Sesli komut dinleniyor mu?
  final bool Function() _isOwnMicrophoneOpen;

  /// "İletişim" modunu kendi konuşma tanıyıcımız açtı; görüşme değildir.
  bool _ownCommunication = false;
  final bool _useSystemInterruptions;
  final Duration pollInterval;
  final AudioInterruptionPolicy _policy = AudioInterruptionPolicy();

  final StreamController<AudioInterruptionChange> _changes =
      StreamController<AudioInterruptionChange>.broadcast();
  final StreamController<void> _becameNoisy = StreamController<void>.broadcast();

  Timer? _pollTimer;
  StreamSubscription<audio_session.AudioInterruptionEvent>? _interruptionSub;
  StreamSubscription<void>? _noisySub;
  bool _polling = false;

  Stream<AudioInterruptionChange> get changes => _changes.stream;

  /// Kulaklık çıkarıldı (ses hoparlöre geçecek).
  Stream<void> get becameNoisy => _becameNoisy.stream;

  bool get isSuspended => _policy.suspended;

  Future<void> start() async {
    try {
      final session = await audio_session.AudioSession.instance;
      if (_useSystemInterruptions) {
        _interruptionSub = session.interruptionEventStream.listen((event) {
          final changed = _policy.updateSystemInterruption(
            begin: event.begin,
            type: event.type,
          );
          log.info(_tag, 'Sistem kesintisi: begin=${event.begin} tür=${event.type.name}');
          if (changed) _emit();
        });
      }
      _noisySub = session.becomingNoisyEventStream.listen((_) {
        log.info(_tag, 'Kulaklık çıkarıldı');
        if (!_becameNoisy.isClosed) _becameNoisy.add(null);
      });
    } catch (e, st) {
      log.warning(_tag, 'Ses oturumu kesinti olayları dinlenemedi', e, st);
    }
    resumePolling();
  }

  /// Uygulama ön plandayken çağrı durumunu periyodik olarak yoklar.
  void resumePolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(pollInterval, (_) => unawaited(pollNow()));
    unawaited(pollNow());
  }

  /// Arka planda gereksiz yoklamayı durdurur.
  void pausePolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  /// Çağrı durumunu hemen bir kez okur.
  Future<void> pollNow() async {
    if (_polling) return;
    _polling = true;
    try {
      final inCall = await (_isInCall ?? _detectCall)();
      if (_policy.updateCallState(inCall)) {
        log.info(_tag, inCall ? 'Telefon çağrısı başladı' : 'Telefon çağrısı bitti');
        _emit();
      }
    } catch (e, st) {
      log.warning(_tag, 'Çağrı durumu okunamadı', e, st);
    } finally {
      _polling = false;
    }
  }

  void _emit() {
    if (_changes.isClosed) return;
    _changes.add(
      AudioInterruptionChange(suspended: _policy.suspended, reason: _policy.reason),
    );
  }

  static bool _never() => false;

  static Future<audio_session.AndroidAudioHardwareMode?> _readAndroidMode() async =>
      Platform.isAndroid ? audio_session.AndroidAudioManager().getMode() : null;

  Future<bool> _detectCall() async {
    final mode = await _readMode();
    if (mode == audio_session.AndroidAudioHardwareMode.inCommunication) {
      // Dinlerken başladıysa tanıyıcınındır ve kapanana kadar öyle kalır;
      // görüşme sanılırsa hem dinleme hem bütün uyarılar kesilir.
      if (!_policy.suspended && _isOwnMicrophoneOpen()) _ownCommunication = true;
      return !_ownCommunication;
    }
    _ownCommunication = false;
    return mode == audio_session.AndroidAudioHardwareMode.inCall ||
        mode == audio_session.AndroidAudioHardwareMode.ringtone;
  }

  Future<void> dispose() async {
    _pollTimer?.cancel();
    await _interruptionSub?.cancel();
    await _noisySub?.cancel();
    await _changes.close();
    await _becameNoisy.close();
  }
}
