import 'dart:io';

import 'package:blindvision/core/engines/voice_command_router.dart';
import 'package:blindvision/features/lost_item/data/frame_quality.dart';
import 'package:blindvision/features/lost_item/domain/item_detector.dart';
import 'package:blindvision/features/lost_item/domain/item_query_parser.dart';
import 'package:blindvision/features/lost_item/domain/lost_item_guidance.dart';
import 'package:blindvision/features/lost_item/evaluation/trial_log.dart';
import 'package:blindvision/features/lost_item/evaluation/trial_log_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

ItemQuery _q(String t) => ItemQueryParser.parse(t)!.query;

ItemDetectionResult _hit(double size, {DetectorLayer layer = DetectorLayer.onDevice, Duration latency = Duration.zero}) =>
    ItemDetectionResult(
      layer: layer,
      latency: latency,
      detections: [
        ItemDetection(
          label: 'x',
          confidence: 0.8,
          left: 0.5 - size / 2,
          right: 0.5 + size / 2,
          top: 0.5 - size / 2,
          bottom: 0.5 + size / 2,
          layer: layer,
        ),
      ],
    );

TrialRecord _rec(int no, String layer, bool ok, {bool inVocab = true}) => TrialRecord(
      denemeNo: no,
      hedefSorgu: 'q$no',
      algilamaKatmani: layer,
      modelSinifIci: inVocab,
      ortamIsigi: 'aydinlik',
      bulundu: ok,
      tarih: DateTime(2026, 12, 22),
    );

