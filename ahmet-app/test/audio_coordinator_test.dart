import 'package:blindvision/core/models/obstacle_alert.dart';
import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:blindvision/services/audio/binaural_synthesizer.dart';
import 'package:flutter_test/flutter_test.dart';

/// TTS, sonar ve earcon çağrılarını kaydeden sahte ses donanımı.
class _FakeAudio {
  _FakeAudio({this.ttsAvailable = true});

  bool ttsAvailable;
  bool speaking = false;
  DateTime now = DateTime(2026, 12, 22, 10, 0, 0);

  final List<String> spoken = <String>[];
  final List<bool> forceFlags = <bool>[];
  final List<String> events = <String>[];
  final List<Earcon> earcons = <Earcon>[];
  final List<({String text, AudioPriority priority})> fallbacks =
      <({String text, AudioPriority priority})>[];
  int sonarCount = 0;
  int stopSonarCount = 0;
  int stopSpeechCount = 0;

  late final AudioCoordinator coordinator;

  AudioCoordinator build({
    Duration listeningSafetyTimeout = const Duration(seconds: 15),
  }) {
    coordinator = AudioCoordinator(
      onSpeak: (text, {required bool force}) async {
        if (!ttsAvailable) return SpeakOutcome.unavailable;
        speaking = true;
        spoken.add(text);
        forceFlags.add(force);
        events.add('speak:$text');
        return SpeakOutcome.started;
      },
      onStopSpeech: () async {
        speaking = false;
        stopSpeechCount++;
        events.add('stopSpeech');
      },
      isSpeechActive: () => speaking,
      onPlaySonar: (_) async => sonarCount++,
      onStopSonar: () async {
        stopSonarCount++;
        events.add('stopSonar');
      },
      onPlayEarcon: (earcon) async {
        earcons.add(earcon);
        events.add('earcon:${earcon.name}');
      },
      onSpeechUnavailable: (text, priority) async {
        fallbacks.add((text: text, priority: priority));
      },
      listeningSafetyTimeout: listeningSafetyTimeout,
      clock: () => now,
    );
    return coordinator;
  }

  /// TTS motorunun cümleyi bitirmesini ve [gap] kadar zaman geçmesini taklit eder.
  void finishSpeech({Duration gap = const Duration(milliseconds: 400)}) {
    speaking = false;
    coordinator.notifySpeechEnded();
    now = now.add(gap);
  }
}

ObstacleAlert _alert({
  required bool shouldSpeak,
  required bool shouldPlaySonar,
  AlertUrgency urgency = AlertUrgency.high,
  String? message,
}) {
  return ObstacleAlert(
    objectLabel: 'sandalye',
    distanceCm: urgency == AlertUrgency.critical ? 70 : 150,
    azimuth: 0.3,
    directionText: 'Önünde',
    urgency: urgency,
    shouldSpeak: shouldSpeak,
    shouldVibrate: urgency == AlertUrgency.critical,
    shouldPlaySonar: shouldPlaySonar,
    isUltrasonicFused: false,
    isTransparentObstacleWarning: false,
    spokenMessage: message,
  );
}

