import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/item_detector.dart';
import '../domain/lost_item_guidance.dart';

/// Söylenecek tek seferlik cümle. [id] her duyuruda artar; aynı metin iki
/// kez söylenecekse de `ref.listen` farkı görür.
class LostItemAnnouncement {
  const LostItemAnnouncement({required this.id, required this.text, this.important = false});
  final int id;
  final String text;
  final bool important;
}

/// Arama servisinin bildirdiği anlık durum (kare başına değil, seyreltilmiş).
class LostItemSnapshot {
  const LostItemSnapshot({
    required this.target,
    required this.status,
    this.instruction,
    this.distanceMeters,
    this.layer,
    this.error,
  });

  final String target;
  final SearchStatus status;
  final String? instruction;
  final double? distanceMeters;
  final DetectorLayer? layer;
  final String? error;
}

/// Arayüzün dinlediği özet durum. Ham kareler ve tespitler burada YOK.
class LostItemUiState {
  const LostItemUiState({
    this.aktifAramaHedefi,
    this.bulunduDurumu,
    this.sonYon,
    this.tahminiMesafe,
    this.aktifAlgilamaKatmani,
    this.hataDurumu,
    this.announcement,
  });

  /// "mavi bardak"; arama yoksa `null`.
  final String? aktifAramaHedefi;
  final SearchStatus? bulunduDurumu;

  /// "biraz sola, aşağı".
  final String? sonYon;

  /// Metre.
  final double? tahminiMesafe;
  final DetectorLayer? aktifAlgilamaKatmani;

  /// Kalite uyarısı, bağlantı kopması vb. (`null` = sorun yok).
  final String? hataDurumu;
  final LostItemAnnouncement? announcement;

  bool get isSearching => aktifAramaHedefi != null && !(bulunduDurumu?.isTerminal ?? true);

  LostItemUiState _withSnapshot(LostItemSnapshot s) => LostItemUiState(
        aktifAramaHedefi: s.target,
        bulunduDurumu: s.status,
        sonYon: s.instruction,
        tahminiMesafe: s.distanceMeters,
        aktifAlgilamaKatmani: s.layer,
        hataDurumu: s.error,
        announcement: announcement,
      );

  LostItemUiState _withAnnouncement(LostItemAnnouncement a) => LostItemUiState(
        aktifAramaHedefi: aktifAramaHedefi,
        bulunduDurumu: bulunduDurumu,
        sonYon: sonYon,
        tahminiMesafe: tahminiMesafe,
        aktifAlgilamaKatmani: aktifAlgilamaKatmani,
        hataDurumu: hataDurumu,
        announcement: a,
      );
}

/// Kayıp Eşya özet durumunun tek kaynağı.
///
/// Arama servisi kare başına [report] çağırabilir; durum en sık
/// [throttle]'da bir değişir. Hedef, durum, katman ve hata değişimleri
/// beklemeden yansır (bunlar ses/titreşim tetikler).
class LostItemController extends Notifier<LostItemUiState> {
  LostItemController({this.throttle = const Duration(milliseconds: 200), DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final Duration throttle;
  final DateTime Function() _clock;

  DateTime? _lastEmit;
  LostItemSnapshot? _pending;
  Timer? _flush;
  int _nextId = 1;

  @override
  LostItemUiState build() {
    ref.onDispose(() => _flush?.cancel());
    return const LostItemUiState();
  }

  void report(LostItemSnapshot s) {
    final now = _clock();
    final cur = state;
    final discrete = cur.aktifAramaHedefi != s.target ||
        cur.bulunduDurumu != s.status ||
        cur.aktifAlgilamaKatmani != s.layer ||
        cur.hataDurumu != s.error;
    final last = _lastEmit;
    if (discrete || last == null || now.difference(last) >= throttle) {
      _emit(s, now);
      return;
    }
    _pending = s;
    _flush ??= Timer(throttle - now.difference(last), () {
      _flush = null;
      final p = _pending;
      if (p != null) _emit(p, _clock());
    });
  }

  void _emit(LostItemSnapshot s, DateTime now) {
    _pending = null;
    _lastEmit = now;
    state = state._withSnapshot(s);
  }

  /// Tek seferlik cümle (ses `ref.listen` ile çalınır).
  void announce(String text, {bool important = false}) {
    state = state._withAnnouncement(LostItemAnnouncement(id: _nextId++, text: text, important: important));
  }

  /// Arama yok.
  void clear() {
    _flush?.cancel();
    _flush = null;
    _pending = null;
    state = LostItemUiState(announcement: state.announcement);
  }
}

final lostItemControllerProvider =
    NotifierProvider<LostItemController, LostItemUiState>(LostItemController.new);
