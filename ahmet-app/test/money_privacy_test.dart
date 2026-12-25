import 'package:blindvision/features/money/domain/money_privacy.dart';
import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:blindvision/services/audio/haptic_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('tek banknot titreşimle, toplam yalnızca kulaklıkla bildirilir', () {
    for (final (text, note, speech) in <(String, int?, String)>[
      ('Toplam 50 lira. 1 adet 50 lira.', 50, 'Tutar gizli, titreşimi say.'),
      ('20 lira eklendi. Toplam 70 lira. Parayı kaldırın.', 20, 'Tutar gizli, titreşimi say. Parayı kaldırın.'),
      ('Toplam 70 lira. 1 adet 50 lira, 1 adet 20 lira.', null, 'Tutar gizli. Duymak için kulaklık tak.'),
      ('Şu ana kadar toplam 20 lira. 1 adet 20 lira.', null, 'Tutar gizli. Duymak için kulaklık tak.'),
      ('Toplam 5 lira. 1 adet madeni 5 lira.', null, 'Tutar gizli. Duymak için kulaklık tak.'),
      ('Toplam 50 kuruş. 1 adet madeni 50 kuruş.', null, 'Tutar gizli. Duymak için kulaklık tak.'),
      ('100 Türk lirası', null, 'Tutar gizli. Duymak için kulaklık tak.'),
    ]) {
      expect(MoneyPrivacy.singleNote(text), note, reason: text);
      expect(MoneyPrivacy.speech(text), speech, reason: text);
      expect(MoneyPrivacy.mentionsAmount(MoneyPrivacy.screen(text)), isFalse, reason: text);
    }
  });

  test('uyarı kaybolmaz, tutarsız cümle değişmez', () {
    expect(
      MoneyPrivacy.speech('Toplam 50 lira. 1 adet 50 lira. Paralar üst üste duruyor. Ayırıp yeniden gösterin.'),
      'Tutar gizli, titreşimi say. Paralar üst üste duruyor. Ayırıp yeniden gösterin.',
    );
    for (final s in <String>[
      'Sıradaki parayı koyun.',
      'Para ve ödeme modu. Türk lirası madeni para ve banknotları kameraya göster.',
      MoneyPrivacy.onMessage,
      MoneyPrivacy.offMessage,
    ]) {
      expect(MoneyPrivacy.speech(s), s);
      expect(MoneyPrivacy.screen(s), s);
    }
  });

  test('titreşimler sayılabilir ve her banknotta farklıdır', () {
    expect(MoneyPrivacy.pulses.values.toSet(), hasLength(6));
    expect(HapticService.banknotePattern(2), <int>[1800, 600, 350, 200, 350, 200]);
  });

  test('süzgeç bütün sesleri kapsar; başlayan cümle özgün hâliyle bildirilir', () async {
    final spoken = <String>[], started = <String>[], screen = <String>[];
    var outcome = SpeakOutcome.started;
    final coordinator = AudioCoordinator(
      onSpeak: (text, {required bool force}) async {
        spoken.add(text);
        return outcome;
      },
      onStopSpeech: () async {},
      isSpeechActive: () => false,
      onPlaySonar: (_) async {},
      onStopSonar: () async {},
    )
      ..speechFilter = MoneyPrivacy.speech
      ..onSpeechStarted = started.add;
    addTearDown(coordinator.dispose);
    const text = 'Toplam 50 lira. 1 adet 50 lira.';

    await coordinator.speak(text, priority: AudioPriority.userInteraction);
    outcome = SpeakOutcome.skippedBusy;
    await coordinator.speak(text, priority: AudioPriority.userInteraction);
    expect(spoken, everyElement('Tutar gizli, titreşimi say.'));
    expect(started, <String>[text], reason: 'söylenemeyen cümlede titreşim de verilmez');

    coordinator
      ..screenReaderSink = ((t, _) => screen.add(t))
      ..screenReaderActive = true;
    await coordinator.speak(text, priority: AudioPriority.userInteraction);
    expect(screen, <String>['Tutar gizli, titreşimi say.']);
  });
}
