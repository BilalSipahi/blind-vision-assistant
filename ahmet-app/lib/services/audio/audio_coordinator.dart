import '../../core/models/obstacle_alert.dart';
import 'spatial_audio_service.dart';
import 'voice_assistant_service.dart';

/// Tek Ses Hakemi öncelik düzeyleri.
/// Yüksek öncelik yalnızca belirlenen kurallar dahilinde düşük önceliği keser;
/// hiçbir durumda iki ses (örn. 3B sonar + Türkçe TTS) aynı anda çalmaz.
enum AudioPriority {
  /// 3B mekansal sonar bip (en düşük öncelik; herhangi bir konuşma varken tamamen susar).
  sonar(0),

  /// Normal nesne, OCR metin veya TL para anonsu (devam eden konuşmayı asla kesmez).
  normalAnnouncement(1),

  /// < 100 cm acil engel uyarısı (normal anonsu/sonarı keser; kendi kendini kekeletmez).
  criticalObstacle(2),

  /// Kullanıcının doğrudan komutu (çift dokunma mod değişimi, Bas-Konuş cevabı, Harita).
  userInteraction(3);

  const AudioPriority(this.weight);
  final int weight;
}

/// Uygulamadaki TÜM ses çıkışlarını (Türkçe TTS, 3B Mekansal Sonar, Bas-Konuş)
/// tek bir kanalda toplayan **Tek Ses Hakemi (Audio Mutex)**.
///
/// Ses çatışmasını kökten çözen 4 kesin kural:
/// 1. Konuşma (TTS) sürerken ve bittikten sonraki `postSpeechGrace` (350 ms) boyunca
///    3B sonar kesinlikle susturulur.
/// 2. Aynı engel uyarısında hem konuşma hem sonar isteniyorsa **yalnızca konuşma** çalar;
///    sonar ve ses asla üst üste binmez.
/// 3. Normal uyarılar (`normalAnnouncement`) devam eden hiçbir konuşmayı kesmez.
/// 4. Kullanıcı etkileşimi (`userInteraction`) arka plandaki YOLO/OCR uyarıları
///    tarafından asla bölünmez.
class AudioCoordinator {
  AudioCoordinator({
    required Future<void> Function(String text, {required bool force}) onSpeak,
    required Future<void> Function() onStopSpeech,
    required bool Function() isSpeechActive,
    required Future<void> Function(ObstacleAlert alert) onPlaySonar,
    required Future<void> Function() onStopSonar,
    required bool Function() isListeningActive,
    this.postSpeechGrace = const Duration(milliseconds: 350),
    this.criticalInterruptCooldown = const Duration(milliseconds: 2000),
    DateTime Function()? clock,
  })  : _speakCallback = onSpeak,
        _stopSpeechCallback = onStopSpeech,
        _isSpeechActiveCallback = isSpeechActive,
        _playSonarCallback = onPlaySonar,
        _stopSonarCallback = onStopSonar,
        _isListeningActiveCallback = isListeningActive,
        _clock = clock ?? DateTime.now;

  /// Gerçek [VoiceAssistantService] ve [SpatialAudioService] ile hızlı kurulum.
  factory AudioCoordinator.fromServices({
    required VoiceAssistantService voice,
    required SpatialAudioService spatial,
  }) {
    late final AudioCoordinator coordinator;
    coordinator = AudioCoordinator(
      onSpeak: (text, {required bool force}) => voice.speak(text, force: force),
      onStopSpeech: voice.stopSpeaking,
      isSpeechActive: () => voice.isSpeaking,
      onPlaySonar: spatial.playForAlert,
      onStopSonar: spatial.stop,
      isListeningActive: () => voice.isListening,
    );
    voice.onSpeechFinished = coordinator.notifySpeechEnded;
    return coordinator;
  }

  final Future<void> Function(String text, {required bool force}) _speakCallback;
  final Future<void> Function() _stopSpeechCallback;
  final bool Function() _isSpeechActiveCallback;
  final Future<void> Function(ObstacleAlert alert) _playSonarCallback;
  final Future<void> Function() _stopSonarCallback;
  final bool Function() _isListeningActiveCallback;
  final Duration postSpeechGrace;
  final Duration criticalInterruptCooldown;
  final DateTime Function() _clock;

  AudioPriority _activeSpeechPriority = AudioPriority.sonar;
  DateTime? _lastSpeechEndedAt;
  DateTime? _lastCriticalSpokenAt;
  bool _manualListeningLock = false;

  /// TTS motoru konuşmayı bitirdiğinde çağrılır; 350 ms sessizlik tamponu başlatır.
  void notifySpeechEnded() {
    _activeSpeechPriority = AudioPriority.sonar;
    _lastSpeechEndedAt = _clock();
  }

