import 'package:blindvision/core/models/obstacle_alert.dart' show AlertUrgency;
import 'package:blindvision/core/models/sensor_reading.dart';
import 'package:blindvision/features/lost_item/application/lost_item_controller.dart';
import 'package:blindvision/features/lost_item/domain/distance_source.dart';
import 'package:blindvision/features/lost_item/domain/item_detector.dart';
import 'package:blindvision/features/lost_item/domain/item_query_parser.dart';
import 'package:blindvision/features/lost_item/domain/lost_item_guidance.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

ItemQuery _q(String t) => ItemQueryParser.parse(t)!.query;

ItemDetection _det(double x, double y, double size, {DetectorLayer layer = DetectorLayer.onDevice}) => ItemDetection(
      label: 'x',
      confidence: 0.8,
      left: x - size / 2,
      right: x + size / 2,
      top: y - size / 2,
      bottom: y + size / 2,
      layer: layer,
    );

ItemDetectionResult _hit(double x, double y, double size, {DetectorLayer layer = DetectorLayer.onDevice}) =>
    ItemDetectionResult(layer: layer, detections: [_det(x, y, size, layer: layer)]);

const _miss = ItemDetectionResult(layer: DetectorLayer.onDevice);

List<String> _spoken(List<GuidanceEvent> e) => [for (final x in e) if (x is GuidanceSpeak) x.text];