void main() {
  final t0 = DateTime(2026, 12, 22, 10);
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('trial_log_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  ProviderContainer container() {
    final c = ProviderContainer(overrides: [
      trialLogProvider.overrideWith(() => TrialLogController(store: TrialLogStore(directory: () async => dir))),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  test('CSV başlığı ve satırı istenen sütun sırasında; virgüllü sorgu tırnaklanır', () {
    final r = TrialRecord(
      denemeNo: 3,
      hedefSorgu: 'Mavi kupa, nerede?',
      algilamaKatmani: 'on_device_color_filter',
      modelSinifIci: true,
      ortamIsigi: 'los',
      mesafeTahminiM: 0.456,
      bulundu: true,
      bulmaSuresiSn: 12.34,
      yanlisAlarmSayisi: 1,
      gecikmeMs: 85,
      tarih: DateTime(2026, 12, 22, 10),
    );
    final csv = TrialLogStore.toCsv([r]).split('\n');
    expect(
      csv[0],
      '\uFEFFdeneme_no,hedef_sorgu,algilama_katmani,model_sinif_ici_mi,ortam_isigi,mesafe_tahmini_m,'
      'bulundu_mu,bulma_suresi_sn,yanlis_alarm_sayisi,gecikme_ms,hata_nedeni,tarih',
    );
    expect(csv[1], startsWith('3,"Mavi kupa, nerede?",on_device_color_filter,E,los,0.46,E,12.3,1,85,,2026-12-22T10:00'));
    expect(TrialRecord.fromJson(r.toJson()).toJson(), r.toJson());
  });

  test('genel ve katman bazlı başarı; %80 hedefi en az 10 denemeyle', () {
    final records = [
      for (var i = 1; i <= 5; i++) _rec(i, 'on_device', true),
      _rec(6, 'on_device_color_filter', true),
      _rec(7, 'local_vlm', true, inVocab: false),
      _rec(8, 'local_vlm', true, inVocab: false),
      _rec(9, 'local_vlm', false, inVocab: false),
      _rec(10, 'local_vlm', true, inVocab: false),
    ];
    final s = TrialSummary(records);
    expect(s.overall.percent, 90);
    expect(s.byLayer['local_vlm']!.successes, 3);
    expect(s.byLayer['local_vlm']!.total, 4);
    expect(s.outOfVocabulary.percent, 75);
    expect(s.meetsTarget, isTrue);
    expect(s.spoken, contains('10 denemede 9 başarı, yüzde 90.'));
    expect(s.spoken, contains('Yerel akıllı tarama: 4 denemede 3.'));
    expect(s.spoken, endsWith('Yüzde 80 hedefi tuttu.'));
    expect(TrialSummary(records.take(9).toList()).meetsTarget, isFalse);
    expect(TrialSummary(records.take(9).toList()).spoken, contains('en az 10 deneme gerekiyor'));
  });

  test('kayıt kapalıyken arama hiçbir şey yazmaz', () {
    final c = container();
    final n = c.read(trialLogProvider.notifier);
    final g = LostItemGuidance(query: _q('bardağımı bul'), startedAt: t0);
    n.searchStarted(g.query, plannedLayer: DetectorLayer.onDevice, at: t0);
    n.searchEnded(g, at: t0);
    expect(c.read(trialLogProvider).records, isEmpty);
  });

  test('bulunan arama: süre, katman, ışık, gecikme ve dosyalar', () async {
    final c = container();
    final n = c.read(trialLogProvider.notifier)..setEnabled(true);
    final g = LostItemGuidance(query: _q('bardağımı bul'), startedAt: t0);
    n.searchStarted(g.query, plannedLayer: DetectorLayer.onDevice, at: t0, light: AmbientLight.dim);
    expect(c.read(trialLogProvider).activeNo, 1);
    for (var i = 0; i < 3; i++) {
      final r = _hit(i == 2 ? 0.6 : 0.2);
      n.detectionResult(r, frameIntervalMs: 100);
      g.onResult(r, t0.add(Duration(seconds: 4 + i)));
    }
    expect(g.status, SearchStatus.found);
    n.searchEnded(g, at: t0.add(const Duration(seconds: 7)));

    final r = c.read(trialLogProvider).records.single;
    expect(r.bulundu, isTrue);
    expect(r.algilamaKatmani, 'on_device');
    expect(r.ortamIsigi, 'los');
    expect(r.bulmaSuresiSn, 6.0);
    expect(r.gecikmeMs, 100);
    expect(r.hataNedeni, isNull);
    expect(c.read(trialLogProvider).activeNo, isNull);

    await Future<void>.delayed(const Duration(milliseconds: 50));
    final csv = File('${dir.path}${Platform.pathSeparator}kayip_esya_denemeleri.csv').readAsStringSync();
    expect(csv, contains('1,bardağımı bul,on_device,E,los'));
    final reloaded = TrialLogController(store: TrialLogStore(directory: () async => dir));
    final c2 = ProviderContainer(overrides: [trialLogProvider.overrideWith(() => reloaded)]);
    addTearDown(c2.dispose);
    await c2.read(trialLogProvider.notifier).load();
    expect(c2.read(trialLogProvider).records.single.denemeNo, 1);
  });

  test('bulunamayan VLM araması: neden, VLM gecikmesi; yanlış alarm ve düzeltme', () {
    final c = container();
    final n = c.read(trialLogProvider.notifier)..setEnabled(true);
    final g = LostItemGuidance(query: _q('anahtarımı bul'), startedAt: t0);
    n.searchStarted(g.query, plannedLayer: DetectorLayer.localVlm, at: t0);
    n.detectionResult(const ItemDetectionResult(layer: DetectorLayer.localVlm, qualityIssue: FrameQualityIssue.dark, latency: Duration(milliseconds: 900)));
    n.detectionResult(_hit(0.1, layer: DetectorLayer.localVlm, latency: const Duration(milliseconds: 1500)));
    expect(n.markFalseAlarm(), 'Yanlış alarm kaydedildi. Deneme 1 sürüyor.');
    g.tick(t0.add(const Duration(seconds: 45)));
    n.searchEnded(g, at: t0.add(const Duration(seconds: 45)));

    var r = c.read(trialLogProvider).records.single;
    expect(r.bulundu, isFalse);
    expect(r.algilamaKatmani, 'local_vlm');
    expect(r.modelSinifIci, isFalse);
    expect(r.hataNedeni, 'karanlik');
    expect(r.yanlisAlarmSayisi, 1);
    expect(r.gecikmeMs, 1200);

    expect(n.markLastCorrect(), 'Deneme 1 doğru bulundu olarak işaretlendi.');
    r = c.read(trialLogProvider).records.single;
    expect(r.bulundu, isTrue);
    expect(r.hataNedeni, isNull);
    expect(n.markFalseAlarm(), 'Deneme 1 yanlış eşya olarak işaretlendi.');
    r = c.read(trialLogProvider).records.single;
    expect(r.bulundu, isFalse);
    expect(r.hataNedeni, 'yanlis_esya');
    expect(r.yanlisAlarmSayisi, 2);

    final g2 = LostItemGuidance(query: _q('kumandayı bul'), startedAt: t0);
    n.searchStarted(g2.query, plannedLayer: DetectorLayer.onDevice, at: t0);
    g2.cancel();
    n.searchEnded(g2, at: t0);
    expect(c.read(trialLogProvider).records.last.denemeNo, 2);
    expect(c.read(trialLogProvider).records.last.hataNedeni, 'iptal');
  });

  test('sesli komutlar', () {
    VoiceCommandType t(String s) => VoiceCommandRouter.parse(s).type;
    expect(t('yanlış alarm'), VoiceCommandType.markTrialFalseAlarm);
    expect(t('deneme doğru'), VoiceCommandType.markTrialCorrect);
    expect(t('deneme sonuçlarını oku'), VoiceCommandType.readTrialSummary);
    expect(t('test ayarlarını aç'), VoiceCommandType.openLostItemTestPanel);
    expect(t('ayarları aç'), VoiceCommandType.openAppSettings);
  });
}
