import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

import '../../../services/vision/frame_source.dart';
import '../domain/item_detector.dart';
import 'frame_image.dart';
import 'frame_quality.dart';
import 'vlm_config.dart';

/// VLM'in bir kare için cevabı (ayrıştırılmış).
class VlmAnswer {
  const VlmAnswer({
    required this.found,
    required this.confidence,
    this.left,
    this.top,
    this.right,
    this.bottom,
    this.approximate = false,
    this.qualityIssue,
    this.description,
  });

  final bool found;

  /// 0–1 ("high" 0,9 · "medium" 0,6 · "low" 0,3).
  final double confidence;
  final double? left;
  final double? top;
  final double? right;
  final double? bottom;

  /// Kutu yok, yalnızca "sol/orta/sağ" bölgesi geldi.
  final bool approximate;
  final FrameQualityIssue? qualityIssue;
  final String? description;

  bool get hasLocation => left != null && top != null && right != null && bottom != null;
}

/// Serbest metin sorusunun ham sonucu ([OpenAiCompatibleVlmDetector.ask]).
class VlmTextResult {
  const VlmTextResult({this.content, this.qualityIssue, this.error});

  /// Modelin yazdığı metin (ayrıştırma ve doğrulama soran tarafındadır).
  final String? content;
  final FrameQualityIssue? qualityIssue;

  /// `not_configured` · `backoff` · `busy` · `timeout` · `http_…` · `network: …`.
  final String? error;
}

