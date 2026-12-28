import 'dart:async';

import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:blindvision/services/audio/binaural_synthesizer.dart';
import 'package:blindvision/services/audio/on_device_speech.dart';
import 'package:blindvision/services/audio/voice_assistant_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'support/android_speech.dart';

void main() {
  late AndroidSpeech android;
  late FakeTts tts;
  late VoiceAssistantService voice;
  final ends = <String>[];

  Future<void> setUpVoice(
    WidgetTester tester, {
    OnDeviceSpeech onDevice = OnDeviceSpeech.unavailable,
    bool allowOnline = true,
  }) async {
    ends.clear();
    android = AndroidSpeech(tester.binding.defaultBinaryMessenger);
    tts = FakeTts();
    voice = VoiceAssistantService(
      tts: tts,
      stt: SpeechToText.withMethodChannel(),
      onDeviceChecker: FakeOnDeviceChecker(onDevice),
    )..allowOnlineSpeech = allowOnline;
    await voice.initialize();
  }

  Future<bool?> listen(WidgetTester tester) async {
    bool? started;
    unawaited(
      voice
          .startListening(onEnded: (r, words, _) => ends.add(words.isEmpty ? r.name : '${r.name}:$words'))
          .then((s) => started = s),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    return started;
  }

  Future<void> closeSession(WidgetTester tester) async {
    unawaited(voice.cancelListening());
    await tester.pump(const Duration(seconds: 20));
  }

  testWidgets('internet yoksa "duyamadım" denmez', (tester) async {
    await setUpVoice(tester);
    expect(await listen(tester), isTrue);
    await android.error('error_network');
    await tester.pump();
    expect(ends, <String>['networkUnavailable']);
    await closeSession(tester);
  });

  testWidgets('mikrofon izni yoksa bu söylenir', (tester) async {
    await setUpVoice(tester);
    await listen(tester);
    await android.error('error_permission');
    await tester.pump();
    expect(ends, <String>['microphoneDenied']);
    await closeSession(tester);
  });

  testWidgets('telefonda Türkçe yoksa izin sorulur', (tester) async {
    await setUpVoice(tester, onDevice: OnDeviceSpeech.unknown, allowOnline: false);
    await listen(tester);
    await android.error('error_language_not_supported');
    await tester.pump();
    expect(ends, <String>['onDeviceUnavailable']);
    await closeSession(tester);
  });

  testWidgets('sessizlik yine "duyamadım" olur', (tester) async {
    await setUpVoice(tester);
    await listen(tester);
    await android.error('error_speech_timeout');
    await tester.pump();
    expect(ends, <String>['noSpeech']);
    await closeSession(tester);
  });

  testWidgets('kısa komutun geç gelen sonucu atılmaz', (tester) async {
    await setUpVoice(tester);
    await listen(tester);
    unawaited(voice.stopListening());
    await tester.pump(const Duration(milliseconds: 700));
    await android.result('para modu');
    await tester.pump();
    expect(ends, <String>['result:para modu']);
    await closeSession(tester);
  });

  testWidgets('hiç konuşmadan bitirince oturum kendiliğinden kapanır', (tester) async {
    await setUpVoice(tester);
    await listen(tester);
    unawaited(voice.stopListening());
    await tester.pump(const Duration(seconds: 3));
    expect(ends, <String>['cancelled']);
    await closeSession(tester);
  });

  testWidgets('sonuçtan hemen sonra basınca mikrofon yeniden açılır', (tester) async {
    await setUpVoice(tester);
    await listen(tester);
    await android.result('para modu');
    await tester.pump();
    expect(ends, <String>['result:para modu']);

    expect(await listen(tester), isTrue);
    expect(android.micOpened, 2);
    // Önceki dinlemenin zamanlayıcısı yenisini kapatmamalı.
    await tester.pump(const Duration(seconds: 3));
    expect(android.listening, isTrue);
    await android.result('yardım');
    await tester.pump();
    expect(ends.last, 'result:yardım');
    await closeSession(tester);
  });

  testWidgets('meşgul tanıyıcı bir kez sessizce yeniden denenir', (tester) async {
    await setUpVoice(tester);
    await listen(tester);
    await android.error('error_busy');
    await tester.pump(const Duration(seconds: 1));
    expect(ends, isEmpty);
    expect(android.micOpened, 2);

    await android.error('error_busy');
    await tester.pump(const Duration(seconds: 1));
    expect(ends, <String>['error']);
    expect(android.micOpened, 2);
    await closeSession(tester);
  });

  testWidgets('kulaklık görüşme moduna sokulmaz', (tester) async {
    await setUpVoice(tester);
    expect(android.initializeOptions, containsPair('noBluetooth', true));
  });

  testWidgets('takılan konuşma motoru mikrofonu engellemez', (tester) async {
    await setUpVoice(tester);
    tts.stopHangs = true;
    bool? started;
    unawaited(voice.startListening(onEnded: (_, _, _) {}).then((s) => started = s));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 1));
    expect(started, isTrue);
    expect(android.micOpened, 1);
    await closeSession(tester);
  });

  testWidgets('takılan sonar veya konuşma, açılış sesini engellemez', (tester) async {
    final earcons = <Earcon>[];
    final coordinator = AudioCoordinator(
      onSpeak: (_, {required bool force}) async => SpeakOutcome.started,
      onStopSpeech: () => Completer<void>().future,
      isSpeechActive: () => false,
      onPlaySonar: (_) async {},
      onStopSonar: () => Completer<void>().future,
      onPlayEarcon: (e) async => earcons.add(e),
    );
    unawaited(coordinator.beginListening());
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(earcons, <Earcon>[Earcon.listenStart]);
    coordinator.dispose();
  });
}