void main() {
  final t0 = DateTime(2026, 12, 22, 10);
  Duration ms(int v) => Duration(milliseconds: v);

  group('LostItemGuidance', () {
    test('yön ve mesafe cümleleri', () {
      expect(LostItemGuidance.describeGuidance(0.5, 0.5), 'tam önünde');
      expect(LostItemGuidance.describeGuidance(0.1, 0.5), 'sola');
      expect(LostItemGuidance.describeGuidance(0.3, 0.5), 'biraz sola');
      expect(LostItemGuidance.describeGuidance(0.7, 0.8), 'biraz sağa, aşağı');
      expect(LostItemGuidance.describeGuidance(0.5, 0.2), 'biraz yukarı');
      expect(LostItemGuidance.distanceText(const DistanceEstimate(0.5, DistanceOrigin.boxArea)), 'yaklaşık bir kol boyu');
      expect(LostItemGuidance.distanceText(const DistanceEstimate(1.4, DistanceOrigin.boxArea)), 'yaklaşık 1,5 metre');
      expect(LostItemGuidance.distanceText(const DistanceEstimate(2.1, DistanceOrigin.ultrasonic)), '2 metre');
      expect(LostItemGuidance.capitalize('ilaç kutusu'), 'İlaç kutusu');
    });

    test('tek karelik yanlış tespit konuşturmaz: son 5 karenin 3\'ü gerekir', () {
      final g = LostItemGuidance(query: _q('bardağımı bul'), startedAt: t0);
      expect(_spoken(g.onResult(_hit(0.5, 0.5, 0.2), t0)), isEmpty);
      expect(_spoken(g.onResult(_miss, t0.add(ms(100)))), isEmpty);
      expect(_spoken(g.onResult(_hit(0.5, 0.5, 0.2), t0.add(ms(200)))), isEmpty);
      expect(_spoken(g.onResult(_hit(0.5, 0.5, 0.2), t0.add(ms(300)))), ['Bardak görüldü. Tam önünde, yaklaşık 1 metre.']);
      expect(g.status, SearchStatus.seen);
    });

    test('VLM tespiti 4 sn içinde aynı yerde iki kez gelmeli', () {
      final g = LostItemGuidance(query: _q('anahtarımı bul'), startedAt: t0);
      const vlm = DetectorLayer.localVlm;
      expect(_spoken(g.onResult(_hit(0.3, 0.5, 0.1, layer: vlm), t0)), isEmpty);
      // Çok farklı yer: doğrulanmaz.
      expect(_spoken(g.onResult(_hit(0.8, 0.5, 0.1, layer: vlm), t0.add(ms(1500)))), isEmpty);
      final e = g.onResult(_hit(0.75, 0.5, 0.1, layer: vlm), t0.add(ms(3000)));
      expect(_spoken(e).single, startsWith('Anahtar görüldü. Biraz sağa'));
      expect(g.layer, DetectorLayer.localVlm);
    });

    test('yön değişince en erken 1,8 sn, değişmese 5,5 sn\'de bir konuşur', () {
      final g = LostItemGuidance(query: _q('bardağımı bul'), startedAt: t0);
      for (var i = 0; i < 3; i++) {
        g.onResult(_hit(0.5, 0.5, 0.2), t0.add(ms(100 * i)));
      }
      // Yön değişti ama 1,8 sn dolmadı.
      expect(_spoken(g.onResult(_hit(0.1, 0.5, 0.2), t0.add(ms(1000)))), isEmpty);
      expect(_spoken(g.onResult(_hit(0.1, 0.5, 0.2), t0.add(ms(2100)))), ['Sola, yaklaşık 1 metre.']);
      // Aynı yön: 5,5 sn dolana kadar sessiz.
      var t = t0.add(ms(2100));
      for (var i = 1; i <= 50; i++) {
        t = t0.add(ms(2100 + i * 100));
        expect(_spoken(g.onResult(_hit(0.1, 0.5, 0.2), t)), isEmpty, reason: '$i');
      }
      expect(_spoken(g.onResult(_hit(0.1, 0.5, 0.2), t0.add(ms(7600)))), ['Sola, yaklaşık 1 metre.']);
    });

    test('görünürken titreşim + 3B bip; yaklaştıkça sıklaşır, azimut yöne göre', () {
      final g = LostItemGuidance(query: _q('bardağımı bul'), startedAt: t0);
      List<GuidanceEvent> last = const [];
      for (var i = 0; i < 3; i++) {
        last = g.onResult(_hit(0.8, 0.5, 0.1), t0.add(ms(100 * i)));
      }
      final cue = last.whereType<GuidanceCue>().single;
      expect(cue.azimuthDeg, closeTo(36, 1e-6));
      expect(cue.urgency, AlertUrgency.low);
      expect(last.whereType<GuidancePulse>(), hasLength(1));
      expect(LostItemGuidance.pulseInterval(2.0), ms(900));
      expect(LostItemGuidance.pulseInterval(0.35), ms(150));
    });

    test('kadrajdan çıkınca son yönü hatırlar', () {
      final g = LostItemGuidance(query: _q('kumandayı bul'), startedAt: t0);
      for (var i = 0; i < 3; i++) {
        g.onResult(_hit(0.85, 0.5, 0.1), t0.add(ms(100 * i)));
      }
      final e = g.tick(t0.add(ms(200 + 1500)));
      expect(_spoken(e), ['Az önce sağdaydı, telefonu biraz sağa çevir.']);
      expect((e.single as GuidanceSpeak).important, isTrue);
      expect(g.status, SearchStatus.lost);
      expect(g.repeat(t0.add(ms(2000))).text, 'Az önce sağdaydı, telefonu biraz sağa çevir.');
    });

    test('ortada ve yakınsa beklemeden "elini uzat"; sensör 0,45 m altını ölçerse de', () {
      final g = LostItemGuidance(query: _q('bardağımı bul'), startedAt: t0);
      for (var i = 0; i < 2; i++) {
        g.onResult(_hit(0.5, 0.5, 0.2), t0.add(ms(100 * i)));
      }
      final e = g.onResult(_hit(0.5, 0.5, 0.6), t0.add(ms(200)));
      expect(_spoken(e), ['Bardak tam önünde, bir kol boyu mesafede. Elini uzat.']);
      expect(e.last, isA<GuidanceEnded>().having((x) => x.found, 'found', true));
      expect(g.status, SearchStatus.found);
      expect(g.onResult(_hit(0.1, 0.5, 0.2), t0.add(ms(300))), isEmpty, reason: 'bulduktan sonra kendiliğinden devam etmez');

      final sensor = LostItemGuidance(
        query: _q('bardağımı bul'),
        startedAt: t0,
        distance: UltrasonicDistanceSource(() => SensorReading(rawCm: 40, filteredCm: 40, source: SensorSource.usbSerial, timestamp: t0)),
      );
      for (var i = 0; i < 2; i++) {
        sensor.onResult(_hit(0.5, 0.5, 0.05), t0.add(ms(100 * i)));
      }
      expect(sensor.onResult(_hit(0.5, 0.5, 0.05), t0.add(ms(200))).last, isA<GuidanceEnded>());
    });

    test('kalite uyarısı 6 sn\'de bir; VLM beklerken sessiz', () {
      final g = LostItemGuidance(query: _q('anahtarımı bul'), startedAt: t0);
      const dark = ItemDetectionResult(layer: DetectorLayer.localVlm, qualityIssue: FrameQualityIssue.dark);
      expect(_spoken(g.onResult(dark, t0)), [FrameQualityIssue.dark.message]);
      expect(_spoken(g.onResult(dark, t0.add(ms(3000)))), isEmpty);
      expect(g.qualityIssue, FrameQualityIssue.dark);
      expect(g.repeat(t0.add(ms(3500))).text, FrameQualityIssue.dark.message);
      expect(_spoken(g.onResult(dark, t0.add(ms(6100)))), hasLength(1));
      const pending = ItemDetectionResult(layer: DetectorLayer.localVlm, pending: true);
      expect(g.onResult(pending, t0.add(ms(6200))), isEmpty);
    });

    test('zaman aşımı: model içi 30 sn, VLM 45 sn', () {
      expect(LostItemGuidance(query: _q('bardağımı bul'), startedAt: t0).timeout, const Duration(seconds: 30));
      expect(LostItemGuidance(query: _q('anahtarımı bul'), startedAt: t0).timeout, const Duration(seconds: 45));
      final g = LostItemGuidance(query: _q('anahtarımı bul'), startedAt: t0);
      expect(g.tick(t0.add(const Duration(seconds: 44))), isEmpty);
      expect(_spoken(g.tick(t0.add(const Duration(seconds: 45)))), ['Anahtar görünmedi. Başka bir yerde deneyelim.']);
      expect(g.status, SearchStatus.notFound);
    });
  });

  group('DistanceSource', () {
    final reading = SensorReading(rawCm: 120, filteredCm: 120, source: SensorSource.bluetoothSpp, timestamp: t0);

    test('ultrasonik yalnızca hedef ortadayken ve ölçüm tazeyken', () {
      final u = UltrasonicDistanceSource(() => reading);
      expect(u.estimate(_det(0.5, 0.5, 0.1), t0)?.meters, 1.2);
      expect(u.estimate(_det(0.8, 0.5, 0.1), t0), isNull, reason: 'koni dışında');
      expect(u.estimate(_det(0.5, 0.5, 0.1), t0.add(ms(800))), isNull, reason: 'bayat');
    });

    test('VL53L1X ayarsızken ölçmez; ayarlıyken önceliklidir', () {
      final unset = Vl53l1xAdapter()..onMeasurement(0.3, t0);
      expect(unset.isConfigured, isFalse);
      expect(unset.estimate(_det(0.5, 0.5, 0.1), t0), isNull);

      final tof = Vl53l1xAdapter(serviceUuid: 'servis', characteristicUuid: 'karakteristik')..onMeasurement(0.6, t0);
      final chain = CompositeDistanceSource([tof, UltrasonicDistanceSource(() => reading), const BoxAreaDistanceEstimator()]);
      expect(chain.estimate(_det(0.5, 0.5, 0.1), t0)?.origin, DistanceOrigin.tof);
      expect(chain.estimate(_det(0.6, 0.5, 0.1), t0)?.origin, DistanceOrigin.ultrasonic);
      expect(chain.estimate(_det(0.9, 0.5, 0.1), t0)?.origin, DistanceOrigin.boxArea);
    });

    test('kutu alanından kaba tahmin', () {
      const b = BoxAreaDistanceEstimator();
      expect(b.estimate(_det(0.5, 0.5, 0.548), t0)!.meters, closeTo(0.35, 0.01));
      expect(b.estimate(_det(0.5, 0.5, 0.1), t0)!.meters, closeTo(1.9, 0.01));
      expect(b.estimate(_det(0.5, 0.5, 0.1), t0)!.measured, isFalse);
    });
  });

  group('LostItemController', () {
    LostItemSnapshot snap({String? dir, SearchStatus status = SearchStatus.seen, DetectorLayer? layer = DetectorLayer.onDevice}) =>
        LostItemSnapshot(target: 'bardak', status: status, instruction: dir, layer: layer);

    test('sürekli alanlar en sık 200 ms\'de bir; durum/katman değişimi hemen', () async {
      var now = t0;
      final c = ProviderContainer(overrides: [
        lostItemControllerProvider.overrideWith(() => LostItemController(clock: () => now)),
      ]);
      addTearDown(c.dispose);
      final states = <LostItemUiState>[];
      c.listen(lostItemControllerProvider, (_, s) => states.add(s), fireImmediately: false);
      final n = c.read(lostItemControllerProvider.notifier);

      n.report(snap(dir: 'sola'));
      expect(states.last.sonYon, 'sola');
      now = now.add(ms(50));
      n.report(snap(dir: 'biraz sola'));
      expect(states, hasLength(1), reason: 'seyreltildi');
      now = now.add(ms(50));
      n.report(snap(dir: 'biraz sola', layer: DetectorLayer.localVlm));
      expect(states.last.aktifAlgilamaKatmani, DetectorLayer.localVlm, reason: 'katman değişimi beklemez');
      now = now.add(ms(60));
      n.report(snap(dir: 'tam önünde', layer: DetectorLayer.localVlm));
      await Future<void>.delayed(ms(250));
      expect(states.last.sonYon, 'tam önünde', reason: 'bekleyen değer zamanlayıcıyla yansır');

      n.announce('Bardak görüldü.');
      n.announce('Bardak görüldü.');
      expect(states.last.announcement!.id, greaterThan(states[states.length - 2].announcement!.id));

      n.report(snap(status: SearchStatus.found));
      expect(states.last.bulunduDurumu, SearchStatus.found);
      expect(states.last.isSearching, isFalse);
      n.clear();
      expect(states.last.aktifAramaHedefi, isNull);
    });
  });
}
