import 'dart:async';

import '../../core/models/obstacle_alert.dart';
import '../logging/app_logger.dart';
import 'audio_types.dart';
import 'binaural_synthesizer.dart' show Earcon;
import 'haptic_service.dart';
import 'spatial_audio_service.dart';
import 'voice_assistant_service.dart';

export 'audio_types.dart';

/// Tek Ses Hakemi öncelik düzeyleri.
/// Yüksek öncelik yalnızca belirlenen kurallar dahilinde düşük önceliği keser;
/// hiçbir durumda iki ses (örn. 3B sonar + Türkçe TTS) aynı anda çalmaz.
enum AudioPriority {
  /// 3B mekansal sonar bip (en düşük öncelik; herhangi bir konuşma varken tamamen susar).
  sonar(0),

  /// Normal nesne, OCR metin veya TL para anonsu (devam eden konuşmayı asla kesmez).
  normalAnnouncement(1),

  /// < 100 cm acil engel uyarısı: devam eden normal anonsu ve kullanıcı
  /// etkileşimi cevabını keser; başka bir acil uyarıyı kesmez.
  criticalObstacle(2),

  /// Kritik sonuç: "eşya bulundu", alerjen uyarısı, kesinleşmiş para tutarı.
  /// Süren sıradan anonsu ve cevabı keser; acil engel uyarısını kesmez.
  criticalResult(3),

  /// Kullanıcının doğrudan komutu (çift dokunma mod değişimi, Bas-Konuş cevabı, Harita).
  userInteraction(3);

  const AudioPriority(this.weight);
  final int weight;
}

/// Uygulamadaki TÜM ses çıkışlarını (Türkçe TTS, 3B Mekansal Sonar, Bas-Konuş)
/// tek bir kanalda toplayan **Tek Ses Hakemi (Audio Mutex)**.
///
/// Kurallar:
/// 1. Konuşma (TTS) sürerken ve bittikten sonraki `postSpeechGrace` (350 ms) boyunca
///    3B sonar kesinlikle susturulur.
/// 2. Aynı engel uyarısında hem konuşma hem sonar isteniyorsa **yalnızca konuşma** çalar.
/// 3. Normal uyarılar (`normalAnnouncement`) devam eden hiçbir konuşmayı kesmez.
/// 4. Acil uyarı (`criticalObstacle`) devam eden normal anonsu ve kullanıcı
///    etkileşimi cevabını keser; başka bir acil uyarıyı kesmez. Art arda kesmeler
///    `criticalInterruptCooldown` ile sınırlanır. Mikrofon dinlerken acil uyarı
///    konuşulmaz (titreşim ve sonar sürer).
/// 5. Kullanıcı etkileşimi (`userInteraction`) normal anonslar tarafından bölünmez.
/// 6. Ekran okuyucu (TalkBack) açıkken TTS kullanılmaz: cümle [screenReaderSink]
///    ile ekrandaki canlı bölgeye yazılır ve ekran okuyucu onu kendi sesiyle
///    okur; iki ses üst üste binmez. Öncelik kuralları aynen geçerlidir; ekran
///    okuyucunun okuma süresi metin uzunluğundan tahmin edilir.
/// 7. Mikrofon kilidi yalnızca [beginListening] ile kapanır ve yalnızca [endListening]
///    ile (oturum başına bir kez) açılır; emniyet zamanlayıcısı kilidin asılı
///    kalmasını engeller.
class AudioCoordinator {
  AudioCoordinator({
    required Future<SpeakOutcome> Function(String text, {required bool force})
        onSpeak,
    required Future<void> Function() onStopSpeech,
    required bool Function() isSpeechActive,
    required Future<void> Function(ObstacleAlert alert) onPlaySonar,
    required Future<void> Function() onStopSonar,
    Future<void> Function(Earcon earcon)? onPlayEarcon,
    Future<void> Function(double azimuthDeg, double distanceM, AlertUrgency urgency)?
        onPlayDirectionalCue,
    Future<void> Function(String text, AudioPriority priority)?
        onSpeechUnavailable,
    this.postSpeechGrace = const Duration(milliseconds: 350),
    this.criticalInterruptCooldown = const Duration(milliseconds: 2000),
    this.listeningSafetyTimeout = const Duration(seconds: 15),
    this.earconTimeout = const Duration(seconds: 2),
    this.stopTimeout = const Duration(milliseconds: 800),
    this.noResultMessage = 'Seni duyamadım, tekrar sorar mısın?',
    this.startFailedMessage =
        'Mikrofon başlatılamadı. Lütfen mikrofon iznini kontrol edin.',
    this.errorMessage = 'Konuşma tanıma cevap vermedi, tekrar dener misin?',
    this.networkUnavailableMessage =
        'İnternet bağlantısı yok, sesli komut şu an çalışmıyor. Dokunarak devam edebilirsin.',
    this.microphoneDeniedMessage =
        'Mikrofon izni yok. Telefonun ayarlarından BlindVision için mikrofon iznini aç.',
    this.onDeviceUnavailableMessage =
        '$onlineSpeechNotice İzin vermek için yeniden uzun bas. '
            'Vazgeçersen internetli konuşmayı kapat de.',
    DateTime Function()? clock,
  })  : _speakCallback = onSpeak,
        _stopSpeechCallback = onStopSpeech,
        _isSpeechActiveCallback = isSpeechActive,
        _playSonarCallback = onPlaySonar,
        _stopSonarCallback = onStopSonar,
        _playEarconCallback = onPlayEarcon,
        _playDirectionalCueCallback = onPlayDirectionalCue,
        _speechUnavailableCallback = onSpeechUnavailable,
        _clock = clock ?? DateTime.now;