void main() {
  group('AudioCoordinator — tek ses kuralları', () {
    test('aynı engel uyarısında hem konuşma hem sonar isteniyorsa YALNIZCA konuşma çalar', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();

      await coordinator.handleObstacleAlert(
        _alert(
          shouldSpeak: true,
          shouldPlaySonar: true,
          message: 'Önünde 1.5 metrede sandalye',
        ),
      );

      expect(audio.spoken, <String>['Önünde 1.5 metrede sandalye']);
      expect(audio.sonarCount, 0);
      expect(audio.stopSonarCount, 1);
    });

    test('konuşma sürerken ve bittikten sonraki 350 ms tamponda 3B sonar tamamen susar', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();
      final sonarOnly = _alert(
        shouldSpeak: false,
        shouldPlaySonar: true,
        urgency: AlertUrgency.medium,
      );

      await coordinator.speak('Mod değişti', priority: AudioPriority.userInteraction);
      expect(await coordinator.playSonarIfSilent(sonarOnly), isFalse);

      audio.finishSpeech(gap: const Duration(milliseconds: 150));
      expect(await coordinator.playSonarIfSilent(sonarOnly), isFalse);

      audio.now = audio.now.add(const Duration(milliseconds: 250));
      expect(await coordinator.playSonarIfSilent(sonarOnly), isTrue);
      expect(audio.sonarCount, 1);
    });

    test('normal anons normal anonsu kesmez; kullanıcı komutu keser; acil uyarı kullanıcı komutunu keser', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();

      expect(
        await coordinator.speak('Önünde masa', priority: AudioPriority.normalAnnouncement),
        isTrue,
      );
      expect(
        await coordinator.speak('Sağında sandalye', priority: AudioPriority.normalAnnouncement),
        isFalse,
      );
      expect(
        await coordinator.speak('Market modu devrede.', priority: AudioPriority.userInteraction),
        isTrue,
      );
      expect(
        await coordinator.speak('Dikkat, önünde sandalye, 0.7 metre.', priority: AudioPriority.criticalObstacle),
        isTrue,
      );

      expect(audio.spoken, <String>[
        'Önünde masa',
        'Market modu devrede.',
        'Dikkat, önünde sandalye, 0.7 metre.',
      ]);
      expect(audio.forceFlags.last, isTrue);
      expect(coordinator.activeSpeechPriority, AudioPriority.criticalObstacle);
    });

    test('kullanıcı cevabını kesen acil uyarı bekleme süresine uyar; acil uyarıyı acil uyarı kesmez', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();

      await coordinator.speak('Para modu devrede.', priority: AudioPriority.userInteraction);
      expect(coordinator.isCriticalSpeechBusy, isFalse);
      expect(
        await coordinator.speak('Dikkat, önünde direk!', priority: AudioPriority.criticalObstacle),
        isTrue,
      );
      // Çalan acil uyarıyı ikinci bir acil uyarı kesmez.
      expect(coordinator.isCriticalSpeechBusy, isTrue);
      expect(
        await coordinator.speak('Dikkat, solda basamak!', priority: AudioPriority.criticalObstacle),
        isFalse,
      );
      expect(audio.spoken.last, 'Dikkat, önünde direk!');
    });
  });

  group('AudioCoordinator — acil uyarı önceliği', () {
    test('acil uyarı devam eden normal anonsu keser (force ile)', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();

      await coordinator.speak('Sağında dolap, 1.8 metre.', priority: AudioPriority.normalAnnouncement);
      audio.now = audio.now.add(const Duration(milliseconds: 300));

      expect(coordinator.isCriticalSpeechBusy, isFalse);
      expect(
        await coordinator.speak('Dikkat, önünde merdiven!', priority: AudioPriority.criticalObstacle),
        isTrue,
      );
      expect(audio.spoken, <String>['Sağında dolap, 1.8 metre.', 'Dikkat, önünde merdiven!']);
      expect(audio.forceFlags, <bool>[false, true]);
      expect(coordinator.activeSpeechPriority, AudioPriority.criticalObstacle);
    });

    test('acil uyarı başka bir acil uyarıyı kesmez; cümle bitince sıradaki acil uyarı okunur', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();

      expect(
        await coordinator.speak('Dikkat, önünde masa, 0.8 metre.', priority: AudioPriority.criticalObstacle),
        isTrue,
      );
      expect(coordinator.isCriticalSpeechBusy, isTrue);

      audio.now = audio.now.add(const Duration(milliseconds: 500));
      expect(
        await coordinator.speak('Dikkat, solunda yakın nesne var.', priority: AudioPriority.criticalObstacle),
        isFalse,
      );
      audio.now = audio.now.add(const Duration(milliseconds: 2500));
      expect(
        await coordinator.speak('Dikkat, önünde merdiven!', priority: AudioPriority.criticalObstacle),
        isFalse,
      );

      audio.finishSpeech();
      expect(
        await coordinator.speak('Dikkat, önünde merdiven!', priority: AudioPriority.criticalObstacle),
        isTrue,
      );
      expect(audio.spoken, <String>[
        'Dikkat, önünde masa, 0.8 metre.',
        'Dikkat, önünde merdiven!',
      ]);
    });

    test('acil uyarı 350 ms nefes boşluğunu beklemez, normal anons bekler', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();

      await coordinator.speak('Önünde masa', priority: AudioPriority.normalAnnouncement);
      audio.finishSpeech(gap: const Duration(milliseconds: 100));

      expect(
        await coordinator.speak('Sağında sandalye', priority: AudioPriority.normalAnnouncement),
        isFalse,
      );
      expect(
        await coordinator.speak('Dikkat, önünde çukur!', priority: AudioPriority.criticalObstacle),
        isTrue,
      );
    });

    test('art arda acil kesmeler criticalInterruptCooldown (2 sn) ile sınırlanır', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();

      // t=0: normal anons, acil uyarı keser
      await coordinator.speak('Sağında dolap.', priority: AudioPriority.normalAnnouncement);
      expect(
        await coordinator.speak('Dikkat, önünde engel.', priority: AudioPriority.criticalObstacle),
        isTrue,
      );
      audio.finishSpeech(gap: const Duration(milliseconds: 400));

      // t=0.4 sn: yeni normal anons başladı, 1 sn sonra gelen acil uyarı henüz kesemez
      await coordinator.speak('Solunda kapı.', priority: AudioPriority.normalAnnouncement);
      audio.now = audio.now.add(const Duration(milliseconds: 600));
      expect(coordinator.isCriticalSpeechBusy, isTrue);
      expect(
        await coordinator.speak('Dikkat, önünde sandalye.', priority: AudioPriority.criticalObstacle),
        isFalse,
      );

      // t=2.1 sn: bekleme süresi doldu, artık keser
      audio.now = audio.now.add(const Duration(milliseconds: 1100));
      expect(coordinator.isCriticalSpeechBusy, isFalse);
      expect(
        await coordinator.speak('Dikkat, önünde sandalye.', priority: AudioPriority.criticalObstacle),
        isTrue,
      );
    });

    test('acil engel uyarısı handleObstacleAlert üzerinden normal anonsu keser', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();

      await coordinator.handleObstacleAlert(
        _alert(shouldSpeak: true, shouldPlaySonar: true, message: 'Önünde masa, 1.5 metre.'),
      );
      final spoke = await coordinator.handleObstacleAlert(
        _alert(
          shouldSpeak: true,
          shouldPlaySonar: true,
          urgency: AlertUrgency.critical,
          message: 'Dikkat, önünde sandalye, 0.7 metre.',
        ),
      );

      expect(spoke, isTrue);
      expect(audio.spoken.last, 'Dikkat, önünde sandalye, 0.7 metre.');
      expect(audio.sonarCount, 0);
    });
  });

  group('AudioCoordinator — mikrofon kilidi', () {
    test('Bas-Konuş sırasında tüm arka plan sesleri ve sonar (acil dahil) susar', () async {
      final audio = _FakeAudio()..speaking = true;
      final coordinator = audio.build();

      final session = await coordinator.beginListening();
      expect(audio.stopSpeechCount, 1);
      expect(audio.stopSonarCount, 1);
      expect(coordinator.isListening, isTrue);
      expect(coordinator.isCriticalSpeechBusy, isTrue);

      final spoke = await coordinator.handleObstacleAlert(
        _alert(
          shouldSpeak: true,
          shouldPlaySonar: true,
          urgency: AlertUrgency.critical,
          message: 'Dikkat, önünde sandalye, 0.7 metre.',
        ),
      );
      expect(spoke, isFalse);
      expect(audio.spoken, isEmpty);
      expect(audio.sonarCount, 0);

      await coordinator.endListening(session, ListeningEndReason.cancelled);
    });

    test('açılış earcon\'u sesler susturulduktan sonra çalar ve beginListening dönmeden biter', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();

      await coordinator.beginListening();
      audio.events.add('stt-start');

      expect(audio.events, <String>[
        'stopSonar',
        'stopSpeech',
        'earcon:listenStart',
        'stt-start',
      ]);
    });

    test('sessizlikten sonra kilit açılır, "Seni duyamadım" denir ve engel uyarısı yeniden konuşur', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();

      final session = await coordinator.beginListening();
      expect(
        await coordinator.handleObstacleAlert(
          _alert(shouldSpeak: true, shouldPlaySonar: false, message: 'Önünde masa, 1.4 metre.'),
        ),
        isFalse,
      );

      expect(await coordinator.endListening(session, ListeningEndReason.noSpeech), isTrue);
      expect(coordinator.isListening, isFalse);
      expect(audio.earcons, <Earcon>[Earcon.listenStart, Earcon.listenStop]);
      expect(audio.spoken, <String>['Seni duyamadım, tekrar sorar mısın?']);

      audio.finishSpeech();
      expect(
        await coordinator.handleObstacleAlert(
          _alert(shouldSpeak: true, shouldPlaySonar: false, message: 'Önünde masa, 1.4 metre.'),
        ),
        isTrue,
      );
      expect(audio.spoken.last, 'Önünde masa, 1.4 metre.');
    });

    test('kapanış sesi hata cümlesinden önce çalar', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();

      final session = await coordinator.beginListening();
      audio.events.clear();
      await coordinator.endListening(session, ListeningEndReason.error);

      expect(audio.events, <String>[
        'earcon:listenStop',
        'stopSonar',
        'speak:Konuşma tanıma cevap vermedi, tekrar dener misin?',
      ]);
    });

    test('her oturum yalnızca bir kez kapanır; geç gelen veya eski oturum olayları yok sayılır', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();
      final ended = <ListeningEndReason>[];
      coordinator.onListeningEnded = (_, reason) => ended.add(reason);

      final first = await coordinator.beginListening();
      expect(await coordinator.endListening(first, ListeningEndReason.noSpeech), isTrue);
      expect(await coordinator.endListening(first, ListeningEndReason.error), isFalse);
      expect(await coordinator.endListening(first, ListeningEndReason.timeout), isFalse);

      audio.finishSpeech();
      final second = await coordinator.beginListening();
      expect(second, isNot(first));
      // Eski oturumdan gelen geç olay yeni oturumun kilidini açmaz
      expect(await coordinator.endListening(first, ListeningEndReason.result), isFalse);
      expect(coordinator.isListening, isTrue);
      expect(await coordinator.endListening(second, ListeningEndReason.result), isTrue);

      expect(ended, <ListeningEndReason>[
        ListeningEndReason.noSpeech,
        ListeningEndReason.result,
      ]);
      expect(audio.spoken, <String>['Seni duyamadım, tekrar sorar mısın?']);
    });

    test('hiçbir bitiş olayı gelmezse emniyet zamanlayıcısı kilidi açar ve "Seni duyamadım" der', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build(
        listeningSafetyTimeout: const Duration(milliseconds: 40),
      );
      final ended = <ListeningEndReason>[];
      coordinator.onListeningEnded = (_, reason) => ended.add(reason);

      final session = await coordinator.beginListening();
      expect(coordinator.isListening, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(coordinator.isListening, isFalse);
      expect(coordinator.isListeningSession(session), isFalse);
      expect(ended, <ListeningEndReason>[ListeningEndReason.timeout]);
      expect(audio.spoken, <String>['Seni duyamadım, tekrar sorar mısın?']);
      // STT motoru zaman aşımından sonra geç kalırsa kilide tekrar dokunamaz
      expect(await coordinator.endListening(session, ListeningEndReason.result), isFalse);
      coordinator.dispose();
    });

    test('sonuç ve kullanıcı iptali sesli mesaj üretmez; başlatma hatası kendi mesajını söyler', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();

      final a = await coordinator.beginListening();
      await coordinator.endListening(a, ListeningEndReason.result);
      final b = await coordinator.beginListening();
      await coordinator.endListening(b, ListeningEndReason.cancelled);
      expect(audio.spoken, isEmpty);

      final c = await coordinator.beginListening();
      await coordinator.endListening(c, ListeningEndReason.startFailed);
      expect(audio.spoken, <String>[
        'Mikrofon başlatılamadı. Lütfen mikrofon iznini kontrol edin.',
      ]);
      coordinator.dispose();
    });

    test('açık oturum varken yeniden dinleme başlatılırsa eskisi iptal edilerek kapanır', () async {
      final audio = _FakeAudio();
      final coordinator = audio.build();
      final ended = <({int session, ListeningEndReason reason})>[];
      coordinator.onListeningEnded =
          (session, reason) => ended.add((session: session, reason: reason));

      final first = await coordinator.beginListening();
      final second = await coordinator.beginListening();

      expect(ended, [(session: first, reason: ListeningEndReason.cancelled)]);
      expect(coordinator.isListeningSession(second), isTrue);
      await coordinator.endListening(second, ListeningEndReason.cancelled);
    });
  });

  group('AudioCoordinator — TTS yedeği', () {
    test('TTS yoksa mesaj bip + titreşim yedeğine düşer ve iletilmiş sayılır', () async {
      final audio = _FakeAudio(ttsAvailable: false);
      final coordinator = audio.build();

      expect(
        await coordinator.speak('Önünde masa.', priority: AudioPriority.normalAnnouncement),
        isTrue,
      );
      expect(
        await coordinator.speak('Dikkat, önünde merdiven!', priority: AudioPriority.criticalObstacle),
        isTrue,
      );

      expect(audio.spoken, isEmpty);
      expect(audio.fallbacks.map((f) => f.priority), <AudioPriority>[
        AudioPriority.normalAnnouncement,
        AudioPriority.criticalObstacle,
      ]);
      expect(coordinator.activeSpeechPriority, AudioPriority.sonar);
      expect(coordinator.isSpeechBusy, isFalse);
    });

    test('yedek tanımlı değilse TTS yokluğu konuşulmadı olarak bildirilir', () async {
      final coordinator = AudioCoordinator(
        onSpeak: (_, {required bool force}) async => SpeakOutcome.unavailable,
        onStopSpeech: () async {},
        isSpeechActive: () => false,
        onPlaySonar: (_) async {},
        onStopSonar: () async {},
      );

      expect(
        await coordinator.speak('Önünde masa.', priority: AudioPriority.normalAnnouncement),
        isFalse,
      );
    });
  });

  group('AudioCoordinator — ekran okuyucu (TalkBack)', () {
    late _FakeAudio audio;
    late AudioCoordinator coordinator;
    late List<({String text, AudioPriority priority})> screen;

    setUp(() {
      audio = _FakeAudio();
      coordinator = audio.build();
      screen = <({String text, AudioPriority priority})>[];
      coordinator.screenReaderSink =
          (text, priority) => screen.add((text: text, priority: priority));
      coordinator.screenReaderActive = true;
    });

    test('TalkBack açıkken TTS konuşmaz, cümle ekran okuyucuya gider', () async {
      expect(
        await coordinator.speak('Market modu.', priority: AudioPriority.userInteraction),
        isTrue,
      );
      expect(audio.spoken, isEmpty);
      expect(screen.single.text, 'Market modu.');
      expect(coordinator.isSpeechBusy, isTrue);
    });

    test('okuma süresi bitene kadar normal anons beklenir, sonra konuşulur', () async {
      await coordinator.speak('Önünde masa var.', priority: AudioPriority.normalAnnouncement);
      expect(
        await coordinator.speak('Sağında sandalye.', priority: AudioPriority.normalAnnouncement),
        isFalse,
      );

      final duration = AudioCoordinator.estimateScreenReaderDuration('Önünde masa var.');
      audio.now = audio.now.add(duration + const Duration(milliseconds: 400));
      expect(coordinator.isSpeechBusy, isFalse);
      expect(
        await coordinator.speak('Sağında sandalye.', priority: AudioPriority.normalAnnouncement),
        isTrue,
      );
      expect(screen.map((e) => e.text), <String>['Önünde masa var.', 'Sağında sandalye.']);
    });

    test('öncelik kuralları aynen geçerli: acil uyarı kullanıcı cevabını keser', () async {
      await coordinator.speak('Para modu devrede.', priority: AudioPriority.userInteraction);
      expect(coordinator.isCriticalSpeechBusy, isFalse);
      expect(
        await coordinator.speak('Dikkat, önünde direk!', priority: AudioPriority.criticalObstacle),
        isTrue,
      );
      expect(screen.last.priority, AudioPriority.criticalObstacle);
      expect(audio.spoken, isEmpty);
    });

    test('susturma kanalı hemen boşaltır', () async {
      await coordinator.speak('Uzun bir açıklama cümlesi.', priority: AudioPriority.userInteraction);
      await coordinator.silenceAll();
      audio.now = audio.now.add(const Duration(milliseconds: 400));
      expect(coordinator.isSpeechBusy, isFalse);
    });

    test('TalkBack açılınca yarım kalan TTS durdurulur; kapanınca TTS geri gelir', () async {
      final other = _FakeAudio();
      final c = other.build();
      c.screenReaderSink = (_, _) {};
      await c.speak('Önünde masa.', priority: AudioPriority.normalAnnouncement);
      c.screenReaderActive = true;
      await Future<void>.delayed(Duration.zero);
      expect(other.stopSpeechCount, 1);

      c.screenReaderActive = false;
      other.finishSpeech();
      await c.speak('Sağında kapı.', priority: AudioPriority.normalAnnouncement);
      expect(other.spoken.last, 'Sağında kapı.');
    });

    test('canlı bölge bağlı değilse TTS kullanılmaya devam eder', () async {
      coordinator.screenReaderSink = null;
      await coordinator.speak('Kayıp eşya modu.', priority: AudioPriority.userInteraction);
      expect(audio.spoken, <String>['Kayıp eşya modu.']);
    });
  });
}
