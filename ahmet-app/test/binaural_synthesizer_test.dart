import 'dart:math' as math;
import 'dart:typed_data';

import 'package:blindvision/core/models/obstacle_alert.dart';
import 'package:blindvision/services/audio/binaural_synthesizer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('BinauralSynthesizer (3B Mekansal Ses ITD + ILD + Frekans)', () {
    const synth = BinauralSynthesizer();

    test('geçerli 44.1 kHz 16-bit Stereo RIFF/WAVE dosyası üretir', () {
      final wav = synth.synthesizeSonarWav(
        azimuth: 0.0,
        distanceCm: 120,
        urgency: AlertUrgency.high,
        durationMs: 100,
      );

      // Header: 44 byte + 4410 frame * 4 byte = 17684 byte
      expect(wav.length, 44 + 4410 * 4);
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
      expect(String.fromCharCodes(wav.sublist(12, 16)), 'fmt ');
      expect(String.fromCharCodes(wav.sublist(36, 40)), 'data');

      final bd = ByteData.sublistView(wav);
      expect(bd.getUint16(22, Endian.little), 2); // stereo
      expect(bd.getUint32(24, Endian.little), 44100); // 44.1 kHz
      expect(bd.getUint16(34, Endian.little), 16); // 16-bit PCM
    });

    test('ILD: soldaki engel sol kanalda, sağdaki engel sağ kanalda daha yüksek enerji üretir', () {
      final leftWav = synth.synthesizeSonarWav(
        azimuth: -0.95,
        distanceCm: 100,
        urgency: AlertUrgency.high,
      );
      final rightWav = synth.synthesizeSonarWav(
        azimuth: 0.95,
        distanceCm: 100,
        urgency: AlertUrgency.high,
      );
      final centerWav = synth.synthesizeSonarWav(
        azimuth: 0.0,
        distanceCm: 100,
        urgency: AlertUrgency.high,
      );

      final leftRms = _stereoRms(leftWav);
      final rightRms = _stereoRms(rightWav);
      final centerRms = _stereoRms(centerWav);

      expect(leftRms.left, greaterThan(leftRms.right * 2.5));
      expect(rightRms.right, greaterThan(rightRms.left * 2.5));
      expect((centerRms.left - centerRms.right).abs(), lessThan(5.0));
    });

    test('ITD: Woodworth modeli fizyolojik sınırda (~0.65 ms) kulak gecikmesi üretir', () {
      final leftItd = synth.itdSamplesForAzimuth(-1.0);
      final centerItd = synth.itdSamplesForAzimuth(0.0);
      final rightItd = synth.itdSamplesForAzimuth(1.0);

      expect(centerItd, 0);
      expect(leftItd, lessThan(-20));
      expect(leftItd, greaterThan(-40)); // ~29 sample @ 44.1kHz (~0.66ms)
      expect(rightItd, -leftItd);
    });

    test('mesafe azaldıkça sonar frekansı artar ve darbe aralığı kısalır', () {
      final farFreq = synth.frequencyForDistanceCm(320);
      final midFreq = synth.frequencyForDistanceCm(180);
      final closeFreq = synth.frequencyForDistanceCm(55);

      expect(closeFreq, greaterThan(midFreq));
      expect(midFreq, greaterThan(farFreq));

      final farInterval = synth.pulseIntervalForDistanceCm(320);
      final closeInterval = synth.pulseIntervalForDistanceCm(55);
      expect(closeInterval, lessThan(farInterval));
    });

    test('Hann penceresi sayesinde başlangıç ve bitiş örnekleri çıtırtısız (0 yakınında) olur', () {
      final wav = synth.synthesizeSonarWav(
        azimuth: 0.0,
        distanceCm: 80,
        urgency: AlertUrgency.critical,
      );
      final bd = ByteData.sublistView(wav);
      final firstLeft = bd.getInt16(44, Endian.little);
      final lastLeft = bd.getInt16(wav.length - 4, Endian.little);

      expect(firstLeft.abs(), lessThan(5));
      expect(lastLeft.abs(), lessThan(5));
    });

    test('telefon düşme bulucu sinyali yüksek ve geçerli çift-tonlu WAV üretir', () {
      final wav = synth.synthesizeDropBeaconWav();
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
      final rms = _stereoRms(wav);
      expect(rms.left, greaterThan(6000));
      expect(rms.right, greaterThan(6000));
    });

    test('mikrofon açılış ve kapanış earcon\'ları farklıdır ve 150 ms\'den kısadır', () {
      const synth = BinauralSynthesizer();
      final start = synth.earconTones(Earcon.listenStart);
      final stop = synth.earconTones(Earcon.listenStop);

      // Açılış yükselen, kapanış alçalan
      expect(start.first.hz, lessThan(start.last.hz));
      expect(stop.first.hz, greaterThan(stop.last.hz));
      expect(start.map((t) => t.hz).toList(), isNot(equals(stop.map((t) => t.hz).toList())));

      for (final earcon in <Earcon>[Earcon.listenStart, Earcon.listenStop]) {
        final duration = synth.earconDuration(earcon);
        expect(duration.inMilliseconds, lessThanOrEqualTo(150));
        final wav = synth.synthesizeEarconWav(earcon);
        final expectedFrames = (44100 * duration.inMilliseconds / 1000).round();
        // 44 bayt başlık + stereo 16-bit örnekler (yuvarlama payı ±2 kare)
        expect((wav.length - 44) ~/ 4, closeTo(expectedFrames, 2));
        expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      }
    });

    test('TTS yedeği için acil earcon normalden uzun ve tizdir', () {
      const synth = BinauralSynthesizer();
      final normal = synth.earconTones(Earcon.speechFallback);
      final critical = synth.earconTones(Earcon.speechFallbackCritical);

      expect(
        synth.earconDuration(Earcon.speechFallbackCritical),
        greaterThan(synth.earconDuration(Earcon.speechFallback)),
      );
      final maxCritical = critical.map((t) => t.hz).reduce((a, b) => a > b ? a : b);
      expect(maxCritical, greaterThan(normal.first.hz));
      // Üç ayrı darbe (aralarında sessizlik)
      expect(critical.where((t) => t.hz > 0).length, 3);
    });
  });
}

({double left, double right}) _stereoRms(Uint8List wav) {
  final bd = ByteData.sublistView(wav);
  var sumL = 0.0;
  var sumR = 0.0;
  final frames = (wav.length - 44) ~/ 4;
  for (var i = 0; i < frames; i++) {
    final l = bd.getInt16(44 + i * 4, Endian.little).toDouble();
    final r = bd.getInt16(44 + i * 4 + 2, Endian.little).toDouble();
    sumL += l * l;
    sumR += r * r;
  }
  return (left: math.sqrt(sumL / frames), right: math.sqrt(sumR / frames));
}