  /// Gerçek [VoiceAssistantService], [SpatialAudioService] ve [HapticService] ile kurulum.
  factory AudioCoordinator.fromServices({
    required VoiceAssistantService voice,
    required SpatialAudioService spatial,
    HapticService? haptics,
  }) {
    late final AudioCoordinator coordinator;
    coordinator = AudioCoordinator(
      onSpeak: (text, {required bool force}) => voice.speak(
        text,
        force: force,
        quiet: coordinator.quietSpeech?.call(text) ?? false,
      ),
      onStopSpeech: voice.stopSpeaking,
      isSpeechActive: () => voice.isSpeaking,
      onPlaySonar: spatial.playForAlert,
      onStopSonar: spatial.stop,
      onPlayEarcon: spatial.playEarcon,
      onPlayDirectionalCue: (azimuthDeg, distanceM, urgency) =>
          spatial.playDirectionalCue(
            azimuthDeg: azimuthDeg,
            distanceM: distanceM,
            urgency: urgency,
          ),
      onSpeechUnavailable: (text, priority) async {
        final critical = priority == AudioPriority.criticalObstacle;
        log.warning('Ses', 'TTS yok, bip + titreşim yedeği çalınıyor (${priority.name})');
        await Future.wait(<Future<void>>[
          spatial.playEarcon(
            critical ? Earcon.speechFallbackCritical : Earcon.speechFallback,
          ),
          if (haptics != null) haptics.triggerSpeechFallback(critical: critical),
        ]);
      },
    );
    voice.onSpeechFinished = coordinator.notifySpeechEnded;
    return coordinator;
  }

  final Future<SpeakOutcome> Function(String text, {required bool force})
      _speakCallback;
  final Future<void> Function() _stopSpeechCallback;
  final bool Function() _isSpeechActiveCallback;
  final Future<void> Function(ObstacleAlert alert) _playSonarCallback;
  final Future<void> Function() _stopSonarCallback;
  final Future<void> Function(Earcon earcon)? _playEarconCallback;
  final Future<void> Function(double azimuthDeg, double distanceM, AlertUrgency urgency)?
      _playDirectionalCueCallback;
  final Future<void> Function(String text, AudioPriority priority)?
      _speechUnavailableCallback;

  /// İzin cümlesinin en önemli kısmı: başta söylenir, duyulmadan izin sayılmaz.
  static const String onlineSpeechNotice =
      'Sesin internetteki konuşma hizmetine gidecek.';

  final String onDeviceUnavailableMessage;
  final String errorMessage;
  final String networkUnavailableMessage;
  final String microphoneDeniedMessage;
  final Duration postSpeechGrace;
  final Duration criticalInterruptCooldown;
  final Duration listeningSafetyTimeout;

