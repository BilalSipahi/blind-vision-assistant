import 'dart:async';

import 'package:audio_session/audio_session.dart' as audio_session;
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

import '../../core/models/obstacle_alert.dart';
import '../logging/app_logger.dart';
import 'binaural_synthesizer.dart';
import 'phone_speaker_beacon.dart';

/// Ses çıkış modu: Kulaklık bağlıyken tam 3B binaural sonar,
/// kulaklık çıkarıldığında hoparlör güvenli modu devreye girer.
enum AudioOutputMode {
  headphones3D('Kulaklık — 3B Mekansal Ses'),
  speakerSafe('Hoparlör — Güvenli Uyarı Modu');

  const AudioOutputMode(this.label);
  final String label;
}

/// Yön (derece) + mesafe (metre) ipucunun sentezleyici parametrelerine çevrimi.
class DirectionalCueParams {
  const DirectionalCueParams({
    required this.azimuth,
    required this.distanceCm,
    required this.urgency,
  });

  /// `azimuthDeg`: 0 = tam önde, negatif = sol, pozitif = sağ (−90…+90 dışı kırpılır).
  /// `distanceM`: metre (0.3…3.5 m sentez aralığına kırpılır).
  factory DirectionalCueParams.from({
    required double azimuthDeg,
    required double distanceM,
    required AlertUrgency urgency,
  }) {
    final deg = azimuthDeg.isFinite ? azimuthDeg.clamp(-90.0, 90.0) : 0.0;
    final meters = distanceM.isFinite ? distanceM.clamp(0.3, 3.5) : 3.5;
    return DirectionalCueParams(
      azimuth: deg / 90.0,
      distanceCm: (meters * 100).round(),
      urgency: urgency,
    );
  }

  /// −1 (tam sol) … +1 (tam sağ).
  final double azimuth;
  final int distanceCm;
  final AlertUrgency urgency;
}

/// Kablolu/Bluetooth kulaklık algılama + 3B Binaural sonar çalma yöneticisi.
class SpatialAudioService {
  SpatialAudioService({
    BinauralSynthesizer? synthesizer,
    AudioPlayer? player,
    this._speakerBeacon = const PhoneSpeakerBeacon(),
  })  : _synthesizer = synthesizer ?? const BinauralSynthesizer(),
        _player = player ?? AudioPlayer();

  final BinauralSynthesizer _synthesizer;
  final AudioPlayer _player;
  final PhoneSpeakerBeacon _speakerBeacon;

  /// Ses çalar bu sürede başlamazsa vazgeçilir. audioplayers kaynağı
  /// hazırlayamadığında hatayı 30 saniye sonra döndürür; mikrofon açılışı ve
  /// mod anonsu bu sesi beklediği için o kadar bekletilemez.
  static const Duration playStartTimeout = Duration(milliseconds: 800);

  final StreamController<AudioOutputMode> _outputModeController =
      StreamController<AudioOutputMode>.broadcast();

  StreamSubscription<audio_session.AudioDevicesChangedEvent>? _devicesSub;
  StreamSubscription<void>? _playerCompleteSub;
  AudioOutputMode _outputMode = AudioOutputMode.speakerSafe;
  DateTime? _lastSonarPlayedAt;
  bool _sonarEnabled = true;
  bool _isPlaying = false;
  bool _isDisposed = false;
  Timer? _dropBeaconTimer;
  bool _isDropBeaconActive = false;
  bool _beaconOnSpeaker = false;

  AudioOutputMode get outputMode => _outputMode;
  bool get isHeadphoneConnected => _outputMode == AudioOutputMode.headphones3D;
  bool get sonarEnabled => _sonarEnabled;
  bool get isPlaying => _isPlaying;
  bool get isDropBeaconActive => _isDropBeaconActive;
  Stream<AudioOutputMode> get outputModeStream => _outputModeController.stream;

  void setSonarEnabled(bool enabled) {
    _sonarEnabled = enabled;
  }

