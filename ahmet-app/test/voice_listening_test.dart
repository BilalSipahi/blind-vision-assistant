import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:blindvision/core/engines/voice_command_router.dart';
import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:blindvision/services/audio/binaural_synthesizer.dart';
import 'package:blindvision/services/audio/on_device_speech.dart';
import 'package:blindvision/services/audio/spatial_audio_service.dart';
import 'package:blindvision/services/audio/voice_assistant_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// Android'deki gibi davranan ses çalar: lowLatency modunda bellekteki sesi
/// çalamaz ve hatayı 30 saniye sonra döndürür.
class _FakePlayer implements AudioPlayer {
  PlayerMode? selectedMode;
  bool neverStarts = false;
  int played = 0;

  @override
  Stream<void> get onPlayerComplete => const Stream<void>.empty();
  @override
  Future<void> setReleaseMode(ReleaseMode releaseMode) async {}
  @override
  Future<void> setPlayerMode(PlayerMode mode) async => selectedMode = mode;
  @override
  Future<void> setAudioContext(AudioContext ctx) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> play(
    Source source, {
    double? volume,
    double? balance,
    AudioContext? ctx,
    Duration? position,
    PlayerMode? mode,
  }) async {
    final unsupported =
        selectedMode == PlayerMode.lowLatency && source is BytesSource;
    if (unsupported || neverStarts) {
      await Future<void>.delayed(const Duration(seconds: 30));
      throw Exception('hazırlanamadı');
    }
    played++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeTts implements FlutterTts {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.isMethod && !invocation.memberName.toString().contains('Handler')
      ? Future<dynamic>.value(1)
      : null;
}

class _FakeChecker extends OnDeviceSpeechChecker {

  OnDeviceSpeech status = OnDeviceSpeech.ready;
  @override
  Future<OnDeviceSpeech> check() async => status;
}

class _FakeStt implements SpeechToText {
  bool? onDevice;
  SpeechErrorListener? onError;
  Duration? pauseFor;
  Duration? changedPauseFor;
  SpeechResultListener? onResult;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = invocation.memberName;
    final args = invocation.namedArguments;
    if (name == #initialize) {
      onError = args[#onError] as SpeechErrorListener?;
      return Future<bool>.value(true);
    }
    if (name == #listen) {
      pauseFor = args[#pauseFor] as Duration?;
      onDevice = (args[#listenOptions] as SpeechListenOptions).onDevice as bool;
      onResult = args[#onResult] as SpeechResultListener?;
      return Future<dynamic>.value();
    }
    if (name == #isListening) return true;
    if (name == #changePauseFor) {
      changedPauseFor = invocation.positionalArguments.single as Duration;
      return null;
    }
    return Future<void>.value();
  }

  void emit(List<String> guesses, {required bool isFinal}) => onResult!(
    SpeechRecognitionResult.init(
      <SpeechRecognitionWords>[
        for (final g in guesses) SpeechRecognitionWords(g, null, 0.5),
      ],
      isFinal ? ResultType.finalResult : ResultType.partial,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Kısa sesler', () {
    test('Bellekteki sesi çalabilen mod seçilir ve ses gerçekten çalar', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final player = _FakePlayer();
      final service = SpatialAudioService(player: player);
      await service.initialize();

      await service.playEarcon(Earcon.listenStart);

      expect(player.selectedMode, PlayerMode.mediaPlayer);
      expect(player.played, 1);
    });

    testWidgets('Ses çalınamazsa 30 saniye beklenmez', (tester) async {
      final service = SpatialAudioService(
        player: _FakePlayer()..neverStarts = true,
      );
      var done = false;
      unawaited(service.playEarcon(Earcon.listenStart).then((_) => done = true));

      await tester.pump(const Duration(seconds: 1));
      expect(done, isTrue);
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets('Bip hiç bitmese de dinleme oturumu açılır', (tester) async {
      final coordinator = AudioCoordinator(
        onSpeak: (_, {required bool force}) async => SpeakOutcome.started,
        onStopSpeech: () async {},
        isSpeechActive: () => false,
        onPlaySonar: (_) async {},
        onStopSonar: () async {},
        onPlayEarcon: (_) => Completer<void>().future,
      );
      addTearDown(coordinator.dispose);
      int? session;
      unawaited(coordinator.beginListening().then((s) => session = s));

      await tester.pump(const Duration(seconds: 3));

      expect(session, isNotNull);
      expect(coordinator.isListeningSession(session!), isTrue);
      coordinator.dispose();
    });
  });

  group('Ses telefondan izinsiz çıkmaz', () {
    late _FakeStt stt;
    late _FakeChecker checker;
    late VoiceAssistantService voice;
    final reasons = <ListeningEndReason>[];

    setUp(() async {
      reasons.clear();
      stt = _FakeStt();
      checker = _FakeChecker();
      voice = VoiceAssistantService(tts: _FakeTts(), stt: stt, onDeviceChecker: checker);
      await voice.initialize();
    });

    Future<bool> listen() => voice.startListening(onEnded: (r, _, _) => reasons.add(r));

    test('telefon Türkçe tanıyorsa yalnızca telefonda dinlenir, izin verilmiş olsa da', () async {
      voice.allowOnlineSpeech = true;
      expect(await listen(), isTrue);
      expect(stt.onDevice, isTrue);
    });

    test('telefon tanıyamıyorsa mikrofon hiç açılmaz; izin verilince açılır', () async {
      checker.status = OnDeviceSpeech.unavailable;
      expect(await listen(), isFalse);
      expect(stt.onDevice, isNull);
      expect(voice.needsOnlineConsent, isTrue);

      voice.allowOnlineSpeech = true;
      expect(await listen(), isTrue);
      expect(stt.onDevice, isFalse);
    });

    test('dil paketi sonradan yüklenirse izin gerekmeden çalışır', () async {
      checker.status = OnDeviceSpeech.unavailable;
      expect(await listen(), isFalse);
      checker.status = OnDeviceSpeech.ready;
      expect(await listen(), isTrue);
      expect(stt.onDevice, isTrue);
    });

    test('Türkçe olmadığı dinlerken anlaşılırsa internete sessizce geçilmez', () async {
      checker.status = OnDeviceSpeech.unknown;
      expect(await listen(), isTrue);
      stt.onError!(SpeechRecognitionError('error_language_not_supported', true));
      expect(reasons, <ListeningEndReason>[ListeningEndReason.onDeviceUnavailable]);
      expect(voice.needsOnlineConsent, isTrue);
    });

    test('platform cevap vermezse telefonda tanıma var sayılmaz', () async {
      expect(await const OnDeviceSpeechChecker().check(), OnDeviceSpeech.unavailable);
    });
  });

  group('Dinleme oturumu', () {
    late _FakeStt stt;
    late VoiceAssistantService voice;
    ListeningEndReason? reason;
    String? words;
    List<String>? alternatives;

    setUp(() async {
      reason = null;
      stt = _FakeStt();
      voice = VoiceAssistantService(tts: _FakeTts(), stt: stt, onDeviceChecker: _FakeChecker());
      await voice.initialize();
      final started = await voice.startListening(
        onEnded: (r, w, a) {
          reason = r;
          words = w;
          alternatives = a;
        },
      );
      expect(started, isTrue);
    });

    test('Konuşmaya başlamak için 5 sn, bitirmek için 2 sn sessizlik', () {
      expect(stt.pauseFor, const Duration(seconds: 5));
      expect(stt.changedPauseFor, isNull);

      stt.emit(<String>['para'], isFinal: false);

      expect(stt.changedPauseFor, const Duration(seconds: 2));
      stt.emit(<String>['para'], isFinal: true);
    });

    test('Tanıyıcının diğer tahminleri de iletilir', () {
      stt.emit(<String>['yürüyüş modül', 'yürüyüş modu'], isFinal: true);

      expect(reason, ListeningEndReason.result);
      expect(words, 'yürüyüş modül');
      expect(alternatives, <String>['yürüyüş modu']);
    });

    test('En uzun dinleme, 15 sn emniyet süresinden önce biter', () {
      expect(
        VoiceAssistantService.listenFor + const Duration(seconds: 3 + 2),
        lessThan(const Duration(seconds: 15)),
      );
      stt.emit(<String>['para'], isFinal: true);
    });
  });

  group('En iyi tahmini seçme', () {
    test('İlk tahmin komut değilse komut olan tahmin kullanılır', () {
      expect(
        VoiceCommandRouter.chooseBest('bara sayma', <String>[
          'vara sayma',
          'para sayma',
        ]),
        'para sayma',
      );
    });

    test('İlk tahmin komutsa diğerlerine bakılmaz', () {
      expect(
        VoiceCommandRouter.chooseBest('market modu', <String>['para modu']),
        'market modu',
      );
    });

    test('Susturan veya yol tarifi başlatan komut diğer tahminden çalışmaz', () {
      expect(
        VoiceCommandRouter.chooseBest('bu süs', <String>[
          'sus',
          'beni eczaneye götür',
        ]),
        'bu süs',
      );
    });
  });
}