  /// Kısa ses bu sürede bitmezse beklenmez: çalınamayan bir bip mikrofonun
  /// açılmasını veya konuşmayı engellememeli.
  final Duration earconTimeout;

  /// Susturma çağrısı bu sürede bitmezse beklenmez: takılan bir ses çalar,
  /// basışı cevapsız bırakmamalı.
  final Duration stopTimeout;
  final String noResultMessage;
  final String startFailedMessage;
  final DateTime Function() _clock;

  AudioPriority _activeSpeechPriority = AudioPriority.sonar;

  /// Ekran okuyucu açıkken konuşma yerine çağrılır (ekrandaki canlı bölge).
  void Function(String text, AudioPriority priority)? screenReaderSink;

  bool _screenReaderActive = false;

  /// Ekran okuyucu (TalkBack) açık mı? Açıkken ve [screenReaderSink] varsa TTS
  /// kullanılmaz.
  bool get screenReaderActive => _screenReaderActive;
  set screenReaderActive(bool value) {
    if (value == _screenReaderActive) return;
    _screenReaderActive = value;
    log.info(
      'Ses',
      value
          ? 'Ekran okuyucu açık: TTS yerine ekran okuyucu konuşur'
          : 'Ekran okuyucu kapandı: TTS geri açıldı',
    );
    _screenReaderBusyUntil = null;
    // Ekran okuyucu yeni açıldıysa yarım kalan TTS onunla üst üste binmesin.
    if (value) unawaited(_stopSpeechCallback());
  }

  /// Ekran okuyucunun son cümleyi okumayı bitireceği tahmini an.
  DateTime? _screenReaderBusyUntil;

  /// Ekran okuyucunun bir cümleyi okuma süresi tahmini (varsayılan hızda
  /// saniyede ~14 harf). Bu süre boyunca kanal "konuşuyor" sayılır.
  static Duration estimateScreenReaderDuration(String text) =>
      Duration(milliseconds: 600 + text.length * 70);

  /// TTS veya ekran okuyucu şu anda konuşuyor mu?
  bool get _isSpeechActive {
    if (_isSpeechActiveCallback()) return true;
    final until = _screenReaderBusyUntil;
    if (until == null) return false;
    if (_clock().isBefore(until)) return true;
    // Okuma bitti: TTS'in bitiş olayının karşılığı.
    _screenReaderBusyUntil = null;
    notifySpeechEnded();
    _lastSpeechEndedAt = until;
    return false;
  }
  DateTime? _lastSpeechEndedAt;
  DateTime? _lastCriticalInterruptAt;

  bool _manualListeningLock = false;
  bool _outputSuspended = false;
  int _listeningSession = 0;
  Timer? _listeningSafetyTimer;

  /// Her dinleme oturumu bittiğinde (hangi nedenle olursa olsun) **bir kez** çağrılır.
  /// Arayüz durumu, titreşim ve gerekiyorsa STT motorunun durdurulması buradan yapılır.
  void Function(int session, ListeningEndReason reason)? onListeningEnded;

  /// Söylenmeden hemen önce cümleyi değiştirir (gizli modda tutarı çıkarır).
  /// Bütün sesler buradan geçtiği için hiçbir cümle atlanmaz.
  String Function(String text)? speechFilter;

  /// Bu cümle kısık sesle mi söylensin?
  bool Function(String text)? quietSpeech;

  /// Bir cümle gerçekten başladı; [speechFilter]'dan önceki hâliyle verilir.
  void Function(String text)? onSpeechStarted;

  AudioPriority get activeSpeechPriority => _activeSpeechPriority;

  /// İlaç alarmı (Android tarafında) çalıyor mu? Çalarken normal anons ve sonar
  /// beklenir; acil engel uyarısı ve kullanıcıya cevap beklemez.
  bool externalAlarmActive = false;

  /// Telefon çağrısı / sistem kesintisi nedeniyle tüm ses çıkışı askıda mı?
  bool get isOutputSuspended => _outputSuspended;

