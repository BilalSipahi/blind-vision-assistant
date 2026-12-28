import 'dart:async';

import 'package:audio_session/audio_session.dart' show AndroidAudioHardwareMode;
import 'package:blindvision/app/service_providers.dart';
import 'package:blindvision/main.dart';
import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:blindvision/services/audio/audio_interruption_service.dart';
import 'package:blindvision/services/audio/haptic_service.dart';
import 'package:blindvision/services/audio/on_device_speech.dart';
import 'package:blindvision/services/audio/online_speech_offer.dart';
import 'package:blindvision/services/audio/voice_assistant_service.dart';
import 'package:blindvision/services/hardware/hardware_trigger_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'support/android_speech.dart';

class _Haptics extends HapticService {
  final List<String> events = <String>[];

  @override
  Future<void> triggerListeningStart() async => events.add('start');
  @override
  Future<void> triggerListeningStop() async => events.add('stop');
  @override
  Future<void> triggerError() async => events.add('error');
  @override
  Future<void> triggerModeSwitch() async => events.add('tick');
}

void main() {
  late AndroidSpeech android;
  late VoiceAssistantService voice;
  late AudioCoordinator audio;
  late _Haptics haptics;
  late List<String> spoken;
  late bool earconHangs;
  late Duration earconLength;
  late bool speaking;

  /// Ana ekran, gerçek dinleme servisi ve ses hakemiyle; Android tarafı taklit.
  Future<void> open(WidgetTester tester, {OnDeviceSpeech onDevice = OnDeviceSpeech.ready}) async {
    android = AndroidSpeech(tester.binding.defaultBinaryMessenger);
    haptics = _Haptics();
    spoken = <String>[];
    earconHangs = false;
    earconLength = const Duration(milliseconds: 200);
    speaking = false;
    voice = VoiceAssistantService(
      tts: FakeTts(),
      stt: SpeechToText.withMethodChannel(),
      onDeviceChecker: FakeOnDeviceChecker(onDevice),
    );
    audio = AudioCoordinator(
      onSpeak: (text, {required bool force}) async {
        spoken.add(text);
        return SpeakOutcome.started;
      },
      onStopSpeech: () async => speaking = false,
      isSpeechActive: () => speaking,
      onPlaySonar: (_) async {},
      onStopSonar: () async {},
      onPlayEarcon: (_) => earconHangs
          ? Completer<void>().future
          : Future<void>.delayed(earconLength),
    );
    await tester.pumpWidget(
      BlindVisionApp(
        overrides: [
          voiceAssistantServiceProvider.overrideWithValue(voice),
          audioCoordinatorProvider.overrideWithValue(audio),
          hapticServiceProvider.overrideWithValue(haptics),
        ],
      ),
    );
    await tester.pump(const Duration(seconds: 5));
    haptics.events.clear();
    spoken.clear();
  }

  Future<void> press(WidgetTester tester) async {
    await tester.longPress(find.byKey(const Key('eyes_free_surface')));
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) => tester.pump(const Duration(seconds: 1));

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    audio.dispose();
    await tester.pump(const Duration(seconds: 40));
  }

  testWidgets('uzun basış hemen hissedilir ve mikrofonu açar', (tester) async {
    await open(tester);
    await press(tester);
    expect(haptics.events, <String>['start']);
    expect(android.micOpened, 0, reason: 'önce açılış sesi biter');
    await settle(tester);
    expect(android.micOpened, 1);
    await android.result('yardım');
    await settle(tester);
    expect(spoken, isNotEmpty);
    expect(voice.isListening, isFalse);
    await close(tester);
  });

  testWidgets('ses tuşu aynı akışı açar', (tester) async {
    await open(tester);
    final state = tester.state(find.byWidgetPredicate((w) => '${w.runtimeType}' == 'BlindVisionHome'));
    (state as dynamic).simulateHardwareTrigger(HardwareTrigger.pushToTalk);
    await tester.pump();
    expect(haptics.events, <String>['start']);
    await settle(tester);
    expect(android.micOpened, 1);
    await close(tester);
  });

  testWidgets('takılan açılış sesi titreşimi ve mikrofonu engellemez', (tester) async {
    await open(tester);
    earconHangs = true;
    await press(tester);
    expect(haptics.events, <String>['start']);
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(android.micOpened, 1);
    await close(tester);
  });

  testWidgets('açılış sesi çalarken vazgeçilirse mikrofon açılmaz', (tester) async {
    await open(tester);
    earconLength = const Duration(seconds: 1);
    await press(tester);
    await press(tester);
    await settle(tester);
    await settle(tester);
    expect(android.micOpened, 0);
    expect(audio.isListening, isFalse);
    expect(find.text('DİNLENİYOR...'), findsNothing);
    await close(tester);
  });

  testWidgets('izin bir kez sorulur; ikinci basış hem izin verir hem dinlemeye başlar', (tester) async {
    await open(tester, onDevice: OnDeviceSpeech.unavailable);
    await press(tester);
    await settle(tester);
    expect(android.micOpened, 0);
    expect(spoken.single, startsWith(AudioCoordinator.onlineSpeechNotice));

    // Cümle gerçek saatle ölçülür; test saati ilerletilemediği için beklenir.
    await tester.runAsync(
      () => Future<void>.delayed(
        VoiceAssistantService.estimateSpeechDuration(AudioCoordinator.onlineSpeechNotice),
      ),
    );
    speaking = true; // Başka bir uyarı konuşuyor olsa da izin geçerlidir.
    await press(tester);
    await settle(tester);
    expect(voice.allowOnlineSpeech, isTrue);
    expect(android.micOpened, 1);

    await android.result('yardım');
    await settle(tester);
    await press(tester);
    await settle(tester);
    expect(android.micOpened, 2);
    expect(spoken.where((s) => s.startsWith(AudioCoordinator.onlineSpeechNotice)), hasLength(1));
    await close(tester);
  });

  testWidgets('cümle duyulmadan basılırsa izin sayılmaz, soru yinelenir', (tester) async {
    await open(tester, onDevice: OnDeviceSpeech.unavailable);
    await press(tester);
    await settle(tester);
    await press(tester);
    await settle(tester);
    expect(voice.allowOnlineSpeech, isFalse);
    expect(android.micOpened, 0);
    expect(spoken, hasLength(2));
    await close(tester);
  });

  group('İnternet izni sorusu', () {
    var now = DateTime(2026);
    late OnlineSpeechOffer offer;
    setUp(() {
      now = DateTime(2026);
      offer = OnlineSpeechOffer(noticeDuration: const Duration(seconds: 4), clock: () => now);
    });
    void wait(int seconds) => now = now.add(Duration(seconds: seconds));

    test('sorulmadan izin yok, bir soru bir izin', () {
      expect(offer.accept(), isFalse);
      offer.speechStarted(isOffer: true);
      wait(4);
      expect(offer.accept(), isTrue);
      expect(offer.accept(), isFalse);
    });

    test('ilk cümle kesildiyse izin sayılmaz, sonrası kesilirse sayılır', () {
      offer.speechStarted(isOffer: true);
      wait(2);
      offer.speechStarted(isOffer: false);
      wait(10);
      expect(offer.accept(), isFalse);

      offer.speechStarted(isOffer: true);
      wait(5);
      offer.speechStarted(isOffer: false);
      wait(3);
      expect(offer.accept(), isTrue);
    });

    test('bir dakika sonra geçersizdir', () {
      offer.speechStarted(isOffer: true);
      wait(61);
      expect(offer.accept(), isFalse);
    });
  });

  group('Kendi mikrofonumuz görüşme sanılmaz', () {
    late AndroidAudioHardwareMode mode;
    late bool ownMic;
    late AudioInterruptionService service;
    setUp(() {
      mode = AndroidAudioHardwareMode.normal;
      ownMic = false;
      service = AudioInterruptionService(
        readMode: () async => mode,
        isOwnMicrophoneOpen: () => ownMic,
        useSystemInterruptions: false,
      );
      addTearDown(service.dispose);
    });

    Future<bool> poll(AndroidAudioHardwareMode m, {required bool mic}) async {
      mode = m;
      ownMic = mic;
      await service.pollNow();
      return service.isSuspended;
    }

    test('dinlerken başlayan iletişim modu, mikrofon kapandıktan sonra da görüşme değildir', () async {
      expect(await poll(AndroidAudioHardwareMode.inCommunication, mic: true), isFalse);
      expect(await poll(AndroidAudioHardwareMode.inCommunication, mic: false), isFalse);
      expect(await poll(AndroidAudioHardwareMode.normal, mic: false), isFalse);
      expect(await poll(AndroidAudioHardwareMode.inCommunication, mic: false), isTrue);
    });

    test('dinlerken gelen gerçek arama ve çalan telefon durdurur', () async {
      expect(await poll(AndroidAudioHardwareMode.ringtone, mic: true), isTrue);
      expect(await poll(AndroidAudioHardwareMode.inCommunication, mic: true), isTrue);
      expect(await poll(AndroidAudioHardwareMode.normal, mic: false), isFalse);
      expect(await poll(AndroidAudioHardwareMode.inCall, mic: true), isTrue);
    });
  });
}
