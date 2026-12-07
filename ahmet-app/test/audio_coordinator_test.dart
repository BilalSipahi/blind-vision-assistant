import 'package:blindvision/core/models/obstacle_alert.dart';
import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AudioCoordinator (Kesin Tek Ses Hakemi — Ses Çatışması Önleme)', () {
    ObstacleAlert makeAlert({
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

    test('aynı engel uyarısında hem konuşma hem sonar isteniyorsa YALNIZCA konuşma çalar', () async {
      var speaking = false;
      final spoken = <String>[];
      var sonarCount = 0;
      var stopSonarCount = 0;

      final coordinator = AudioCoordinator(
        onSpeak: (text, {required bool force}) async {
          speaking = true;
          spoken.add(text);
        },
        onStopSpeech: () async => speaking = false,
        isSpeechActive: () => speaking,
        onPlaySonar: (_) async => sonarCount++,
        onStopSonar: () async => stopSonarCount++,
        isListeningActive: () => false,
      );

      await coordinator.handleObstacleAlert(
        makeAlert(
          shouldSpeak: true,
          shouldPlaySonar: true,
          message: 'Önünde 1.5 metrede sandalye',
        ),
      );

      expect(spoken, <String>['Önünde 1.5 metrede sandalye']);
      expect(sonarCount, 0);
      expect(stopSonarCount, 1);
    });

    test('konuşma sürerken ve bittikten sonraki 350 ms tamponda 3B sonar tamamen susar', () async {
      var now = DateTime(2026, 12, 7, 14, 30, 0);
      var speaking = false;
      var sonarCount = 0;

      final coordinator = AudioCoordinator(
        onSpeak: (_, {required bool force}) async => speaking = true,
        onStopSpeech: () async => speaking = false,
        isSpeechActive: () => speaking,
        onPlaySonar: (_) async => sonarCount++,
        onStopSonar: () async {},
        isListeningActive: () => false,
        clock: () => now,
      );

      final sonarOnlyAlert = makeAlert(
        shouldSpeak: false,
        shouldPlaySonar: true,
        urgency: AlertUrgency.medium,
      );

      await coordinator.speak('Mod değişti', priority: AudioPriority.userInteraction);
      // Konuşma sürerken sonar çalmaz
      expect(await coordinator.playSonarIfSilent(sonarOnlyAlert), isFalse);
      expect(sonarCount, 0);

      // Konuşma bitti ama 150 ms geçti (350 ms tampon içinde) -> hâlâ susar
      speaking = false;
      coordinator.notifySpeechEnded();
      now = now.add(const Duration(milliseconds: 150));
      expect(await coordinator.playSonarIfSilent(sonarOnlyAlert), isFalse);
      expect(sonarCount, 0);

      // 400 ms geçti (tampon bitti) -> artık tekil sonar çalabilir
      now = now.add(const Duration(milliseconds: 250));
      expect(await coordinator.playSonarIfSilent(sonarOnlyAlert), isTrue);
      expect(sonarCount, 1);
    });

    test('normal anonslar devam eden konuşmayı kesmez, kullanıcı komutu arka planı keser ve bölünmez', () async {
      var speaking = false;
      final spoken = <String>[];

      final coordinator = AudioCoordinator(
        onSpeak: (text, {required bool force}) async {
          speaking = true;
          spoken.add(text);
        },
        onStopSpeech: () async => speaking = false,
        isSpeechActive: () => speaking,
        onPlaySonar: (_) async {},
        onStopSonar: () async {},
        isListeningActive: () => false,
      );

      // 1. Normal anons başladı
      expect(
        await coordinator.speak('Önünde masa', priority: AudioPriority.normalAnnouncement),
        isTrue,
      );
      // 2. İkinci normal anons devam edeni bölemez
      expect(
        await coordinator.speak('Sağında sandalye', priority: AudioPriority.normalAnnouncement),
        isFalse,
      );
      // 3. Kullanıcı çift dokundu -> öncelikli konuşur
      expect(
        await coordinator.speak('Metin okuma modu devrede.', priority: AudioPriority.userInteraction),
        isTrue,
      );
      // 4. Kullanıcı komutu okunurken arka plandaki acil uyarı bile onu kesemez
      expect(
        await coordinator.speak('Dikkat! Önünde 0.7 metrede sandalye', priority: AudioPriority.criticalObstacle),
        isFalse,
      );

      expect(spoken, <String>['Önünde masa', 'Metin okuma modu devrede.']);
    });

    test('acil uyarı normal anonsu keser ancak 2 saniye içinde kendini tekrar kesip kekeleme yapmaz', () async {
      var now = DateTime(2026, 12, 7, 14, 30, 0);
      var speaking = false;
      final spoken = <String>[];

      final coordinator = AudioCoordinator(
        onSpeak: (text, {required bool force}) async {
          speaking = true;
          spoken.add(text);
        },
        onStopSpeech: () async => speaking = false,
        isSpeechActive: () => speaking,
        onPlaySonar: (_) async {},
        onStopSonar: () async {},
        isListeningActive: () => false,
        clock: () => now,
      );

      await coordinator.speak('Sağında bardak', priority: AudioPriority.normalAnnouncement);
      expect(
        await coordinator.speak('Dikkat! Önünde 0.6 metrede araba', priority: AudioPriority.criticalObstacle),
        isTrue,
      );

      // 500 ms sonra gelen başka bir acil kare devam eden acil uyarıyı bölmez
      now = now.add(const Duration(milliseconds: 500));
      expect(
        await coordinator.speak('Dikkat! Önünde 0.5 metrede araba', priority: AudioPriority.criticalObstacle),
        isFalse,
      );

      // 2.2 sn sonra yeni acil uyarı geçebilir
      now = now.add(const Duration(milliseconds: 1700));
      expect(
        await coordinator.speak('Dikkat! Önünde 0.4 metrede araba', priority: AudioPriority.criticalObstacle),
        isTrue,
      );
      expect(spoken.length, 3);
    });

    test('Bas-Konuş dinleme sırasında tüm arka plan sesleri ve sonar susar', () async {
      var speaking = true;
      var stopSpeechCount = 0;
      var stopSonarCount = 0;
      var sonarCount = 0;

      final coordinator = AudioCoordinator(
        onSpeak: (_, {required bool force}) async => speaking = true,
        onStopSpeech: () async {
          speaking = false;
          stopSpeechCount++;
        },
        isSpeechActive: () => speaking,
        onPlaySonar: (_) async => sonarCount++,
        onStopSonar: () async => stopSonarCount++,
        isListeningActive: () => false,
      );

      await coordinator.beginListening();
      expect(stopSpeechCount, 1);
      expect(stopSonarCount, 1);

      await coordinator.handleObstacleAlert(
        makeAlert(
          shouldSpeak: true,
          shouldPlaySonar: true,
          urgency: AlertUrgency.critical,
          message: 'Dikkat! Önünde 0.7 metrede sandalye',
        ),
      );
      expect(speaking, isFalse);
      expect(sonarCount, 0);

      coordinator.endListening();
    });
  });
}