  /// Tüm ses çıkışını askıya alır (çağrı başladı). Askıdayken hiçbir konuşma,
  /// sonar veya earcon çalmaz; karar motoru da bekleme sürelerini yakmaz.
  Future<void> suspendOutput() async {
    if (_outputSuspended) return;
    _outputSuspended = true;
    log.info('Ses', 'Ses çıkışı askıya alındı');
    await silenceAll();
  }

  /// Askıdaki ses çıkışını yeniden açar (çağrı bitti).
  void resumeOutput() {
    if (!_outputSuspended) return;
    _outputSuspended = false;
    _lastSpeechEndedAt = null;
    log.info('Ses', 'Ses çıkışı yeniden açıldı');
  }

  /// Mikrofon kilidi şu anda kapalı mı (Bas-Konuş oturumu açık mı)?
  bool get isListening => _manualListeningLock;

  /// Açık dinleme oturumunun numarası; açılış sesi çalarken de bilinir.
  int? get openListeningSession => _manualListeningLock ? _listeningSession : null;

  /// [session] hâlâ açık olan dinleme oturumu mu?
  bool isListeningSession(int session) =>
      _manualListeningLock && session == _listeningSession;

  /// TTS motoru konuşmayı bitirdiğinde çağrılır; 350 ms sessizlik tamponu başlatır.
  void notifySpeechEnded() {
    _activeSpeechPriority = AudioPriority.sonar;
    _lastSpeechEndedAt = _clock();
  }

  /// Bas-Konuş dinleme oturumunu açar: tüm sesleri (TTS + sonar) susturur,
  /// mikrofon açılış earcon'unu **sonuna kadar** çalar ve oturum numarasını döner.
  ///
  /// Dönen numara [endListening]'e verilmelidir. Hiçbir bitiş olayı gelmezse
  /// [listeningSafetyTimeout] sonunda oturum [ListeningEndReason.timeout] ile kapanır.
  Future<int> beginListening() async {
    if (_manualListeningLock) {
      await endListening(_listeningSession, ListeningEndReason.cancelled);
    }
    final session = ++_listeningSession;
    _manualListeningLock = true;
    _activeSpeechPriority = AudioPriority.sonar;
    _screenReaderBusyUntil = null;
    _listeningSafetyTimer?.cancel();
    _listeningSafetyTimer = Timer(listeningSafetyTimeout, () {
      unawaited(endListening(session, ListeningEndReason.timeout));
    });
    await _stopSonar();
    await _stopSpeech();
    // Açılış sesi STT başlamadan tamamen biter; tanıyıcı kendi bip'imizi duymaz.
    await _playEarcon(Earcon.listenStart);
    return session;
  }

  /// Dinleme oturumunu kapatır ve mikrofon kilidini açar. **Tek kapanış noktası.**
  ///
  /// Aynı oturum için yalnızca ilk çağrı etkilidir ve `true` döner; sonraki
  /// çağrılar (ör. emniyet zamanlayıcısından sonra gelen geç STT olayı) `false` döner.
  /// Kapanış earcon'u çalınır; sonuç alınamadıysa kullanıcıya sesli bildirilir.
  Future<bool> endListening(int session, ListeningEndReason reason) async {
    if (!isListeningSession(session)) return false;
    _manualListeningLock = false;
    _listeningSafetyTimer?.cancel();
    _listeningSafetyTimer = null;

    onListeningEnded?.call(session, reason);

    await _playEarcon(Earcon.listenStop);

    final message = switch (reason) {
      ListeningEndReason.noSpeech || ListeningEndReason.timeout => noResultMessage,
      ListeningEndReason.error => errorMessage,
      ListeningEndReason.networkUnavailable => networkUnavailableMessage,
      ListeningEndReason.microphoneDenied => microphoneDeniedMessage,
      ListeningEndReason.startFailed => startFailedMessage,
      ListeningEndReason.onDeviceUnavailable => onDeviceUnavailableMessage,
      ListeningEndReason.result || ListeningEndReason.cancelled => null,
    };
    if (message != null) {
      await speak(message, priority: AudioPriority.userInteraction);
    }
    return true;
  }

  /// Kısa arayüz sesini (mod değişimi, hata) çalar; sonar susturulur.
  /// Dinleme sürerken çalmaz (mikrofon kendi sesimizi duymasın).
  Future<void> playCue(Earcon earcon) async {
    if (_manualListeningLock || _outputSuspended) return;
    await _stopSonar();
    await _playEarcon(earcon);
  }

