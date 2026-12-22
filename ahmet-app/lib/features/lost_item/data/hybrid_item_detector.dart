import 'dart:async';

import 'package:image/image.dart' as img;

import '../../../services/vision/frame_source.dart';
import '../domain/item_detector.dart';
import 'color_filter.dart';
import 'frame_image.dart';

/// Katman yöneticisinin kullanıcıya söylenmesi gereken durum değişiklikleri.
enum HybridNotice {
  /// Eşya modelin listesinde yok ve VLM erişilemiyor/ayarlı değil.
  offlineUnsupported(
    'Bu eşya çevrimdışı listede yok. Yerel sunucu veya akıllı tarama bağlantısı sağlandığında arayabilirim.',
  ),

  /// VLM koptu; eşya modelde olduğu için yerel modelle sürüyor.
  vlmLostUsingLocal('Akıllı tarama bağlantısı koptu, yerel modelle aramaya devam ediyorum.'),

  /// VLM koptu ve eşya yalnızca VLM ile aranabiliyordu.
  vlmLostCannotSearch('Akıllı tarama bağlantısı koptu. Bu eşyayı bağlantı gelince arayabilirim.'),

  /// Yerel model zorlanıyor, VLM devreye girdi.
  switchedToVlm('Akıllı taramaya geçiyorum.'),

  /// VLM geri geldi.
  vlmRestored('Akıllı tarama yeniden bağlandı.');

  const HybridNotice(this.message);
  final String message;
}

/// Bir sorgu için katman planı.
class LayerPlan {
  const LayerPlan({this.primary, this.vlmFallback = false, this.notice});

  /// İlk denenecek katman; `null` ise sorgu şu an aranamaz.
  final DetectorLayer? primary;

  /// Yerel model zorlanırsa VLM'e çıkılabilir mi?
  final bool vlmFallback;

  /// Plan yapılırken söylenmesi gereken durum (ör. çevrimdışı).
  final HybridNotice? notice;
}

/// Üç katmanı tek [ItemDetector] arkasında yönetir.
///
/// - Eşya modelde varsa ve renk dışı nitelik yoksa: cihaz içi model
///   (renk istenmişse kutu içi renk süzgeciyle).
/// - Yerel model [escalateAfter] boyunca [escalateBelow] güveni aşamazsa ya
///   da eşya modelde yoksa / renk dışı nitelik varsa: VLM.
/// - VLM yavaştır: arka planda çalışır, kareler beklemez; cevabı geldiğinde
///   sonraki karede bir kez döner.
/// - VLM koparsa yerel modele döner ve [onNotice] ile bunu bildirir.
class HybridItemDetector implements ItemDetector {
  HybridItemDetector({
    this.onDevice,
    this.vlm,
    this.colorFilter = const ColorFilter(),
    this.onNotice,
    DateTime Function()? clock,
    img.Image? Function(VisionFrame frame)? colorImageLoader,
    this.vlmInterval = const Duration(milliseconds: 1200),
    this.escalateBelow = 0.45,
    this.escalateAfter = const Duration(seconds: 3),
  })  : _clock = clock ?? DateTime.now,
        _colorImageLoader = colorImageLoader ?? ((f) => FrameImageConverter.toRgb(f, maxSide: 256));

  final ItemDetector? onDevice;
  final ItemDetector? vlm;
  final ColorFilter colorFilter;
  final void Function(HybridNotice notice)? onNotice;
  final DateTime Function() _clock;
  final img.Image? Function(VisionFrame) _colorImageLoader;
  final Duration vlmInterval;
  final double escalateBelow;
  final Duration escalateAfter;

  DateTime? _weakSince;
  DateTime? _lastVlmStart;
  Future<void>? _vlmInFlight;
  ItemDetectionResult? _vlmReady;
  bool _escalated = false;
  bool _vlmWasReady = true;

  /// Son karede kullanılan katman (arayüz ve test kaydı için).
  DetectorLayer? activeLayer;

  bool _ready(ItemDetector? d) => d != null && d.availability == DetectorAvailability.ready;

  /// Sorgu için hangi katmanların kullanılacağı.
  LayerPlan plan(ItemQuery query) {
    final localOk = _ready(onDevice) && onDevice!.canHandle(query);
    final vlmOk = _ready(vlm);
    if (localOk && !query.hasNonColorAttributes) {
      return LayerPlan(
        primary: query.color != null ? DetectorLayer.onDeviceColorFilter : DetectorLayer.onDevice,
        vlmFallback: vlmOk,
      );
    }
    if (vlmOk) return const LayerPlan(primary: DetectorLayer.localVlm);
    // Nitelik kontrol edilemez ama eşya modelde var: yerel modelle ara.
    if (localOk) {
      return LayerPlan(
        primary: query.color != null ? DetectorLayer.onDeviceColorFilter : DetectorLayer.onDevice,
      );
    }
    return const LayerPlan(notice: HybridNotice.offlineUnsupported);
  }