  /// Ses oturumunu başlatır ve kablolu/BT kulaklık takma-çıkarma olaylarını dinler.
  Future<void> initialize() async {
    try {
      final session = await audio_session.AudioSession.instance;
      await session.configure(
        const audio_session.AudioSessionConfiguration(
          avAudioSessionCategory: audio_session.AVAudioSessionCategory.playAndRecord,
          avAudioSessionMode: audio_session.AVAudioSessionMode.spokenAudio,
          androidAudioAttributes: audio_session.AndroidAudioAttributes(
            contentType: audio_session.AndroidAudioContentType.sonification,
            usage: audio_session.AndroidAudioUsage.assistanceNavigationGuidance,
          ),
          androidAudioFocusGainType:
              audio_session.AndroidAudioFocusGainType.gainTransientMayDuck,
        ),
      );

      final devices = await session.getDevices(includeInputs: false);
      _updateOutputModeFromDevices(devices);

      _devicesSub = session.devicesChangedEventStream.listen((_) async {
        final updated = await session.getDevices(includeInputs: false);
        _updateOutputModeFromDevices(updated);
      });
    } catch (e, st) {
      log.warning('3BSes', 'Ses oturumu yapılandırılamadı (varsayılan hoparlör modu)', e, st);
      // Test veya desteklenmeyen masaüstü platformlarda sessizce varsayılan modda kal.
    }

    try {
      await _player.setReleaseMode(ReleaseMode.stop);
      // lowLatency (SoundPool) bellekteki WAV'ı (BytesSource) çalamaz: her ses
      // hata verir. Bu yüzden mediaPlayer kullanılır.
      await _player.setPlayerMode(PlayerMode.mediaPlayer);
      if (defaultTargetPlatform == TargetPlatform.android) {
        // Kısa bipler ses odağı istemez; müzik, TTS ve mikrofon kesilmesin.
        await _player.setAudioContext(
          AudioContext(
            android: const AudioContextAndroid(
              contentType: AndroidContentType.sonification,
              usageType: AndroidUsageType.assistanceNavigationGuidance,
              audioFocus: AndroidAudioFocus.none,
            ),
          ),
        );
      }
      _playerCompleteSub = _player.onPlayerComplete.listen((_) {
        _isPlaying = false;
      });
    } catch (e, st) {
      log.warning('3BSes', 'Ses çalar hazırlanamadı', e, st);
    }
  }

  // ignore: experimental_member_use
  void _updateOutputModeFromDevices(Set<audio_session.AudioDevice> devices) {
    final hasHeadphones = devices.any(
      (d) =>
          d.isOutput &&
          // ignore: experimental_member_use
          (d.type == audio_session.AudioDeviceType.wiredHeadphones ||
              // ignore: experimental_member_use
              d.type == audio_session.AudioDeviceType.wiredHeadset ||
              // ignore: experimental_member_use
              d.type == audio_session.AudioDeviceType.usbAudio ||
              // ignore: experimental_member_use
              d.type == audio_session.AudioDeviceType.bluetoothA2dp ||
              // ignore: experimental_member_use
              d.type == audio_session.AudioDeviceType.bluetoothSco),
    );

    final nextMode = hasHeadphones
        ? AudioOutputMode.headphones3D
        : AudioOutputMode.speakerSafe;

    if (nextMode != _outputMode) {
      _outputMode = nextMode;
      if (!_outputModeController.isClosed) {
        _outputModeController.add(_outputMode);
      }
    }
  }

  /// Karar Motoru'ndan gelen [ObstacleAlert] için zamanlama kontrolü yaparak
  /// 3B binaural sonar veya hoparlör acil bip sesi çalar.
  /// Aynı anda üst üste sonar binmesini engellemek için [_isPlaying] kilidi tutar.
  Future<void> playForAlert(ObstacleAlert alert) async {
    if (_isDisposed || !_sonarEnabled || !alert.shouldPlaySonar || _isPlaying) {
      return;
    }

    // Kulaklık takılı değilse dış ortamda rahatsızlık vermemek için
    // yalnızca ACİL (< 1 m) tehlikelerde hoparlörden kısa uyarı bip'i ver.
    if (!isHeadphoneConnected && alert.urgency != AlertUrgency.critical) {
      return;
    }

    final now = DateTime.now();
    final minInterval = _synthesizer.pulseIntervalForDistanceCm(alert.distanceCm);
    if (_lastSonarPlayedAt != null &&
        now.difference(_lastSonarPlayedAt!) < minInterval) {
      return;
    }
    _lastSonarPlayedAt = now;

    final wavBytes = isHeadphoneConnected
        ? _synthesizer.synthesizeSonarWav(
            azimuth: alert.azimuth,
            distanceCm: alert.distanceCm,
            urgency: alert.urgency,
          )
        : _synthesizer.synthesizeSimpleBeepWav(
            frequencyHz: alert.urgency == AlertUrgency.critical ? 1450.0 : 880.0,
          );

    try {
      _isPlaying = true;
      await _playWav(wavBytes);
      // Bazı Android cihazlarda onPlayerComplete tetiklenmeyebilir;
      // kısa güvenlik sıfırlaması ekle.
      Future<void>.delayed(const Duration(milliseconds: 160), () {
        _isPlaying = false;
      });
    } catch (e, st) {
      log.warning('3BSes', 'playForAlert başarısız', e, st);
      _isPlaying = false;
    }
  }

  Future<void> _playWav(Uint8List wav, {double? volume}) => _player
      .play(BytesSource(wav), volume: volume)
      .timeout(playStartTimeout);

  /// Çalan herhangi bir sonar darbesini anında keser (TTS başlamadan önce çağrılır).
  Future<void> stop() async {
    _isPlaying = false;
    try {
      await _player.stop();
    } catch (e, st) {
      log.warning('3BSes', 'stop başarısız', e, st);
    }
  }