  Future<void> _stopSonar() => _stopWithin(_stopSonarCallback, 'Sonar');

  Future<void> _stopSpeech() => _stopWithin(_stopSpeechCallback, 'Konuşma');

  Future<void> _stopWithin(Future<void> Function() stop, String what) async {
    try {
      await stop().timeout(stopTimeout);
    } catch (e) {
      log.warning('Ses', '$what susturulamadı', e);
    }
  }

  Future<void> _playEarcon(Earcon earcon) async {
    final play = _playEarconCallback;
    if (play == null) return;
    try {
      await play(earcon).timeout(earconTimeout);
    } catch (e) {
      log.warning('Ses', 'Earcon çalınamadı (${earcon.name})', e);
    }
  }

  bool get _isInPostSpeechGrace {
    if (_lastSpeechEndedAt == null) return false;
    return _clock().difference(_lastSpeechEndedAt!) < postSpeechGrace;
  }

  /// Devam eden konuşmayı acil uyarı kesebilir mi?
  /// Çalan konuşma başka bir acil uyarı değilse (normal anons veya kullanıcı
  /// etkileşimi cevabı) ve son acil kesmeden bu yana
  /// [criticalInterruptCooldown] geçtiyse.
  bool get _canCriticalInterruptCurrentSpeech {
    if (_activeSpeechPriority == AudioPriority.criticalObstacle) return false;
    final last = _lastCriticalInterruptAt;
    return last == null ||
        _clock().difference(last) >= criticalInterruptCooldown;
  }

  /// Ses kanalı şu anda konuşma, dinleme veya konuşma-sonrası sessizlik
  /// tamponunda meşgulse `true` döner. [DecisionEngine] bu sayede konuşulmayan
  /// bir uyarının bekleme süresini (cooldown) boşa yakmaz.
  bool get isSpeechBusy =>
      _outputSuspended ||
      externalAlarmActive ||
      _manualListeningLock ||
      _isSpeechActive ||
      _isInPostSpeechGrace;

  /// Acil uyarı için ses kanalı meşgul mü?
  ///
  /// Dinleme sürüyorsa, başka bir acil uyarı konuşuluyorsa veya acil kesme
  /// bekleme süresi dolmadıysa `true`. Normal anons veya kullanıcı etkileşimi
  /// cevabı sürerken `false` döner, çünkü acil uyarı onları kesebilir.
  bool get isCriticalSpeechBusy {
    if (_outputSuspended || _manualListeningLock) return true;
    if (!_isSpeechActive) return false;
    return !_canCriticalInterruptCurrentSpeech;
  }