/// Sağlayıcıdan bağımsız, OpenAI uyumlu `/v1/chat/completions` istemcisi.
///
/// Varsayılan hedef yerel ağdaki Ollama / llama.cpp / vLLM sunucusudur
/// (Qwen2-VL, Qwen2.5-VL, LLaVA…): kareler yerel ağda kalır. Yalnızca
/// [VlmConfig] değiştirilerek başka bir OpenAI uyumlu servise geçilebilir.
///
/// Davranış:
/// - Aynı anda tek istek; kare karanlık/bulanıksa hiç istek atılmaz.
/// - Sunucu `response_format`'ı reddederse bir kez onsuz denenir ve hatırlanır.
/// - Üst üste [failuresBeforeBackoff] hata → [backoff] boyunca "erişilemiyor";
///   bu sürede istek atılmaz, katman yöneticisi yerel modele döner.
class OpenAiCompatibleVlmDetector implements ItemDetector {
  OpenAiCompatibleVlmDetector({
    required this._config,
    http.Client? client,
    DateTime Function()? clock,
    Future<img.Image?> Function(VisionFrame frame, int maxSide)? imageLoader,
    this.quality = const FrameQualityAnalyzer(),
    this.failuresBeforeBackoff = 2,
    this.backoff = const Duration(seconds: 15),
    this.minConfidence = 0.5,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _clock = clock ?? DateTime.now,
        _imageLoader = imageLoader ??
            ((frame, maxSide) => FrameImageConverter.toRgbInBackground(frame, maxSide: maxSide));

  VlmConfig _config;
  final http.Client _client;
  final bool _ownsClient;
  final DateTime Function() _clock;
  final Future<img.Image?> Function(VisionFrame, int) _imageLoader;
  final FrameQualityAnalyzer quality;
  final int failuresBeforeBackoff;
  final Duration backoff;

  /// Bu güvenin altındaki "buldum" cevapları yok sayılır.
  final double minConfidence;

  bool _busy = false;
  bool _supportsResponseFormat = true;
  int _consecutiveFailures = 0;
  DateTime? _backoffUntil;

  /// Son ölçülen kare kalitesi (test kaydında ortam ışığı için).
  FrameQualityReport? lastQuality;

  VlmConfig get config => _config;

  /// Ayar değişince (test ayarları sayfası) hata sayacı da sıfırlanır.
  set config(VlmConfig value) {
    _config = value;
    _consecutiveFailures = 0;
    _backoffUntil = null;
    _supportsResponseFormat = true;
  }

  bool get isBusy => _busy;

  @override
  DetectorLayer get layer => DetectorLayer.localVlm;

  @override
  DetectorAvailability get availability {
    if (!_config.isConfigured) return DetectorAvailability.notConfigured;
    final until = _backoffUntil;
    if (until != null && _clock().isBefore(until)) return DetectorAvailability.unreachable;
    return DetectorAvailability.ready;
  }

  @override
  bool canHandle(ItemQuery query) => _config.isConfigured;

  /// "Bağlantıyı dene": `GET /v1/models`. Hata fırlatmaz.
  Future<bool> ping() async {
    if (!_config.isConfigured) return false;
    try {
      final res = await _client.get(_config.modelsUri, headers: _headers()).timeout(_config.connectTimeout);
      final ok = res.statusCode >= 200 && res.statusCode < 300;
      if (ok) {
        _consecutiveFailures = 0;
        _backoffUntil = null;
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<ItemDetectionResult> detect(ItemQuery query, VisionFrame frame) async {
    final started = _clock();
    Duration elapsed() => _clock().difference(started);
    if (!_config.isConfigured) {
      return const ItemDetectionResult(layer: DetectorLayer.localVlm, error: 'not_configured');
    }
    if (availability == DetectorAvailability.unreachable) {
      return const ItemDetectionResult(layer: DetectorLayer.localVlm, error: 'backoff');
    }
    if (_busy) {
      return const ItemDetectionResult(layer: DetectorLayer.localVlm, pending: true);
    }
    _busy = true;
    try {
      final image = await _imageLoader(frame, _config.maxImageSide);
      if (image == null) {
        return ItemDetectionResult(layer: DetectorLayer.localVlm, error: 'frame_decode', latency: elapsed());
      }
      final report = quality.analyze(image);
      lastQuality = report;
      if (report.issue != null) {
        return ItemDetectionResult(layer: DetectorLayer.localVlm, qualityIssue: report.issue, latency: elapsed());
      }
      final jpeg = FrameImageConverter.encodeJpeg(image);
      final content = await _send(query, jpeg);
      final answer = parseAnswer(content, imageWidth: image.width, imageHeight: image.height);
      _consecutiveFailures = 0;
      if (answer == null) {
        return ItemDetectionResult(layer: DetectorLayer.localVlm, error: 'bad_response', latency: elapsed());
      }
      if (answer.qualityIssue != null) {
        return ItemDetectionResult(layer: DetectorLayer.localVlm, qualityIssue: answer.qualityIssue, latency: elapsed());
      }
      if (!answer.found || !answer.hasLocation || answer.confidence < minConfidence) {
        return ItemDetectionResult(layer: DetectorLayer.localVlm, latency: elapsed());
      }
      return ItemDetectionResult(
        layer: DetectorLayer.localVlm,
        latency: elapsed(),
        detections: <ItemDetection>[
          ItemDetection(
            label: query.target,
            confidence: answer.confidence,
            left: answer.left!,
            top: answer.top!,
            right: answer.right!,
            bottom: answer.bottom!,
            layer: DetectorLayer.localVlm,
            description: answer.description,
          ),
        ],
      );
    } on _VlmHttpError catch (e) {
      _recordFailure();
      return ItemDetectionResult(layer: DetectorLayer.localVlm, error: e.message, latency: elapsed());
    } on TimeoutException {
      _recordFailure();
      return ItemDetectionResult(layer: DetectorLayer.localVlm, error: 'timeout', latency: elapsed());
    } catch (e) {
      _recordFailure();
      return ItemDetectionResult(layer: DetectorLayer.localVlm, error: 'network: ${e.runtimeType}', latency: elapsed());
    } finally {
      _busy = false;
    }
  }

  /// Bir kare hakkında serbest soru (Market Modu). Eşya aramasıyla aynı
  /// sunucu ayarını, tek istek kuralını ve hata beklemesini kullanır.
  Future<VlmTextResult> ask({
    required String system,
    required String user,
    required VisionFrame frame,
    int maxImageSide = 1024,
    int maxTokens = 300,
  }) async {
    if (!_config.isConfigured) return const VlmTextResult(error: 'not_configured');
    if (availability == DetectorAvailability.unreachable) return const VlmTextResult(error: 'backoff');
    if (_busy) return const VlmTextResult(error: 'busy');
    _busy = true;
    try {
      final image = await _imageLoader(frame, maxImageSide);
      if (image == null) return const VlmTextResult(error: 'frame_decode');
      // Büyük görüntünün ölçümü ve sıkıştırması arayüzü dondurmasın.
      final analyzer = quality;
      final (issue, jpeg) = await Isolate.run(() {
        // Netlik eşikleri 512 piksellik kareler içindir.
        final longest = math.max(image.width, image.height);
        final small = longest <= 512 ? image : img.copyResize(image, width: image.width * 512 ~/ longest);
        return (analyzer.analyze(small).issue, FrameImageConverter.encodeJpeg(image, quality: 85));
      });
      if (issue != null) return VlmTextResult(qualityIssue: issue);
      final content = await _post((withFormat) => _chatBody(
            model: _config.model,
            system: system,
            user: user,
            jpeg: jpeg,
            maxTokens: maxTokens,
            jsonResponseFormat: withFormat,
          ));
      _consecutiveFailures = 0;
      return VlmTextResult(content: content);
    } on _VlmHttpError catch (e) {
      _recordFailure();
      return VlmTextResult(error: e.message);
    } on TimeoutException {
      _recordFailure();
      return const VlmTextResult(error: 'timeout');
    } catch (e) {
      _recordFailure();
      return VlmTextResult(error: 'network: ${e.runtimeType}');
    } finally {
      _busy = false;
    }
  }

  void _recordFailure() {
    _consecutiveFailures++;
    if (_consecutiveFailures >= failuresBeforeBackoff) {
      _backoffUntil = _clock().add(backoff);
      _consecutiveFailures = 0;
    }
  }

  Map<String, String> _headers() => <String, String>{
        'Content-Type': 'application/json',
        if (_config.hasApiKey) 'Authorization': 'Bearer ${_config.apiKey}',
      };

  Future<String> _send(ItemQuery query, Uint8List jpeg) => _post((withFormat) => buildRequestBody(
        model: _config.model,
        query: query,
        jpeg: jpeg,
        jsonResponseFormat: withFormat,
      ));

  Future<String> _post(Map<String, dynamic> Function(bool withFormat) body) async {
    Future<http.Response> post(bool withFormat) => _client
        .post(_config.chatCompletionsUri, headers: _headers(), body: jsonEncode(body(withFormat)))
        .timeout(_config.timeout);

    var res = await post(_supportsResponseFormat);
    if (_supportsResponseFormat && res.statusCode >= 400 && res.statusCode < 500 && res.statusCode != 401 && res.statusCode != 403) {
      // Bazı sunucular response_format'ı tanımaz: bir kez onsuz dene.
      final retry = await post(false);
      if (retry.statusCode >= 200 && retry.statusCode < 300) _supportsResponseFormat = false;
      res = retry;
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw _VlmHttpError('http_${res.statusCode}');
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes));
    final content = (decoded is Map ? decoded['choices'] : null) is List
        ? ((decoded['choices'] as List).firstOrNull as Map?)?['message']?['content']
        : null;
    if (content is String) return content;
    if (content is List) {
      // Bazı sunucular içeriği parça listesi olarak döndürür.
      return content.map((p) => p is Map ? (p['text'] ?? '') : '').join();
    }
    throw const _VlmHttpError('no_content');
  }

  static const String systemPrompt =
      'You help a blind user find an object with a phone camera. '
      'Look only at the image. Reply with a single JSON object and nothing else. '
      'If you are not sure the exact target is visible, set "found" to false. Never guess. '
      'If the image is too dark, blurry or blocked to decide, set "image_quality" accordingly and "found" to false.';

  /// İstek gövdesi (OpenAI chat completions biçimi).
  @visibleForTesting
  static Map<String, dynamic> buildRequestBody({
    required String model,
    required ItemQuery query,
    required Uint8List jpeg,
    bool jsonResponseFormat = true,
  }) {
    final target = query.englishHint ?? query.target;
    final details = <String>[
      if (query.color != null) 'Required color: ${query.color!.english}.',
      if (query.attributes.isNotEmpty)
        'Required attributes: ${query.attributes.map((a) => a.english).join(', ')}.',
    ].join(' ');
    final userText = 'Target: "$target". The user said in Turkish: "${query.rawText}". '
        '${details.isEmpty ? '' : '$details '}'
        'If several match, pick the most likely one. Answer with this JSON schema: '
        '{"found": true|false, "confidence": "high"|"medium"|"low", '
        '"x_center": 0..1, "y_center": 0..1, "box": [left, top, right, bottom] as fractions 0..1 of the image, '
        '"horizontal": "sol"|"orta-sol"|"orta"|"orta-sag"|"sag", '
        '"image_quality": "ok"|"blurry"|"dark"|"occluded", '
        '"description": "short location in Turkish, max 8 words"}';
    return _chatBody(
      model: model,
      system: systemPrompt,
      user: userText,
      jpeg: jpeg,
      maxTokens: 200,
      jsonResponseFormat: jsonResponseFormat,
    );
  }

  static Map<String, dynamic> _chatBody({
    required String model,
    required String system,
    required String user,
    required Uint8List jpeg,
    required int maxTokens,
    required bool jsonResponseFormat,
  }) {
    return <String, dynamic>{
      'model': model,
      'temperature': 0,
      'max_tokens': maxTokens,
      if (jsonResponseFormat) 'response_format': <String, String>{'type': 'json_object'},
      'messages': <Map<String, dynamic>>[
        <String, dynamic>{'role': 'system', 'content': system},
        <String, dynamic>{
          'role': 'user',
          'content': <Map<String, dynamic>>[
            <String, dynamic>{'type': 'text', 'text': user},
            <String, dynamic>{
              'type': 'image_url',
              'image_url': <String, String>{'url': 'data:image/jpeg;base64,${base64Encode(jpeg)}'},
            },
          ],
        },
      ],
    };
  }

  static const Map<String, double> _zones = <String, double>{
    'sol': 0.15,
    'orta-sol': 0.33,
    'orta': 0.5,
    'orta-sag': 0.67,
    'sag': 0.85,
    'left': 0.15,
    'center-left': 0.33,
    'center': 0.5,
    'center-right': 0.67,
    'right': 0.85,
  };

  /// Model cevabını ayrıştırır; JSON bulunamazsa `null`. Kod bloğu, ekstra
  /// metin, metin olarak "true", 0–1 / 0–1000 / piksel koordinatlar tolere edilir.
  @visibleForTesting
  static VlmAnswer? parseAnswer(String content, {int? imageWidth, int? imageHeight}) {
    final start = content.indexOf('{');
    final end = content.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(content.substring(start, end + 1));
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    final m = decoded;

    final found = _bool(m['found']);
    final confidence = _confidence(m['confidence']);
    final quality = switch ('${m['image_quality'] ?? 'ok'}'.toLowerCase()) {
      'dark' => FrameQualityIssue.dark,
      'blurry' => FrameQualityIssue.blurry,
      'occluded' => FrameQualityIssue.occluded,
      _ => null,
    };
    final description = m['description'] is String ? (m['description'] as String).trim() : null;

    double? l, t, r, b;
    var approximate = false;
    final box = m['box'];
    if (box is List && box.length == 4 && box.every((v) => v is num)) {
      final v = _normalize(box.cast<num>(), imageWidth, imageHeight);
      l = v[0];
      t = v[1];
      r = v[2];
      b = v[3];
    } else if (m['x_center'] is num) {
      final v = _normalize(<num>[m['x_center'] as num, (m['y_center'] as num?) ?? 0.5, 0, 0], imageWidth, imageHeight);
      l = (v[0] - 0.08).clamp(0.0, 1.0);
      r = (v[0] + 0.08).clamp(0.0, 1.0);
      t = (v[1] - 0.08).clamp(0.0, 1.0);
      b = (v[1] + 0.08).clamp(0.0, 1.0);
      approximate = true;
    } else {
      final zone = _zones['${m['horizontal'] ?? ''}'.toLowerCase().replaceAll('ğ', 'g').replaceAll('_', '-').trim()];
      if (zone != null) {
        l = zone - 0.1;
        r = zone + 0.1;
        t = 0.4;
        b = 0.6;
        approximate = true;
      }
    }
    if (l != null && r != null && t != null && b != null) {
      if (r < l) (l, r) = (r, l);
      if (b < t) (t, b) = (b, t);
      if (r - l <= 0 || b - t <= 0) l = t = r = b = null;
    }
    return VlmAnswer(
      found: found && quality == null,
      confidence: confidence,
      left: l,
      top: t,
      right: r,
      bottom: b,
      approximate: approximate,
      qualityIssue: quality,
      description: description,
    );
  }

  static bool _bool(Object? v) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    final s = '$v'.toLowerCase().trim();
    return s == 'true' || s == 'yes' || s == 'evet' || s == 'var';
  }

  static double _confidence(Object? v) {
    if (v is num) return (v > 1 ? v / 100 : v).toDouble().clamp(0.0, 1.0);
    return switch ('$v'.toLowerCase().trim()) {
      'high' || 'yuksek' || 'yüksek' => 0.9,
      'medium' || 'orta' => 0.6,
      'low' || 'dusuk' || 'düşük' => 0.3,
      _ => 0.5,
    };
  }

  /// [x1, y1, x2, y2] → 0–1. Değerler ≤ 1 ise kesir; hepsi görüntü
  /// boyutları içindeyse piksel (Qwen2.5-VL); değilse 0–1000 (Qwen2-VL).
  static List<double> _normalize(List<num> v, int? w, int? h) {
    final maxV = v.fold<num>(0, (a, b) => b > a ? b : a);
    if (maxV <= 1) return v.map((e) => e.toDouble()).toList();
    final xs = <num>[v[0], v[2]];
    final ys = <num>[v[1], v[3]];
    final fitsPixels = w != null &&
        h != null &&
        xs.every((x) => x <= w) &&
        ys.every((y) => y <= h);
    if (fitsPixels) {
      return <double>[v[0] / w, v[1] / h, v[2] / w, v[3] / h].map((e) => e.clamp(0.0, 1.0)).toList();
    }
    return v.map((e) => (e / 1000).clamp(0.0, 1.0).toDouble()).toList();
  }

  @override
  Future<void> dispose() async {
    if (_ownsClient) _client.close();
  }
}

class _VlmHttpError implements Exception {
  const _VlmHttpError(this.message);
  final String message;
}
