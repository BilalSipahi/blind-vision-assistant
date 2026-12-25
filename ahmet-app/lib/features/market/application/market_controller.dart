import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/allergen.dart';
import '../domain/market_quality.dart';
import '../domain/product.dart';

/// Market modunun alt işlevi. Yatay kaydırma mod değiştirdiği için alt işlev
/// yalnızca sesli komutla değişir.
enum MarketTask {
  productScan('Ürün tarama'),
  packageReading('Ambalaj okuma'),
  priceLabel('Fiyat etiketi'),
  cart('Sepet ve liste');

  const MarketTask(this.title);
  final String title;
}

enum ScanStatus {
  idle('Barkod aranıyor'),
  lookingUp('Ürün aranıyor'),
  found('Ürün bulundu'),
  notFound('Ürün kayıtta yok'),
  reading('Ambalaj okunuyor');

  const ScanStatus(this.title);
  final String title;
}

enum MarketError {
  /// Ürün kataloglarına ulaşılamadı.
  offline,

  /// İstenen bilgi güvenle okunamadı.
  unreadable,
}

/// Tek seferlik cümlenin yanındaki titreşim.
enum MarketCue { none, found, allergen, error }

class MarketAnnouncement {
  const MarketAnnouncement({required this.id, required this.text, this.important = false, this.cue = MarketCue.none});
  final int id;
  final String text;

  /// Süren sıradan konuşmayı keser.
  final bool important;
  final MarketCue cue;
}

/// Arayüzün gördüğü seyreltilmiş özet. Kare ve satır verisi buraya girmez.
class MarketUiState {
  const MarketUiState({
    this.aktifAltIslev = MarketTask.productScan,
    this.taramaDurumu = ScanStatus.idle,
    this.bulunanUrun,
    this.aktifKatman,
    this.alerjenUyarisi = const <AllergenHit>{},
    this.hataDurumu,
    this.kaliteSorunu,
    this.announcement,
  });

  final MarketTask aktifAltIslev;
  final ScanStatus taramaDurumu;
  final Product? bulunanUrun;
  final RecognitionLayer? aktifKatman;
  final Set<AllergenHit> alerjenUyarisi;
  final MarketError? hataDurumu;
  final MarketQualityIssue? kaliteSorunu;
  final MarketAnnouncement? announcement;

  MarketUiState _with({MarketAnnouncement? announcement}) => MarketUiState(
        aktifAltIslev: aktifAltIslev,
        taramaDurumu: taramaDurumu,
        bulunanUrun: bulunanUrun,
        aktifKatman: aktifKatman,
        alerjenUyarisi: alerjenUyarisi,
        hataDurumu: hataDurumu,
        kaliteSorunu: kaliteSorunu,
        announcement: announcement ?? this.announcement,
      );

  bool _sameAs(MarketUiState o) =>
      o.aktifAltIslev == aktifAltIslev &&
      o.taramaDurumu == taramaDurumu &&
      identical(o.bulunanUrun, bulunanUrun) &&
      o.aktifKatman == aktifKatman &&
      o.alerjenUyarisi.length == alerjenUyarisi.length &&
      o.alerjenUyarisi.containsAll(alerjenUyarisi) &&
      o.hataDurumu == hataDurumu &&
      o.kaliteSorunu == kaliteSorunu;
}

/// Oturumun arayüze bildirdiği olaylar.
abstract interface class MarketUiSink {
  void report(MarketUiState state);
  void announce(String text, {bool important = false, MarketCue cue = MarketCue.none});
}

/// Market modunun arayüz durumu; ses ve titreşim `ref.listen` ile çalınır.
class MarketController extends Notifier<MarketUiState> implements MarketUiSink {
  MarketController({this.throttle = const Duration(milliseconds: 250)});

  /// Arayüz en fazla bu aralıkla yenilenir.
  final Duration throttle;
  MarketUiState? _pending;
  Timer? _flush;
  int _nextId = 1;

  @override
  MarketUiState build() {
    ref.onDispose(() => _flush?.cancel());
    return const MarketUiState();
  }

  @override
  void report(MarketUiState next) {
    _pending = next;
    if (_flush != null) return;
    _emit();
    _flush = Timer(throttle, () {
      _flush = null;
      _emit();
    });
  }

  void _emit() {
    final next = _pending;
    _pending = null;
    if (next == null || next._sameAs(state)) return;
    state = next._with(announcement: state.announcement);
  }

  @override
  void announce(String text, {bool important = false, MarketCue cue = MarketCue.none}) {
    state = state._with(
      announcement: MarketAnnouncement(id: _nextId++, text: text, important: important, cue: cue),
    );
  }
}

final marketControllerProvider = NotifierProvider<MarketController, MarketUiState>(MarketController.new);