  /// Yeni aramada zamanlayıcıları ve bekleyen VLM sonucunu sıfırlar.
  void reset() {
    _weakSince = null;
    _lastVlmStart = null;
    _vlmReady = null;
    _escalated = false;
    _vlmWasReady = _ready(vlm);
  }

  @override
  DetectorLayer get layer => activeLayer ?? DetectorLayer.onDevice;

  @override
  DetectorAvailability get availability =>
      _ready(onDevice) || _ready(vlm) ? DetectorAvailability.ready : DetectorAvailability.notConfigured;

  @override
  bool canHandle(ItemQuery query) => plan(query).primary != null;

  @override
  Future<ItemDetectionResult> detect(ItemQuery query, VisionFrame frame) async {
    _watchVlmAvailability(query);
    final p = plan(query);
    final primary = p.primary;
    if (primary == null) {
      activeLayer = null;
      return const ItemDetectionResult(layer: DetectorLayer.onDevice, error: 'no_layer');
    }

    if (primary == DetectorLayer.localVlm) {
      activeLayer = DetectorLayer.localVlm;
      return _vlmTick(query, frame);
    }

    // Yerel model önde.
    var local = await onDevice!.detect(query, frame);
    if (query.color != null && local.detections.isNotEmpty) {
      local = _applyColor(local, frame, query.color!);
    }
    final now = _clock();
    final strong = (local.best?.confidence ?? 0) >= escalateBelow;
    if (strong) {
      _weakSince = null;
      if (_escalated) _escalated = false;
      activeLayer = local.layer;
      // Bekleyen VLM sonucu artık gereksiz.
      _vlmReady = null;
      return local;
    }
    _weakSince ??= now;
    if (p.vlmFallback && now.difference(_weakSince!) >= escalateAfter) {
      if (!_escalated) {
        _escalated = true;
        onNotice?.call(HybridNotice.switchedToVlm);
      }
      final v = _vlmTick(query, frame);
      final vr = await v;
      if (vr.detections.isNotEmpty || vr.qualityIssue != null) {
        activeLayer = DetectorLayer.localVlm;
        return vr;
      }
    }
    activeLayer = local.layer;
    return local;
  }

  ItemDetectionResult _applyColor(ItemDetectionResult local, VisionFrame frame, ItemColor color) {
    final image = _colorImageLoader(frame);
    if (image == null) return local;
    final kept = <ItemDetection>[
      for (final d in local.detections)
        if (colorFilter.matches(image, d, color))
          ItemDetection(
            label: d.label,
            confidence: d.confidence,
            left: d.left,
            top: d.top,
            right: d.right,
            bottom: d.bottom,
            layer: DetectorLayer.onDeviceColorFilter,
            classIndex: d.classIndex,
          ),
    ];
    return ItemDetectionResult(
      layer: DetectorLayer.onDeviceColorFilter,
      detections: kept,
      latency: local.latency,
      qualityIssue: local.qualityIssue,
      error: local.error,
    );
  }

  /// VLM'i arka planda başlatır; hazır sonuç varsa bir kez döndürür.
  Future<ItemDetectionResult> _vlmTick(ItemQuery query, VisionFrame frame) async {
    final ready = _vlmReady;
    if (ready != null) {
      _vlmReady = null;
      return ready;
    }
    final now = _clock();
    final canStart = _vlmInFlight == null &&
        (_lastVlmStart == null || now.difference(_lastVlmStart!) >= vlmInterval);
    if (canStart && _ready(vlm)) {
      _lastVlmStart = now;
      _vlmInFlight = vlm!.detect(query, frame).then((r) {
        _vlmReady = r;
      }).whenComplete(() => _vlmInFlight = null);
    }
    return const ItemDetectionResult(layer: DetectorLayer.localVlm, pending: true);
  }

  /// VLM koptu / geri geldi bildirimleri (yalnızca durum değişince).
  void _watchVlmAvailability(ItemQuery query) {
    if (vlm == null || vlm!.availability == DetectorAvailability.notConfigured) return;
    final nowReady = _ready(vlm);
    if (nowReady == _vlmWasReady) return;
    _vlmWasReady = nowReady;
    if (nowReady) {
      onNotice?.call(HybridNotice.vlmRestored);
    } else {
      final localOk = _ready(onDevice) && onDevice!.canHandle(query);
      onNotice?.call(localOk ? HybridNotice.vlmLostUsingLocal : HybridNotice.vlmLostCannotSearch);
      _escalated = false;
    }
  }

  /// Testler için: bekleyen VLM isteği bitene kadar bekle.
  Future<void> get vlmSettled => _vlmInFlight ?? Future<void>.value();

  @override
  Future<void> dispose() async {
    await onDevice?.dispose();
    await vlm?.dispose();
  }
}
