import 'package:blindvision/features/money/domain/money_privacy.dart';
import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:blindvision/services/audio/haptic_service.dart';
import 'package:flutter_test/flutter_test.dart';

const String _hidden = 'Tutar gizli. Duymak için kulaklık tak ya da fısılda de.';

void main() {
  test('tek banknot titreşimle, toplam yalnızca kulaklıkla bildirilir', () {
    for (final (text, note, speech) in <(String, int?, String)>[
      ('Toplam 50 lira. 1 adet 50 lira.', 50, 'Tutar gizli, titreşimi dinle.'),
      ('20 lira eklendi. Toplam 70 lira. Parayı kaldırın.', 20, 'Tutar gizli, titreşimi dinle. Parayı kaldırın.'),
      ('Toplam 70 lira. 1 adet 50 lira, 1 adet 20 lira.', null, _hidden),
      ('Şu ana kadar toplam 20 lira. 1 adet 20 lira.', null, _hidden),
      ('Toplam 5 lira. 1 adet madeni 5 lira.', null, _hidden),
      ('Toplam 50 kuruş. 1 adet madeni 50 kuruş.', null, _hidden),
      ('100 Türk lirası', null, _hidden),
    ]) {
      expect(MoneyPrivacy.singleNote(text), note, reason: text);
      expect(MoneyPrivacy.speech(text), speech, reason: text);
      expect(MoneyPrivacy.mentionsAmount(MoneyPrivacy.screen(text)), isFalse, reason: text);
    }
  });

  test('uyarı kaybolmaz, tutarsız cümle değişmez', () {
    expect(
      MoneyPrivacy.speech('Toplam 50 lira. 1 adet 50 lira. Paralar üst üste duruyor. Ayırıp yeniden gösterin.'),
      'Tutar gizli, titreşimi dinle. Paralar üst üste duruyor. Ayırıp yeniden gösterin.',
    );
    for (final s in <String>[
      'Sıradaki parayı koyun.',
      'Para ve ödeme modu. Türk lirası madeni para ve banknotları kameraya göster.',
      MoneyPrivacy.intro,
      for (final v in AmountVoice.values) MoneyPrivacy.message(v),
      for (final n in MoneyPrivacy.codes.keys) '${MoneyPrivacy.names[n]}, ${MoneyPrivacy.describeCode(n)}.',
    ]) {
      expect(MoneyPrivacy.speech(s), s);
      expect(MoneyPrivacy.screen(s), s);
    }
  });

  test('titreşim kodları karışmaz: 5-50, 10-100 ve 20-200 ilk darbede ayrılır', () {
    const codes = MoneyPrivacy.codes;
    expect(codes.keys, <int>[5, 10, 20, 50, 100, 200]);
    expect(codes.values.toSet(), hasLength(6));
    expect(codes.values.every((c) => c.length <= 3), isTrue);
    for (final (small, big) in <(int, int)>[(5, 50), (10, 100), (20, 200)]) {
      expect(codes[small]![0], isNot(codes[big]![0]));
      expect(codes[small]!.length, isNot(codes[big]!.length));
    }
    expect({for (final n in codes.keys) MoneyPrivacy.describeCode(n)}, hasLength(6));
    expect(HapticService.codePattern('-.', leadMs: 1800), <int>[1800, 700, 300, 200]);
  });

  test('varsayılan seslidir; bozuk kayıtta en gizli seçenek kullanılır', () {
    expect(AmountVoice.fromName(null), AmountVoice.aloud);
    expect(AmountVoice.fromName('bozuk'), AmountVoice.private);
    expect(AmountVoice.fromName('whisper'), AmountVoice.whisper);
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
    expect(spoken, everyElement('Tutar gizli, titreşimi dinle.'));
    expect(started, <String>[text], reason: 'söylenemeyen cümlede titreşim de verilmez');

    coordinator
      ..screenReaderSink = ((t, _) => screen.add(t))
      ..screenReaderActive = true;
    await coordinator.speak(text, priority: AudioPriority.userInteraction);
    expect(screen, <String>['Tutar gizli, titreşimi dinle.']);
  });
}
