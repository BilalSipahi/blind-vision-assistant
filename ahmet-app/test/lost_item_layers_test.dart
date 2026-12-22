import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:blindvision/features/lost_item/data/color_filter.dart';
import 'package:blindvision/features/lost_item/data/frame_image.dart';
import 'package:blindvision/features/lost_item/data/frame_quality.dart';
import 'package:blindvision/features/lost_item/data/hybrid_item_detector.dart';
import 'package:blindvision/features/lost_item/data/openai_compatible_vlm_detector.dart';
import 'package:blindvision/features/lost_item/data/vlm_config.dart';
import 'package:blindvision/features/lost_item/domain/item_detector.dart';
import 'package:blindvision/features/lost_item/domain/item_query_parser.dart';
import 'package:blindvision/services/vision/frame_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;

ItemQuery _q(String text) => ItemQueryParser.parse(text)!.query;

/// Netlik ölçümünü geçen, desenli bir görüntü.
img.Image _sharpImage({int w = 64, int h = 48}) {
  final im = img.Image(width: w, height: h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final on = ((x ~/ 4) + (y ~/ 4)).isEven;
      im.setPixelRgb(x, y, on ? 220 : 40, on ? 200 : 60, on ? 180 : 80);
    }
  }
  return im;
}

img.Image _flat(int r, int g, int b, {int w = 64, int h = 48}) {
  final im = img.Image(width: w, height: h);
  img.fill(im, color: img.ColorRgb8(r, g, b));
  return im;
}

final _frame = VisionFrame.jpeg(bytes: Uint8List(0));

String _completion(Object content) => jsonEncode({
      'choices': [
        {
          'message': {'role': 'assistant', 'content': content is String ? content : jsonEncode(content)},
        },
      ],
    });

const _config = VlmConfig(baseUrl: 'http://192.168.1.20:11434', model: 'qwen2.5vl:7b');