  /// Tekil Türkçe konuşma isteği (öncelik kurallarına göre çakışmasız yürütülür).
  ///
  /// - Kullanıcı etkileşimi ([AudioPriority.userInteraction]) her konuşmayı keser.
  /// - Acil uyarı ([AudioPriority.criticalObstacle]) normal anonsu ve kullanıcı
  ///   etkileşimi cevabını keser; başka bir acil uyarıyı kesmez.
  /// - Normal anons hiçbir konuşmayı kesmez ve 350 ms nefes boşluğunu bekler.
  ///
  /// Konuşma kabul edildiyse (veya TTS yokken bip + titreşimle iletildiyse) `true`,
  /// kanal meşgul olduğu için beklemeye alındıysa `false` döner.
  Future<bool> speak(
    String text, {
    required AudioPriority priority,
  }) async {
    final original = text.trim();
    if (original.isEmpty) return false;
    final trimmed = speechFilter?.call(original) ?? original;
    if (_outputSuspended) return false;

    // Mikrofon dinlerken sadece doğrudan kullanıcı geri bildirimi izinli
    if (_manualListeningLock && priority != AudioPriority.userInteraction) {
      return false;
    }

    if (externalAlarmActive && priority == AudioPriority.normalAnnouncement) {
      return false;
    }

    var interrupt = false;
    if (_isSpeechActive) {
      if (priority == AudioPriority.userInteraction ||
          (priority == AudioPriority.criticalResult &&
              _activeSpeechPriority != AudioPriority.criticalObstacle)) {
        interrupt = true;
      } else if (priority == AudioPriority.criticalObstacle &&
          _canCriticalInterruptCurrentSpeech) {
        interrupt = true;
        _lastCriticalInterruptAt = _clock();
      } else {
        return false;
      }
    } else if (_isInPostSpeechGrace &&
        priority.weight < AudioPriority.criticalObstacle.weight) {
      // İki normal cümle arasında kısa nefes boşluğu (350 ms) bırak
      return false;
    }

    // Kesin tek ses: Konuşma başlamadan önce çalan sonarı mutlaka durdur
    await _stopSonar();
    _activeSpeechPriority = priority;

    final sink = screenReaderSink;
    if (_screenReaderActive && sink != null) {
      sink(trimmed, priority);
      _screenReaderBusyUntil = _clock().add(
        estimateScreenReaderDuration(trimmed),
      );
      onSpeechStarted?.call(original);
      return true;
    }

    final outcome = await _speakCallback(
      trimmed,
      force: interrupt || priority == AudioPriority.userInteraction,
    );

    switch (outcome) {
      case SpeakOutcome.started:
        onSpeechStarted?.call(original);
        return true;
      case SpeakOutcome.skippedBusy:
        _activeSpeechPriority = AudioPriority.sonar;
        return false;
      case SpeakOutcome.unavailable:
        _activeSpeechPriority = AudioPriority.sonar;
        final fallback = _speechUnavailableCallback;
        if (fallback == null) return false;
        try {
          await fallback(trimmed, priority);
        } catch (e) {
          log.error('Ses', 'TTS yedeği çalınamadı', e);
          return false;
        }
        // Mesaj bip + titreşimle iletildi; aynı uyarı her karede tekrar denenmesin.
        return true;
    }
  }

  /// Karar Motoru'ndan gelen engel uyarısını **yalnızca tek ses** kuralıyla çalar:
  /// - Konuşma gerekiyorsa YALNIZCA TTS çalar (sonar eşzamanlı çalmaz) ve
  ///   gerçekten konuşulduysa `true`, meşguliyetten elendiyse `false` döner.
  /// - Konuşma gerekmiyorsa ve ses kanalı tamamen boşsa YALNIZCA 3B sonar çalar.
  Future<bool> handleObstacleAlert(ObstacleAlert alert) async {
    if (_manualListeningLock) return false;

    if (alert.shouldSpeak && alert.spokenMessage != null) {
      final priority = alert.urgency == AlertUrgency.critical
          ? AudioPriority.criticalObstacle
          : AudioPriority.normalAnnouncement;
      return speak(alert.spokenMessage!, priority: priority);
    }

    if (alert.shouldPlaySonar) {
      await playSonarIfSilent(alert);
    }
    return false;
  }

  /// Ses kanalı tamamen boşsa (ne konuşma ne dinleme ne de konuşma-sonrası tampon)
  /// 3B mekansal sonar çalar.
  Future<bool> playSonarIfSilent(ObstacleAlert alert) async {
    if (isSpeechBusy) return false;
    await _playSonarCallback(alert);
    return true;
  }

  /// Ses kanalı tamamen boşsa yön + mesafe ipucu çalar (konuşmayla asla çakışmaz).
  Future<bool> playDirectionalCueIfSilent({
    required double azimuthDeg,
    required double distanceM,
    AlertUrgency urgency = AlertUrgency.medium,
  }) async {
    final play = _playDirectionalCueCallback;
    if (play == null || isSpeechBusy) return false;
    try {
      await play(azimuthDeg, distanceM, urgency);
      return true;
    } catch (e, st) {
      log.warning('Ses', 'Yön ipucu çalınamadı', e, st);
      return false;
    }
  }

  /// Tüm sesleri anında susturur.
  Future<void> silenceAll() async {
    _activeSpeechPriority = AudioPriority.sonar;
    _screenReaderBusyUntil = null;
    await _stopSonar();
    await _stopSpeech();
  }

  /// Bekleyen emniyet zamanlayıcısını temizler.
  void dispose() {
    _listeningSafetyTimer?.cancel();
    _listeningSafetyTimer = null;
  }
}