  /// Bas-Konuş dinleme başlamadan hemen önce tüm sesleri (TTS + sonar) susturur.
  Future<void> beginListening() async {
    _manualListeningLock = true;
    _activeSpeechPriority = AudioPriority.sonar;
    await _stopSonarCallback();
    await _stopSpeechCallback();
  }

  /// Bas-Konuş dinleme bittiğinde ses kanalını serbest bırakır.
  void endListening() {
    _manualListeningLock = false;
  }

  bool get _isListening => _manualListeningLock || _isListeningActiveCallback();

  bool get _isInPostSpeechGrace {
    if (_lastSpeechEndedAt == null) return false;
    return _clock().difference(_lastSpeechEndedAt!) < postSpeechGrace;
  }

  /// Ses kanalı şu anda konuşma, dinleme veya konuşma-sonrası sessizlik
  /// tamponunda meşgulse `true` döner. [DecisionEngine] bu sayede konuşulmayan
  /// bir uyarının bekleme süresini (cooldown) boşa yakmaz.
  bool get isSpeechBusy =>
      _isListening || _isSpeechActiveCallback() || _isInPostSpeechGrace;

  /// Tekil Türkçe konuşma isteği (öncelik kurallarına göre çakışmasız yürütülür).
  /// Konuşma kabul edilirse `true`, çakışma önlemek için elenirse `false` döner.
  Future<bool> speak(
    String text, {
    required AudioPriority priority,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;

    // Mikrofon dinlerken sadece doğrudan kullanıcı geri bildirimi izinli
    if (_isListening && priority != AudioPriority.userInteraction) {
      return false;
    }

    final currentlySpeaking = _isSpeechActiveCallback();
    if (currentlySpeaking) {
      // Kullanıcı komutu konuşuyorsa arka plandaki HİÇBİR uyarı onu bölemez
      if (_activeSpeechPriority == AudioPriority.userInteraction &&
          priority != AudioPriority.userInteraction) {
        return false;
      }

      // Normal anonslar devam eden hiçbir konuşmayı kesmez (kuyruğa da yığmaz)
      if (priority == AudioPriority.normalAnnouncement) {
        return false;
      }

      // Acil engel uyarısı: başka bir acil uyarıyı 2 sn dolmadan kesip kekeleme yapma
      if (priority == AudioPriority.criticalObstacle &&
          _activeSpeechPriority == AudioPriority.criticalObstacle) {
        final now = _clock();
        if (_lastCriticalSpokenAt != null &&
            now.difference(_lastCriticalSpokenAt!) < criticalInterruptCooldown) {
          return false;
        }
      }
    }

    // Kesin tek ses: Konuşma başlamadan önce çalan sonarı mutlaka durdur
    await _stopSonarCallback();
    _activeSpeechPriority = priority;
    if (priority == AudioPriority.criticalObstacle) {
      _lastCriticalSpokenAt = _clock();
    }

    await _speakCallback(
      trimmed,
      force: priority.weight >= AudioPriority.criticalObstacle.weight,
    );
    return true;
  }

  /// Karar Motoru'ndan gelen engel uyarısını **yalnızca tek ses** kuralıyla çalar:
  /// - Konuşma gerekiyorsa YALNIZCA TTS çalar (sonar eşzamanlı çalmaz) ve
  ///   gerçekten konuşulduysa `true`, meşguliyetten elendiyse `false` döner.
  /// - Konuşma gerekmiyorsa ve ses kanalı tamamen boşsa YALNIZCA 3B sonar çalar.
  Future<bool> handleObstacleAlert(ObstacleAlert alert) async {
    if (_isListening) return false;

    if (alert.shouldSpeak && alert.spokenMessage != null) {
      final priority = alert.urgency == AlertUrgency.critical
          ? AudioPriority.criticalObstacle
          : AudioPriority.normalAnnouncement;
      final spoke = await speak(alert.spokenMessage!, priority: priority);
      // Aynı karede hem konuşma hem sonar çalınmaz -> sıfır ses çatışması!
      return spoke;
    }

    if (alert.shouldPlaySonar) {
      await playSonarIfSilent(alert);
    }
    return false;
  }

  /// Ses kanalı tamamen boşsa (ne konuşma ne dinleme ne de konuşma-sonrası tampon)
  /// 3B mekansal sonar çalar.
  Future<bool> playSonarIfSilent(ObstacleAlert alert) async {
    if (_isListening || _isSpeechActiveCallback() || _isInPostSpeechGrace) {
      return false;
    }
    await _playSonarCallback(alert);
    return true;
  }

  /// Tüm sesleri anında susturur.
  Future<void> silenceAll() async {
    _activeSpeechPriority = AudioPriority.sonar;
    await _stopSonarCallback();
    await _stopSpeechCallback();
  }
}