  /// Kısa arayüz sesini (earcon) çalar ve ses **tamamen bitince** döner.
  ///
  /// Mikrofon açılış sesi bu sayede STT başlamadan biter ve tanıyıcıya karışmaz.
  /// `onPlayerComplete` bazı Android cihazlarda gelmediği için bitiş, sesin
  /// bilinen süresi ve küçük bir pay ile beklenir.
  Future<void> playEarcon(Earcon earcon) async {
    if (_isDisposed) return;
    await stop();
    final wav = _synthesizer.synthesizeEarconWav(earcon);
    final waitFor =
        _synthesizer.earconDuration(earcon) + const Duration(milliseconds: 40);
    try {
      _isPlaying = true;
      await _playWav(wav, volume: 1.0);
      await Future<void>.delayed(waitFor);
    } catch (e) {
      log.warning('3BSes', 'Earcon çalınamadı (${earcon.name})', e);
    } finally {
      _isPlaying = false;
    }
  }

  /// Yön ve mesafeye göre tek bir 3B ses ipucu çalar (ör. Kayıp Eşya yönlendirmesi).
  ///
  /// Kulaklık takılıysa tam binaural ses (ITD + ILD), değilse hoparlörde
  /// mesafeyle tizleşen bip çalınır. Hoparlörde de yakınlık duyulabilir; yön
  /// bilgisi yalnızca kulaklıkla anlamlıdır. Sonar kapalıysa çalmaz.
  Future<void> playDirectionalCue({
    required double azimuthDeg,
    required double distanceM,
    AlertUrgency urgency = AlertUrgency.medium,
  }) async {
    if (_isDisposed || !_sonarEnabled || _isPlaying) return;
    final params = DirectionalCueParams.from(
      azimuthDeg: azimuthDeg,
      distanceM: distanceM,
      urgency: urgency,
    );
    final wav = isHeadphoneConnected
        ? _synthesizer.synthesizeSonarWav(
            azimuth: params.azimuth,
            distanceCm: params.distanceCm,
            urgency: params.urgency,
          )
        : _synthesizer.synthesizeSimpleBeepWav(
            frequencyHz: _synthesizer.frequencyForDistanceCm(params.distanceCm),
          );
    try {
      _isPlaying = true;
      await _playWav(wav);
      Future<void>.delayed(const Duration(milliseconds: 160), () {
        _isPlaying = false;
      });
    } catch (e, st) {
      _isPlaying = false;
      log.warning('3BSes', 'Yön ipucu çalınamadı', e, st);
    }
  }

  /// Kulaklık yön testinde manuel olarak Sol / Orta / Sağ 3B sonar çalar.
  Future<void> playTestCue({
    required double azimuth,
    int distanceCm = 110,
  }) async {
    if (_isDisposed) return;
    await stop();
    final wav = _synthesizer.synthesizeSonarWav(
      azimuth: azimuth,
      distanceCm: distanceCm,
      urgency: AlertUrgency.high,
      durationMs: 180,
    );
    try {
      _isPlaying = true;
      await _playWav(wav);
      Future<void>.delayed(const Duration(milliseconds: 220), () {
        _isPlaying = false;
      });
    } catch (e, st) {
      log.warning('3BSes', 'playTestCue başarısız', e, st);
      _isPlaying = false;
    }
  }

  /// Telefon düştüğünde kullanıcının telefonu sesten bulabilmesi için ayırt edici
  /// yüksek çift-tonlu bulucu sinyali periyodik olarak başlatır.
  Future<void> startDropBeacon() async {
    if (_isDisposed || _isDropBeaconActive) return;
    _isDropBeaconActive = true;
    await stop();
    final beaconWav = _synthesizer.synthesizeDropBeaconWav();
    const period = Duration(milliseconds: 1150);

    // Kulaklıkta duyulan ses telefonun yerini göstermez.
    if (defaultTargetPlatform == TargetPlatform.android &&
        await _speakerBeacon.start(beaconWav, period)) {
      _beaconOnSpeaker = true;
      // Başlarken durdurulduysa çalmaya devam etmesin.
      if (!_isDropBeaconActive) await stopDropBeacon();
      return;
    }

    Future<void> playPulse() async {
      if (_isDisposed || !_isDropBeaconActive) return;
      try {
        await _playWav(beaconWav, volume: 1.0);
      } catch (e, st) {
        log.warning('3BSes', 'playPulse başarısız', e, st);
      }
    }

    await playPulse();
    _dropBeaconTimer?.cancel();
    _dropBeaconTimer = Timer.periodic(period, (_) {
      unawaited(playPulse());
    });
  }

  /// Telefon bulucu sinyali durdurur (kullanıcı telefonu eline aldığında veya ekrana dokunduğunda).
  Future<void> stopDropBeacon() async {
    _isDropBeaconActive = false;
    _dropBeaconTimer?.cancel();
    _dropBeaconTimer = null;
    if (_beaconOnSpeaker) {
      _beaconOnSpeaker = false;
      await _speakerBeacon.stop();
    }
    await stop();
  }

  Future<void> dispose() async {
    _isDisposed = true;
    _isDropBeaconActive = false;
    _dropBeaconTimer?.cancel();
    if (_beaconOnSpeaker) await _speakerBeacon.stop();
    await _playerCompleteSub?.cancel();
    await _devicesSub?.cancel();
    await _outputModeController.close();
    try {
      await _player.dispose();
    } catch (e, st) {
      log.warning('3BSes', 'dispose başarısız', e, st);
    }
  }
}
