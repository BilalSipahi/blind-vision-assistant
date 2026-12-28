import 'package:audioplayers/audioplayers.dart';
import 'package:blindvision/services/audio/phone_speaker_beacon.dart';
import 'package:blindvision/services/audio/spatial_audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class _Player implements AudioPlayer {
  int played = 0;
  @override
  Future<void> stop() async {}
  @override
  Future<void> play(Source source, {double? volume, double? balance, AudioContext? ctx, Duration? position, PlayerMode? mode}) async =>
      played++;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late List<String> calls;
  late _Player player;
  late SpatialAudioService audio;

  void phone({required bool speakerWorks}) {
    calls = <String>[];
    player = _Player();
    audio = SpatialAudioService(player: player);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(PhoneSpeakerBeacon.channel, (call) async {
      calls.add(call.method);
      if (call.method != 'start') return null;
      final args = call.arguments as Map<Object?, Object?>;
      expect((args['wav']! as Uint8List).length, greaterThan(44));
      expect(args['periodMs'], 1150);
      return speakerWorks;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(PhoneSpeakerBeacon.channel, null);
    });
  }

  test('bulucu ses telefonun hoparlöründen çalar, kulaklık kanalından çalmaz', () async {
    phone(speakerWorks: true);
    await audio.startDropBeacon();
    expect(audio.isDropBeaconActive, isTrue);
    expect(calls, <String>['start']);
    expect(player.played, 0);
    await audio.stopDropBeacon();
    expect(calls, <String>['start', 'stop']);
  });

  test('başlarken telefon ele alınırsa çalmaya devam etmez', () async {
    phone(speakerWorks: true);
    final start = audio.startDropBeacon();
    await audio.stopDropBeacon();
    await start;
    expect(audio.isDropBeaconActive, isFalse);
    if (calls.contains('start')) expect(calls.last, 'stop');
  });

  test('hoparlör yolu çalışmazsa ses normal kanaldan yine çalar', () async {
    phone(speakerWorks: false);
    await audio.startDropBeacon();
    expect(player.played, 1);
    await audio.stopDropBeacon();
  });
}