void main() {
  group('VlmConfig', () {
    test('adres /v1 ile ya da onsuz verilebilir', () {
      for (final base in [
        'http://h:11434',
        'http://h:11434/',
        'http://h:11434/v1',
        'http://h:11434/v1/chat/completions',
      ]) {
        final c = VlmConfig(baseUrl: base, model: 'm');
        expect(c.chatCompletionsUri.toString(), 'http://h:11434/v1/chat/completions', reason: base);
        expect(c.modelsUri.toString(), 'http://h:11434/v1/models', reason: base);
      }
      expect(const VlmConfig().isConfigured, isFalse);
      expect(const VlmConfig(baseUrl: 'http://h').isConfigured, isFalse);
      expect(_config.hasApiKey, isFalse);
    });

    test('ayar dosyası --dart-define değerlerini ezer, bozuk dosya yok sayılır', () async {
      final dir = await Directory.systemTemp.createTemp('vlm_cfg');
      addTearDown(() => dir.delete(recursive: true));
      final store = VlmConfigStore(directory: () async => dir);
      const defaults = VlmConfig(baseUrl: 'http://a', model: 'x');
      expect((await store.load(defaults: defaults)).baseUrl, 'http://a');

      await store.save(defaults.copyWith(baseUrl: 'http://b', apiKey: 'k'));
      final loaded = await store.load(defaults: defaults);
      expect(loaded.baseUrl, 'http://b');
      expect(loaded.model, 'x');
      expect(loaded.apiKey, 'k');

      await File('${dir.path}/${VlmConfigStore.fileName}').writeAsString('{bozuk');
      expect((await store.load(defaults: defaults)).baseUrl, 'http://a');
    });
  });

  group('İstek ve cevap biçimi', () {
    test('istek OpenAI chat completions biçiminde; renk ve nitelik eklenir', () {
      final body = OpenAiCompatibleVlmDetector.buildRequestBody(
        model: 'qwen2.5vl:7b',
        query: _q('büyük siyah şarj kablomu bul'),
        jpeg: Uint8List.fromList([1, 2, 3]),
      );
      expect(body['model'], 'qwen2.5vl:7b');
      expect(body['temperature'], 0);
      expect(body['response_format'], {'type': 'json_object'});
      final messages = body['messages'] as List;
      expect(messages.first['role'], 'system');
      final parts = messages.last['content'] as List;
      final text = parts.first['text'] as String;
      expect(text, contains('"charging cable"'));
      expect(text, contains('Required color: black.'));
      expect(text, contains('Required attributes: big.'));
      expect(text, contains('büyük siyah şarj kablomu bul'));
      expect(parts.last['image_url']['url'], 'data:image/jpeg;base64,AQID');

      final noFormat = OpenAiCompatibleVlmDetector.buildRequestBody(
        model: 'm',
        query: _q('anahtarımı bul'),
        jpeg: Uint8List(0),
        jsonResponseFormat: false,
      );
      expect(noFormat.containsKey('response_format'), isFalse);
    });

    test('kesir, 0–1000 ve piksel koordinatlarını 0–1\'e çevirir', () {
      final frac = OpenAiCompatibleVlmDetector.parseAnswer(
        '{"found": true, "confidence": "high", "box": [0.5, 0.6, 0.7, 0.8], "image_quality": "ok"}',
      )!;
      expect(frac.found, isTrue);
      expect(frac.confidence, 0.9);
      expect([frac.left, frac.top, frac.right, frac.bottom], [0.5, 0.6, 0.7, 0.8]);

      final permille = OpenAiCompatibleVlmDetector.parseAnswer(
        '{"found": true, "confidence": "medium", "box": [500, 600, 700, 800]}',
        imageWidth: 512,
        imageHeight: 384,
      )!;
      expect(permille.left, closeTo(0.5, 1e-9));
      expect(permille.bottom, closeTo(0.8, 1e-9));

      final pixels = OpenAiCompatibleVlmDetector.parseAnswer(
        '{"found": true, "confidence": "high", "box": [256, 192, 384, 288]}',
        imageWidth: 512,
        imageHeight: 384,
      )!;
      expect(pixels.left, closeTo(0.5, 1e-9));
      expect(pixels.right, closeTo(0.75, 1e-9));
      expect(pixels.top, closeTo(0.5, 1e-9));
    });

    test('kod bloğu, metin "true", ters kutu ve yalnızca bölge cevabı tolere edilir', () {
      final fenced = OpenAiCompatibleVlmDetector.parseAnswer(
        'Elbette!\n```json\n{"found": "true", "confidence": 0.8, "box": [0.7, 0.8, 0.5, 0.6]}\n```',
      )!;
      expect(fenced.found, isTrue);
      expect(fenced.confidence, 0.8);
      expect(fenced.left, 0.5);
      expect(fenced.right, 0.7);

      final zone = OpenAiCompatibleVlmDetector.parseAnswer(
        '{"found": true, "confidence": "high", "horizontal": "orta-sağ", "description": "masada"}',
      )!;
      expect(zone.approximate, isTrue);
      expect((zone.left! + zone.right!) / 2, closeTo(0.67, 1e-9));
      expect(zone.description, 'masada');

      expect(OpenAiCompatibleVlmDetector.parseAnswer('Göremiyorum.'), isNull);
      expect(OpenAiCompatibleVlmDetector.parseAnswer('{bozuk json}'), isNull);
    });

    test('kötü görüntü kalitesinde "buldum" cevabı geçersizdir', () {
      final a = OpenAiCompatibleVlmDetector.parseAnswer(
        '{"found": true, "confidence": "high", "box": [0.1, 0.1, 0.3, 0.3], "image_quality": "dark"}',
      )!;
      expect(a.found, isFalse);
      expect(a.qualityIssue, FrameQualityIssue.dark);
    });
  });

  group('OpenAiCompatibleVlmDetector', () {
    late DateTime now;
    late List<http.Request> requests;

    OpenAiCompatibleVlmDetector make(
      FutureOr<http.Response> Function(http.Request req) handler, {
      img.Image? image,
      VlmConfig config = _config,
    }) {
      requests = [];
      return OpenAiCompatibleVlmDetector(
        config: config,
        client: MockClient((req) async {
          requests.add(req);
          return handler(req);
        }),
        clock: () => now,
        imageLoader: (_, _) async => image ?? _sharpImage(),
      );
    }

    setUp(() => now = DateTime(2026, 12, 22, 10));

    test('bulunan eşyayı kutusuyla döndürür; anahtar yoksa Authorization eklenmez', () async {
      final vlm = make((_) => http.Response(
            _completion({'found': true, 'confidence': 'high', 'box': [0.6, 0.4, 0.8, 0.7], 'description': 'kupanın yanında'}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ));
      final r = await vlm.detect(_q('anahtarımı bul'), _frame);
      expect(r.error, isNull);
      expect(r.best!.xCenter, closeTo(0.7, 1e-9));
      expect(r.best!.layer, DetectorLayer.localVlm);
      expect(r.best!.description, 'kupanın yanında');
      expect(requests.single.url.toString(), 'http://192.168.1.20:11434/v1/chat/completions');
      expect(requests.single.headers.containsKey('Authorization'), isFalse);
    });

    test('anahtar verilirse Bearer başlığıyla gider', () async {
      final vlm = make(
        (_) => http.Response(_completion({'found': false, 'confidence': 'low'}), 200),
        config: _config.copyWith(apiKey: 'gizli'),
      );
      await vlm.detect(_q('anahtarımı bul'), _frame);
      expect(requests.single.headers['Authorization'], 'Bearer gizli');
    });

    test('düşük güvenli ya da konumsuz "buldum" yok sayılır', () async {
      var reply = {'found': true, 'confidence': 'low', 'box': [0.1, 0.1, 0.2, 0.2]};
      final vlm = make((_) => http.Response(_completion(reply), 200));
      expect((await vlm.detect(_q('cüzdanımı bul'), _frame)).detections, isEmpty);
      reply = {'found': true, 'confidence': 'high'};
      expect((await vlm.detect(_q('cüzdanımı bul'), _frame)).detections, isEmpty);
    });

    test('karanlık ya da kapalı karede hiç istek atılmaz', () async {
      final dark = make((_) => http.Response('', 500), image: _flat(15, 15, 15));
      final r = await dark.detect(_q('anahtarımı bul'), _frame);
      expect(r.qualityIssue, FrameQualityIssue.occluded);
      expect(requests, isEmpty);

      final dim = make((_) => http.Response('', 500), image: _flat(30, 30, 30));
      // Düz gri: karanlık eşiğinin altında ama tek düze değil sayılmaz → kapalı
      // değil, karanlık.
      final r2 = await dim.detect(_q('anahtarımı bul'), _frame);
      expect(r2.qualityIssue, isNotNull);
      expect(requests, isEmpty);

      final blurry = make((_) => http.Response('', 500), image: _flat(150, 150, 150));
      expect((await blurry.detect(_q('anahtarımı bul'), _frame)).qualityIssue, FrameQualityIssue.blurry);
      expect(requests, isEmpty);
    });

    test('response_format reddedilirse bir kez onsuz dener ve bunu hatırlar', () async {
      final vlm = make((req) {
        final body = jsonDecode(req.body) as Map;
        if (body.containsKey('response_format')) return http.Response('{"error":"unknown field"}', 400);
        return http.Response(_completion({'found': true, 'confidence': 'high', 'box': [0.4, 0.4, 0.6, 0.6]}), 200);
      });
      expect((await vlm.detect(_q('anahtarımı bul'), _frame)).detections, hasLength(1));
      expect(requests, hasLength(2));
      await vlm.detect(_q('anahtarımı bul'), _frame);
      expect(requests, hasLength(3), reason: 'ikinci aramada doğrudan onsuz gider');
    });

    test('üst üste 2 hata → 15 sn erişilemiyor, sonra yeniden dener', () async {
      final vlm = make((_) => throw const SocketException('ağ yok'));
      expect(vlm.availability, DetectorAvailability.ready);
      expect((await vlm.detect(_q('anahtarımı bul'), _frame)).error, startsWith('network'));
      expect(vlm.availability, DetectorAvailability.ready);
      await vlm.detect(_q('anahtarımı bul'), _frame);
      expect(vlm.availability, DetectorAvailability.unreachable);

      final skipped = await vlm.detect(_q('anahtarımı bul'), _frame);
      expect(skipped.error, 'backoff');
      expect(requests, hasLength(2));

      now = now.add(const Duration(seconds: 16));
      expect(vlm.availability, DetectorAvailability.ready);
    });

    test('zaman aşımı hata sayılır ve uygulamayı kilitlemez', () async {
      final vlm = OpenAiCompatibleVlmDetector(
        config: const VlmConfig(baseUrl: 'http://h', model: 'm', timeout: Duration(milliseconds: 50)),
        client: MockClient((_) => Completer<http.Response>().future),
        clock: () => now,
        imageLoader: (_, _) async => _sharpImage(),
      );
      final r = await vlm.detect(_q('anahtarımı bul'), _frame);
      expect(r.error, 'timeout');
      expect(vlm.isBusy, isFalse);
    });

    test('ayar yoksa istek atmaz; bağlantı denemesi /v1/models kullanır', () async {
      final unset = make((_) => http.Response('', 200), config: const VlmConfig());
      expect(unset.availability, DetectorAvailability.notConfigured);
      expect((await unset.detect(_q('anahtarımı bul'), _frame)).error, 'not_configured');
      expect(await unset.ping(), isFalse);
      expect(requests, isEmpty);

      final vlm = make((req) => http.Response('{"data":[]}', req.url.path == '/v1/models' ? 200 : 404));
      expect(await vlm.ping(), isTrue);
    });
  });

  group('Kare kalitesi ve dönüştürme', () {
    test('ortam ışığı sınıflanır', () {
      const a = FrameQualityAnalyzer();
      expect(a.analyze(_flat(20, 20, 20)).ambientLight, AmbientLight.dark);
      expect(a.analyze(_flat(80, 80, 80)).ambientLight, AmbientLight.dim);
      final sharp = a.analyze(_sharpImage());
      expect(sharp.ambientLight, AmbientLight.bright);
      expect(sharp.issue, isNull);
    });

    test('YUV420 kare küçültülüp döndürülür', () {
      const w = 64, h = 32;
      final y = Uint8List(w * h)..fillRange(0, w * h, 200);
      final u = Uint8List(w * h ~/ 4)..fillRange(0, w * h ~/ 4, 128);
      final v = Uint8List(w * h ~/ 4)..fillRange(0, w * h ~/ 4, 128);
      final frame = VisionFrame.yuv420(
        width: w,
        height: h,
        rotation: 90,
        planes: [
          FramePlane(bytes: y, bytesPerRow: w),
          FramePlane(bytes: u, bytesPerRow: w ~/ 2, bytesPerPixel: 1),
          FramePlane(bytes: v, bytesPerRow: w ~/ 2, bytesPerPixel: 1),
        ],
      );
      final rgb = FrameImageConverter.toRgb(frame, maxSide: 32)!;
      expect(rgb.width, 16, reason: '90° döndürülünce en ↔ boy');
      expect(rgb.height, 32);
      final p = rgb.getPixel(5, 5);
      expect([p.r, p.g, p.b], [200, 200, 200]);
      expect(FrameImageConverter.encodeJpeg(rgb).take(2), [0xFF, 0xD8]);
    });
  });

  group('ColorFilter', () {
    test('temel renkler doğru sınıflanır', () {
      expect(ColorFilter.classify(220, 30, 30), ItemColor.red);
      expect(ColorFilter.classify(30, 90, 220), ItemColor.blue);
      expect(ColorFilter.classify(20, 30, 90), ItemColor.navy);
      expect(ColorFilter.classify(40, 180, 60), ItemColor.green);
      expect(ColorFilter.classify(230, 210, 40), ItemColor.yellow);
      expect(ColorFilter.classify(240, 240, 240), ItemColor.white);
      expect(ColorFilter.classify(20, 20, 20), ItemColor.black);
      expect(ColorFilter.classify(128, 128, 128), ItemColor.gray);
      expect(ColorFilter.classify(110, 70, 30), ItemColor.brown);
      expect(ColorFilter.classify(140, 50, 200), ItemColor.purple);
    });

    test('kutu ortasına bakar: mavi bardak geçer, beyaz bardak elenir', () {
      final im = _flat(240, 240, 240, w: 100, h: 100);
      // Sol yarıda mavi bardak.
      img.fillRect(im, x1: 10, y1: 10, x2: 40, y2: 60, color: img.ColorRgb8(30, 90, 220));
      const blueBox = ItemDetection(label: 'bardak', confidence: 0.8, left: 0.05, top: 0.05, right: 0.45, bottom: 0.65, layer: DetectorLayer.onDevice);
      const whiteBox = ItemDetection(label: 'bardak', confidence: 0.8, left: 0.55, top: 0.05, right: 0.95, bottom: 0.65, layer: DetectorLayer.onDevice);
      const f = ColorFilter();
      expect(f.matches(im, blueBox, ItemColor.blue), isTrue);
      expect(f.matches(im, whiteBox, ItemColor.blue), isFalse);
      expect(f.matches(im, whiteBox, ItemColor.white), isTrue);
      expect(f.score(im, blueBox, ItemColor.navy).targetShare, greaterThan(0.5), reason: 'lacivert ailesi maviyi kapsar');
    });
  });

  group('HybridItemDetector', () {
    late DateTime now;
    late List<HybridNotice> notices;

    setUp(() {
      now = DateTime(2026, 12, 22, 10);
      notices = [];
    });

    HybridItemDetector make({_FakeDetector? local, _FakeDetector? vlm, img.Image? colorImage}) => HybridItemDetector(
          onDevice: local,
          vlm: vlm,
          clock: () => now,
          onNotice: notices.add,
          colorImageLoader: (_) => colorImage,
        );

    test('katman planı: sınıf içi → yerel, renk → renk süzgeci, sınıf dışı → VLM', () {
      final h = make(local: _FakeDetector(DetectorLayer.onDevice), vlm: _FakeDetector(DetectorLayer.localVlm));
      expect(h.plan(_q('kumandayı bul')).primary, DetectorLayer.onDevice);
      expect(h.plan(_q('kumandayı bul')).vlmFallback, isTrue);
      expect(h.plan(_q('mavi kupa nerede')).primary, DetectorLayer.onDeviceColorFilter);
      expect(h.plan(_q('anahtarımı bul')).primary, DetectorLayer.localVlm);
      expect(h.plan(_q('tespihimi bul')).primary, DetectorLayer.localVlm);
      expect(h.plan(_q('büyük kırmızı çantamı bul')).primary, DetectorLayer.localVlm,
          reason: 'renk dışı nitelik yerel modelle kontrol edilemez');
    });

    test('çevrimdışı: sınıf dışı eşya için net mesaj, sınıf içi yerel modelle sürer', () {
      final h = make(local: _FakeDetector(DetectorLayer.onDevice), vlm: _FakeDetector(DetectorLayer.localVlm, availability: DetectorAvailability.unreachable));
      final key = h.plan(_q('anahtarımı bul'));
      expect(key.primary, isNull);
      expect(key.notice, HybridNotice.offlineUnsupported);
      expect(key.notice!.message,
          'Bu eşya çevrimdışı listede yok. Yerel sunucu veya akıllı tarama bağlantısı sağlandığında arayabilirim.');
      expect(h.plan(_q('kumandayı bul')).primary, DetectorLayer.onDevice);
      expect(h.plan(_q('büyük kırmızı çantamı bul')).primary, DetectorLayer.onDeviceColorFilter,
          reason: 'VLM yoksa nitelik atlanıp yerel modelle aranır');
    });

    test('renk süzgeci uymayan kutuyu eler', () async {
      final im = _flat(240, 240, 240, w: 100, h: 100);
      final local = _FakeDetector(DetectorLayer.onDevice, detections: const [
        ItemDetection(label: 'bardak', confidence: 0.8, left: 0.1, top: 0.1, right: 0.4, bottom: 0.6, layer: DetectorLayer.onDevice, classIndex: 41),
      ]);
      final h = make(local: local, colorImage: im);
      final r = await h.detect(_q('mavi kupa nerede'), _frame);
      expect(r.layer, DetectorLayer.onDeviceColorFilter);
      expect(r.detections, isEmpty);
      final white = await h.detect(_q('beyaz kupa nerede'), _frame);
      expect(white.detections.single.layer, DetectorLayer.onDeviceColorFilter);
    });

    test('yerel model 3 sn emin olamazsa VLM arka planda devreye girer', () async {
      final local = _FakeDetector(DetectorLayer.onDevice, detections: const [
        ItemDetection(label: 'kumanda', confidence: 0.3, left: 0.1, top: 0.1, right: 0.2, bottom: 0.2, layer: DetectorLayer.onDevice),
      ]);
      final vlm = _FakeDetector(DetectorLayer.localVlm, detections: const [
        ItemDetection(label: 'kumanda', confidence: 0.9, left: 0.5, top: 0.5, right: 0.6, bottom: 0.6, layer: DetectorLayer.localVlm),
      ]);
      final h = make(local: local, vlm: vlm);
      final q = _q('kumandayı bul');
      expect((await h.detect(q, _frame)).layer, DetectorLayer.onDevice);
      expect(vlm.calls, 0);

      now = now.add(const Duration(seconds: 3));
      final r1 = await h.detect(q, _frame);
      expect(r1.layer, DetectorLayer.onDevice, reason: 'VLM cevabı henüz gelmedi; kare beklemez');
      expect(vlm.calls, 1);
      expect(notices, [HybridNotice.switchedToVlm]);
      await h.vlmSettled;

      final r2 = await h.detect(q, _frame);
      expect(r2.layer, DetectorLayer.localVlm);
      expect(r2.best!.confidence, 0.9);
    });

    test('VLM yavaşken aynı anda tek istek ve en sık 1,2 sn\'de bir', () async {
      final gate = Completer<void>();
      final vlm = _FakeDetector(DetectorLayer.localVlm, gate: gate);
      final h = make(vlm: vlm);
      final q = _q('anahtarımı bul');
      expect((await h.detect(q, _frame)).pending, isTrue);
      now = now.add(const Duration(seconds: 2));
      await h.detect(q, _frame);
      expect(vlm.calls, 1, reason: 'ilki bitmeden ikincisi başlamaz');
      gate.complete();
      await h.vlmSettled;
      await h.detect(q, _frame); // hazır sonucu tüketir
      await h.detect(q, _frame); // aralık geçti → yeni istek
      expect(vlm.calls, 2);
      await h.detect(q, _frame);
      expect(vlm.calls, 2, reason: 'aralık dolmadan yeni istek yok');
    });

    test('VLM koparsa bir kez bildirir ve yerel modele döner', () async {
      final local = _FakeDetector(DetectorLayer.onDevice);
      final vlm = _FakeDetector(DetectorLayer.localVlm);
      final h = make(local: local, vlm: vlm)..reset();
      final key = _q('anahtarımı bul');
      final remote = _q('kumandayı bul');

      vlm.availability = DetectorAvailability.unreachable;
      expect((await h.detect(key, _frame)).error, 'no_layer');
      expect(notices, [HybridNotice.vlmLostCannotSearch]);
      await h.detect(key, _frame);
      expect(notices, hasLength(1), reason: 'aynı durum tekrar söylenmez');

      vlm.availability = DetectorAvailability.ready;
      await h.detect(remote, _frame);
      expect(notices.last, HybridNotice.vlmRestored);

      vlm.availability = DetectorAvailability.unreachable;
      final r = await h.detect(remote, _frame);
      expect(notices.last, HybridNotice.vlmLostUsingLocal);
      expect(r.layer, DetectorLayer.onDevice);
    });
  });
}

class _FakeDetector implements ItemDetector {
  _FakeDetector(
    this.layer, {
    this.detections = const <ItemDetection>[],
    this.availability = DetectorAvailability.ready,
    this.gate,
  });

  @override
  final DetectorLayer layer;
  final List<ItemDetection> detections;
  @override
  DetectorAvailability availability;
  final Completer<void>? gate;
  int calls = 0;

  /// Gerçek cihaz içi katman gibi: yalnızca modelin sınıflarını tanır.
  @override
  bool canHandle(ItemQuery query) => layer == DetectorLayer.localVlm || query.inModelVocabulary;

  @override
  Future<ItemDetectionResult> detect(ItemQuery query, VisionFrame frame) async {
    calls++;
    if (gate != null) await gate!.future;
    return ItemDetectionResult(layer: layer, detections: detections);
  }

  @override
  Future<void> dispose() async {}
}
