import 'dart:typed_data';

import 'package:blindvision/core/models/obstacle_alert.dart';
import 'package:blindvision/services/audio/spatial_audio_service.dart';
import 'package:blindvision/services/hardware/hardware_trigger_source.dart';
import 'package:blindvision/services/vision/frame_source.dart';
import 'package:blindvision/services/vision/yuv_converter.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _jpeg(List<int> body) =>
    Uint8List.fromList(<int>[0xFF, 0xD8, ...body, 0xFF, 0xD9]);

void main() {
  group('MjpegFrameParser', () {
    test('sınır başlıkları arasından tam kareleri ayırır', () {
      final parser = MjpegFrameParser();
      final stream = <int>[
        ...'--frame\r\nContent-Type: image/jpeg\r\n\r\n'.codeUnits,
        ..._jpeg(<int>[1, 2, 3]),
        ...'\r\n--frame\r\n\r\n'.codeUnits,
        ..._jpeg(<int>[4, 5]),
      ];
      final frames = parser.addChunk(stream);
      expect(frames, hasLength(2));
      expect(frames[0], _jpeg(<int>[1, 2, 3]));
      expect(frames[1], _jpeg(<int>[4, 5]));
    });

    test('parçalara bölünmüş kareyi (FF işareti dahil) birleştirir', () {
      final parser = MjpegFrameParser();
      final jpeg = _jpeg(<int>[9, 8, 7, 6]);
      expect(parser.addChunk(<int>[0x41, 0xFF]), isEmpty);
      expect(parser.addChunk(jpeg.sublist(1, 4)), isEmpty);
      final frames = parser.addChunk(jpeg.sublist(4, jpeg.length - 1));
      expect(frames, isEmpty);
      final done = parser.addChunk(<int>[0xD9]);
      expect(done.single, jpeg);
    });

    test('sınırı aşan yarım kare atılır', () {
      final parser = MjpegFrameParser(maxFrameBytes: 8);
      expect(parser.addChunk(<int>[0xFF, 0xD8, ...List<int>.filled(20, 1)]), isEmpty);
      // Atıldıktan sonra yeni kare normal ayrışır.
      expect(parser.addChunk(_jpeg(<int>[3])).single, _jpeg(<int>[3]));
    });
  });

  group('VisionFrame', () {
    test('JPEG ve YUV420 kareleri ayırt edilir', () {
      final jpeg = VisionFrame.jpeg(bytes: _jpeg(<int>[1]));
      expect(jpeg.isJpeg, isTrue);
      expect(jpeg.isYuv420, isFalse);

      final plane = FramePlane(bytes: Uint8List(4), bytesPerRow: 2);
      final yuv = VisionFrame.yuv420(
        width: 2,
        height: 2,
        rotation: 90,
        planes: <FramePlane>[plane, plane, plane],
      );
      expect(yuv.isJpeg, isFalse);
      expect(yuv.isYuv420, isTrue);
    });
  });

  group('YUV420 → NV21', () {
    test('satır dolgusunu atlar ve V/U sırasıyla serpiştirir', () {
      // 4x2 kare, Y satır adımı 6 (2 bayt dolgu), UV piksel adımı 2.
      final nv21 = convertYuv420ToNv21(
        Yuv420Input(
          width: 4,
          height: 2,
          y: Uint8List.fromList(<int>[1, 2, 3, 4, 0, 0, 5, 6, 7, 8, 0, 0]),
          u: Uint8List.fromList(<int>[10, 0, 11, 0]),
          v: Uint8List.fromList(<int>[20, 0, 21, 0]),
          yRowStride: 6,
          uvRowStride: 4,
          uvPixelStride: 2,
        ),
      );
      expect(nv21, <int>[1, 2, 3, 4, 5, 6, 7, 8, 20, 10, 21, 11]);
    });

    test('kısa düzlemde taşmadan nötr renk (128) kullanır', () {
      final nv21 = convertYuv420ToNv21(
        Yuv420Input(
          width: 2,
          height: 2,
          y: Uint8List.fromList(<int>[1, 2, 3]),
          u: Uint8List(0),
          v: Uint8List(0),
          yRowStride: 2,
          uvRowStride: 2,
          uvPixelStride: 1,
        ),
      );
      expect(nv21, <int>[1, 2, 3, 0, 128, 128]);
    });

    test('Isolate sürümü aynı sonucu verir', () async {
      final input = Yuv420Input(
        width: 2,
        height: 2,
        y: Uint8List.fromList(<int>[1, 2, 3, 4]),
        u: Uint8List.fromList(<int>[7]),
        v: Uint8List.fromList(<int>[9]),
        yRowStride: 2,
        uvRowStride: 1,
        uvPixelStride: 1,
      );
      expect(
        await convertYuv420ToNv21InBackground(input),
        convertYuv420ToNv21(input),
      );
    });
  });

  group('HardwareTriggerSource', () {
    test('ses tuşu eylemleri komutlara çevrilir', () {
      expect(VolumeKeyTriggerSource.mapAction('push_to_talk'), HardwareTrigger.pushToTalk);
      expect(VolumeKeyTriggerSource.mapAction('describe_scene'), HardwareTrigger.describeScene);
      expect(VolumeKeyTriggerSource.mapAction('next_mode'), HardwareTrigger.nextMode);
      expect(VolumeKeyTriggerSource.mapAction('bilinmeyen'), isNull);
    });

    test('BLE bildirim baytları çözülür', () {
      expect(BleTriggerSource.decode(<int>[0x01]), HardwareTrigger.pushToTalk);
      expect(BleTriggerSource.decode(<int>[0x04]), HardwareTrigger.previousMode);
      expect(BleTriggerSource.decode(<int>[0x7F]), isNull);
      expect(BleTriggerSource.decode(<int>[]), isNull);
    });

    test('merkez kaynakları birleştirir ve tuş sıçramasını süzer', () async {
      var now = DateTime(2026, 12, 22, 10);
      final sim = SimulatedTriggerSource();
      final ble = BleTriggerSource();
      final hub = HardwareTriggerHub(
        sources: <HardwareTriggerSource>[sim, ble],
        clock: () => now,
      );
      final received = <HardwareTrigger>[];
      final sub = hub.triggers.listen(received.add);
      await hub.start();

      Future<void> flush() => Future<void>.delayed(Duration.zero);
      sim.simulate(HardwareTrigger.pushToTalk);
      await flush();
      ble.handleNotification(<int>[0x01]); // 0 ms sonra: sıçrama, süzülür
      await flush();
      now = now.add(const Duration(milliseconds: 300));
      ble.handleNotification(<int>[0x01]);
      await flush();
      sim.simulate(HardwareTrigger.nextMode); // farklı komut süzülmez
      await flush();

      expect(received, <HardwareTrigger>[
        HardwareTrigger.pushToTalk,
        HardwareTrigger.pushToTalk,
        HardwareTrigger.nextMode,
      ]);
      expect(hub.sourceOf<BleTriggerSource>(), same(ble));
      await sub.cancel();
      await hub.dispose();
    });
  });

  group('DirectionalCueParams', () {
    test('derece ve metreyi sentez aralığına çevirir', () {
      final left = DirectionalCueParams.from(
        azimuthDeg: -45,
        distanceM: 1.2,
        urgency: AlertUrgency.medium,
      );
      expect(left.azimuth, closeTo(-0.5, 1e-9));
      expect(left.distanceCm, 120);

      final clamped = DirectionalCueParams.from(
        azimuthDeg: 400,
        distanceM: 0.05,
        urgency: AlertUrgency.high,
      );
      expect(clamped.azimuth, 1.0);
      expect(clamped.distanceCm, 30);

      final bad = DirectionalCueParams.from(
        azimuthDeg: double.nan,
        distanceM: double.infinity,
        urgency: AlertUrgency.low,
      );
      expect(bad.azimuth, 0.0);
      expect(bad.distanceCm, 350);
    });
  });

  test('Esp32MjpegFrameSource bağlanamazsa yeniden dener ve temiz kapanır', () async {
    final source = Esp32MjpegFrameSource(
      streamUri: Uri.parse('http://127.0.0.1:1/stream'),
      reconnectDelay: const Duration(milliseconds: 20),
    );
    await source.start();
    expect(source.isRunning, isFalse);
    await source.dispose();
    expect(source.name, 'ESP32-CAM');
  });
}
