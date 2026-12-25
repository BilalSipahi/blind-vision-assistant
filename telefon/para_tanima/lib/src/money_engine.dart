import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:dartcv4/dartcv.dart' as cv;

import 'banknote_sift.dart';
import 'money_models.dart';
import 'native_views.dart';
import 'tflite_runner.dart';

/// Modellerin ham içeriği (asset dosyaları).
class MoneyAssets {
  const MoneyAssets({
    required this.coinDetector,
    required this.coinClassifier,
    required this.noteDetector,
    required this.noteClassifier,
    required this.noteBank,
  });

  static const List<String> files = <String>[
    'para_bulucu.tflite',
    'para_sinif.tflite',
    'tr_banknotes_yolov8.tflite',
    'tr_banknotes_cls_yolo11.tflite',
    'banknot_desen.bin',
  ];

  factory MoneyAssets.fromList(List<Uint8List> b) => MoneyAssets(
        coinDetector: b[0],
        coinClassifier: b[1],
        noteDetector: b[2],
        noteClassifier: b[3],
        noteBank: b[4],
      );

  final Uint8List coinDetector, coinClassifier, noteDetector, noteClassifier, noteBank;
}

class _Note {
  _Note(this.code, this.box, this.conf, {this.quad, this.modelOnly = false});
  String code;
  final Det box;
  final double conf;
  final List<double>? quad;
  final bool modelOnly;

  /// Köşeleri [q] olan banknot bununla aynı kâğıt mı? (iki ayrı kutu aynı parayı doğrulayabilir)
  bool sameSheet(List<double> q, String c) {
    final o = quad;
    if (o == null) return false;
    double len(int i, int j) => math.sqrt(math.pow(o[2 * i] - o[2 * j], 2) + math.pow(o[2 * i + 1] - o[2 * j + 1], 2));
    var shift = 0.0;
    for (var i = 0; i < 4; i++) {
      shift += math.sqrt(math.pow(q[2 * i] - o[2 * i], 2) + math.pow(q[2 * i + 1] - o[2 * i + 1], 2)) / 4;
    }
    return shift / math.max(1.0, 0.5 * (len(1, 0) + len(2, 3))) < (c == code ? 0.35 : 0.20);
  }
}

/// Bütün hesap burada yapılır; ana iş parçacığını kilitlememesi için [MoneyReader] bunu ayrı isolate'te çalıştırır.
class MoneyEngine {
  MoneyEngine(MoneyAssets a, {int threads = 4})
      : _coinDet = TfliteModel(a.coinDetector, threads),
        _coinCls = TfliteModel(a.coinClassifier, threads),
        _noteDet = TfliteModel(a.noteDetector, threads),
        _noteCls = TfliteModel(a.noteClassifier, threads),
        _sift = BanknoteSift(a.noteBank);

  static const List<String> _coinCodes = <String>['5kr', '10kr', '25kr', '50kr', '1TL', '5TL'];
  static const List<String> _noteDetCodes = <String>['100TL', '10TL', '200TL', '20TL', '50TL', '5TL'];
  static const List<String> _noteClsCodes = <String>['10TL', '100TL', '20TL', '200TL', '5TL', '50TL'];

  /// 5 TL yanlış okunursa toplam çok şişer; model bu kadar emin değilse ikinci tahmine bakılır.
  static const double minFiveLiraProb = 0.50;

  /// Gerçek 5 TL'de kararsızlık yalnız 1 TL ile olur, ikisinin toplamı yüksektir. Toplam düşükse nesne para
  /// değildir (ölçümde hep benek veya çizim çıktı) ve sayılmaz.
  static const double bimetalProb = 0.88;

  /// Para bulucu 5 TL'yi hiç görmeden eğitildi, puanı çoğu zaman 0.50'nin altında kalır. Karede net para
  /// yoksa zayıf adaylar da okunur, ama yalnız sınıflandırıcı bu kadar emin 5 TL derse sayılır.
  static const double weakCoinConf = 0.30, weakFiveLiraProb = 0.90;

  final TfliteModel _coinDet, _coinCls, _noteDet, _noteCls;
  final BanknoteSift _sift;

  void close() {
    for (final m in <TfliteModel>[_coinDet, _coinCls, _noteDet, _noteCls]) {
      m.close();
    }
  }

  /// Android kamera karesi (NV21).
  MoneyResult readNv21(Uint8List nv21, int width, int height, int rotation) {
    final yuv = cv.Mat.zeros(height * 3 ~/ 2, width, cv.MatType.CV_8UC1);
    yuv.data.setAll(0, Uint8List.sublistView(nv21, 0, math.min(nv21.length, width * height * 3 ~/ 2)));
    var bgr = cv.cvtColor(yuv, cv.COLOR_YUV2BGR_NV21);
    yuv.dispose();
    final code = switch (rotation % 360) {
      90 => cv.ROTATE_90_CLOCKWISE,
      180 => cv.ROTATE_180,
      270 => cv.ROTATE_90_COUNTERCLOCKWISE,
      _ => null,
    };
    if (code != null) {
      final r = cv.rotate(bgr, code);
      bgr.dispose();
      bgr = r;
    }
    try {
      return readBgr(bgr);
    } finally {
      bgr.dispose();
    }
  }

  MoneyResult readBgr(cv.Mat f) {
    final all = Stopwatch()..start(), sw = Stopwatch()..start();
    final st = <String, int>{};
    void mark(String k) {
      st[k] = sw.elapsedMilliseconds;
      sw.reset();
    }

    final (bright, sharp) = _quality(f);
    final coins = _findCoins(f);
    mark('para_bul');
    final notes = _findNotes(f, coins, st, sw);
    final kept = <Det>[];
    for (final c in coins) {
      final w = math.max(1.0, c.w), h = math.max(1.0, c.h);
      if (math.max(w, h) / math.min(w, h) > 2.6) continue;
      if (c.conf < 0.6 && notes.any((n) => c.inside(n.box) > 0.8)) continue;
      if (kept.any((k) => c.iou(k) > 0.6)) continue;
      kept.add(c);
    }
    sw.reset();
    final weak = !coins.any((c) => c.conf >= 0.5);
    final sizes = _relativeSizes(kept);
    final read = <MoneyItem?>[for (var i = 0; i < kept.length; i++) _coin(f, kept[i], sizes[i])];
    final items = <MoneyItem>[
      for (final n in notes) _item(n.code, false, n.box, n.conf, f),
      for (final c in read)
        if (c != null && (!weak || (c.code == '5TL' && c.confidence >= weakFiveLiraProb))) c,
    ]..sort((a, b) => b.kurus.compareTo(a.kurus));
    mark('para_oku');
    final rest = BanknoteSift.checkRest(
        f,
        <List<double>>[for (final n in notes) n.quad ?? <double>[n.box.x1, n.box.y1, n.box.x2, n.box.y1, n.box.x2, n.box.y2, n.box.x1, n.box.y2]],
        <List<double>>[for (final c in coins) <double>[c.x1, c.y1, c.x2, c.y2]]);
    final sure = <Det>[for (final (i, c) in kept.indexed) if (c.conf >= 0.5 && read[i] != null) c];
    final piled = <int>[for (var i = 0; i < sure.length; i++) i].any((i) => sure.skip(i + 1).any((o) => _onTop(sure[i], o)));
    mark('denetim');
    return MoneyResult(
        stacked: rest.stacked || piled,
        unexplained: rest.unexplained,
        items: items, brightness: bright, sharpness: sharp, elapsed: all.elapsed, stages: <String, int>{...st, ..._sift.stages});
  }

  /// İki madeni para üst üste mi? Yan yana değen paraların merkez uzaklığı ortalama çapları kadardır.
  static bool _onTop(Det a, Det b) {
    final dx = (a.x1 + a.x2 - b.x1 - b.x2) / (a.w + b.w), dy = (a.y1 + a.y2 - b.y1 - b.y2) / (a.h + b.h);
    return dx * dx + dy * dy < 0.75 * 0.75;
  }

  static MoneyItem _item(String code, bool coin, Det b, double conf, cv.Mat f) => MoneyItem(
        code: code,
        isCoin: coin,
        box: Rect.fromLTRB(b.x1 / f.cols, b.y1 / f.rows, b.x2 / f.cols, b.y2 / f.rows),
        confidence: conf,
      );

  static (double, double) _quality(cv.Mat f) {
    final s = cv.resize(f, (160, (160 * f.rows / f.cols).round()), interpolation: cv.INTER_AREA);
    final g = cv.cvtColor(s, cv.COLOR_BGR2GRAY);
    final d = g.data, w = g.cols, h = g.rows;
    var sum = 0.0, e = 0.0;
    for (var y = 0; y < h - 1; y++) {
      for (var x = 0; x < w - 1; x++) {
        final i = y * w + x;
        sum += d[i];
        e += (d[i] - d[i + 1]).abs() + (d[i] - d[i + w]).abs();
      }
    }
    s.dispose();
    g.dispose();
    final n = (w - 1) * (h - 1);
    return (sum / n, e / n);
  }

  // ---- madeni para ----

  List<Det> _findCoins(cv.Mat f) {
    final tw = _coinDet.width, th = _coinDet.height;
    final r = math.min(tw / f.cols, th / f.rows);
    final nw = (f.cols * r).round(), nh = (f.rows * r).round();
    final dw = (tw - nw) / 2, dh = (th - nh) / 2;
    final s = cv.resize(f, (nw, nh), interpolation: cv.INTER_LINEAR);
    final p = cv.copyMakeBorder(s, (dh - 0.1).round(), (dh + 0.1).round(), (dw - 0.1).round(), (dw + 0.1).round(),
        cv.BORDER_CONSTANT,
        value: cv.Scalar(114, 114, 114));
    final o = _coinDet.run(p);
    s.dispose();
    p.dispose();
    final d = decodeYolo(o, _coinDet.outShape, tw, th, 0.20, 0.60, f.cols, f.rows, (x, y) => ((x - dw) / r, (y - dh) / r));
    // Net tanınan tek para bile yoksa zayıf adaylar büyük olasılıkla başka yuvarlak nesnelerdir
    return d.any((c) => c.conf >= 0.5) ? d : <Det>[for (final c in d) if (c.conf >= weakCoinConf) c];
  }

  /// Her paranın karedeki ortanca ve en büyük paraya göre log boyutu; tek para varsa (0, 0).
  static List<List<double>> _relativeSizes(List<Det> coins) {
    if (coins.isEmpty) return const <List<double>>[];
    final s = <double>[for (final c in coins) math.log(math.max(1.0, math.max(c.w, c.h)))];
    final mid = _median(List<double>.of(s)), top = s.reduce(math.max);
    return <List<double>>[
      for (final v in s) <double>[3 * (v - mid), 3 * (v - top)]
    ];
  }

  MoneyItem? _coin(cv.Mat f, Det c, List<double> size2) {
    final size = _coinCls.width;
    final w = math.max(4.0, c.w * 1.08), h = math.max(4.0, c.h * 1.08);
    final cx = (c.x1 + c.x2) / 2, cy = (c.y1 + c.y2) / 2;
    var src = f;
    var k = 1.0, x0 = 0, y0 = 0;
    if (math.max(w, h) > 2 * size) {
      x0 = math.max(0, (cx - w).toInt());
      y0 = math.max(0, (cy - h).toInt());
      k = size * 1.5 / math.max(w, h);
      final roi = f.region(cv.Rect(x0, y0, math.min(f.cols, (cx + w).toInt() + 1) - x0, math.min(f.rows, (cy + h).toInt() + 1) - y0));
      src = cv.resize(roi, ((roi.cols * k).round(), (roi.rows * k).round()), interpolation: cv.INTER_AREA);
      roi.dispose();
    }
    final m = cv.Mat.zeros(2, 3, cv.MatType.CV_64FC1);
    doublesOf(m).setAll(0, <double>[
      size / (w * k), 0, size / 2 - (cx - x0) * size / w, //
      0, size / (h * k), size / 2 - (cy - y0) * size / h,
    ]);
    final p = cv.warpAffine(src, m, (size, size), flags: cv.INTER_LINEAR, borderMode: cv.BORDER_REPLICATE);
    // Paranın yönü belli olmadığı için düz ve baş aşağı okunup ortalaması alınır
    final e = List<double>.filled(_coinCodes.length, 0);
    for (final turned in <bool>[false, true]) {
      final o = _coinCls.run(p, extra: size2, turned: turned);
      final top = o.reduce(math.max);
      final t = o.fold<double>(0, (s, v) => s + math.exp(v - top));
      for (var i = 0; i < e.length; i++) {
        e[i] += 0.5 * math.exp(o[i] - top) / t;
      }
    }
    m.dispose();
    p.dispose();
    if (!identical(src, f)) src.dispose();
    var b = 0;
    for (var i = 1; i < e.length; i++) {
      if (e[i] > e[b]) b = i;
    }
    if (_coinCodes[b] == '5TL' && e[b] < minFiveLiraProb) {
      b = 0;
      for (var i = 1; i < 5; i++) {
        if (e[i] > e[b]) b = i;
      }
    }
    if (_coinCodes[b] == '5TL' && e[4] + e[5] < bimetalProb) return null;
    return _item(_coinCodes[b], true, c, math.max(c.conf, e[b]), f);
  }

  // ---- banknot ----

  List<_Note> _findNotes(cv.Mat f, List<Det> coins, Map<String, int> st, Stopwatch sw) {
    final W = f.cols, H = f.rows;
    final notes = <_Note>[];
    final hits = _sift.findAll(f);
    for (final h in hits) {
      notes.add(_Note(
          h.code,
          _bounds(h.quad, W, H),
          math.min(0.99, 0.8 + 0.004 * h.matches),
          quad: h.quad));
    }
    if (notes.length == 1) {
      // Ortak Atatürk portresi yüzünden 200 TL'nin 100 TL okunmasını önleyen ikinci görüş
      final n = notes[0];
      final crop = _region(f, n.box.x1, n.box.y1, n.box.x2 + 1, n.box.y2 + 1);
      final m = _sift.verifyCrop(crop);
      crop.dispose();
      if (m != null && m.code != n.code && m.strong) n.code = m.code;
      if (n.code == '100TL' && _redMinusGreen(f, n.box) > 7) notes.clear();
    }
    for (final h in _sift.findMissed(f, <String>[for (final n in notes) n.code], <List<double>>[for (final n in notes) n.quad!],
        <List<double>>[for (final c in coins) <double>[c.x1, c.y1, c.x2, c.y2]])) {
      notes.add(_Note(h.code, _bounds(h.quad, W, H), math.min(0.99, 0.8 + 0.004 * h.matches), quad: h.quad));
    }
    st['desen'] = sw.elapsedMilliseconds;
    sw.reset();
    final byPattern = List<_Note>.of(notes);
    bool explained(Det b, String code) => byPattern.any((n) =>
        b.iou(n.box) > 0.30 ||
        b.inside(n.box) > 0.50 ||
        n.box.inside(b) > 0.60 ||
        (code == n.code && b.inside(n.box) > 0.12));

    final s = cv.resize(f, (_noteDet.width, _noteDet.height), interpolation: cv.INTER_LINEAR);
    final o = _noteDet.run(s);
    s.dispose();
    final sx = W / _noteDet.width, sy = H / _noteDet.height;
    final cands = decodeYolo(o, _noteDet.outShape, _noteDet.width, _noteDet.height, 0.10, 0.45, W, H, (x, y) => (x * sx, y * sy));
    st['banknot_bul'] = sw.elapsedMilliseconds;
    sw.reset();
    final seen = <Det>[];
    for (final b in cands) {
      final code = _noteDetCodes[b.cls];
      if (seen.any((p) => b.iou(p) > 0.45 || b.inside(p) > 0.72 || p.inside(b) > 0.78) || explained(b, code)) continue;
      seen.add(b);
      if (math.min(b.w, b.h) < 28) continue;
      final tight = _region(f, b.x1, b.y1, b.x2, b.y2);
      final (sat, tex) = _satAndTexture(tight);
      tight.dispose();
      if (tex < 4 && b.conf < 0.75) continue;
      final near = _context(f, b, 1.14, false);
      final m = _sift.verifyCrop(near);
      near.dispose();
      final ox = math.max(0.0, ((b.x1 + b.x2) / 2 - math.max(1.0, b.w) * 0.57).roundToDouble());
      final oy = math.max(0.0, ((b.y1 + b.y2) / 2 - math.max(1.0, b.h) * 0.57).roundToDouble());
      if (m != null && (m.strong || (m.code == code && m.weighted >= 5.5 && m.raw >= 8 && m.ratio >= 1.15))) {
        final q = <double>[for (var i = 0; i < 8; i++) m.quad[i] + (i.isEven ? ox : oy)];
        if (notes.any((n) => n.sameSheet(q, m.code))) continue;
        final area = _bounds(q, W, H);
        notes
          ..removeWhere((n) => n.modelOnly && n.box.inside(area) > 0.5)
          ..add(_Note(m.code, b, m.confidence, quad: q));
        continue;
      }
      // Desenle doğrulanamadıysa yalnız iki model de çok eminse kabul edilir (mavi örtü 100 TL sanılmasın)
      if (b.w * b.h > 0.92 * W * H || sat < 20 || b.conf < 0.42) continue;
      if (coins.any((c) => c.conf >= 0.5 && c.inside(b) > 0.6)) continue; // boş masa + para, 20 TL sanılmıştı
      final sq = _context(f, b, 1.28, true);
      final z = cv.resize(sq, (_noteCls.width, _noteCls.height), interpolation: cv.INTER_LINEAR);
      final p = _noteCls.run(z);
      sq.dispose();
      z.dispose();
      var i1 = 0;
      for (var i = 1; i < p.length; i++) {
        if (p[i] > p[i1]) i1 = i;
      }
      final code2 = _noteClsCodes[i1];
      if (p[i1] < 0.97 || (code2 != code && b.conf >= 0.68)) continue;
      if (notes.any((n) => n.quad != null && b.inside(_bounds(n.quad!, W, H)) > 0.5)) continue;
      notes.add(_Note(code2, b, p[i1], modelOnly: true));
    }
    st['banknot_dogrula'] = sw.elapsedMilliseconds;
    return notes;
  }

  static Det _bounds(List<double> q, int w, int h) {
    final xs = <double>[for (var i = 0; i < 8; i += 2) q[i].clamp(0.0, w - 1.0)];
    final ys = <double>[for (var i = 1; i < 8; i += 2) q[i].clamp(0.0, h - 1.0)];
    return Det(xs.reduce(math.min), ys.reduce(math.min), xs.reduce(math.max), ys.reduce(math.max), 1, 0);
  }

  static cv.Mat _region(cv.Mat f, double x1, double y1, double x2, double y2) {
    final a = math.max(0, x1.toInt()), b = math.max(0, y1.toInt());
    final c = math.min(f.cols, x2.toInt()), d = math.min(f.rows, y2.toInt());
    return f.region(cv.Rect(a, b, math.max(1, c - a), math.max(1, d - b)));
  }

  static cv.Mat _context(cv.Mat f, Det b, double scale, bool square) {
    final w = math.max(1.0, b.w), h = math.max(1.0, b.h);
    final hw = (square ? math.max(w, h) : w) * scale / 2, hh = (square ? math.max(w, h) : h) * scale / 2;
    final cx = (b.x1 + b.x2) / 2, cy = (b.y1 + b.y2) / 2;
    return _region(f, (cx - hw).roundToDouble(), (cy - hh).roundToDouble(), (cx + hw).roundToDouble(), (cy + hh).roundToDouble());
  }

  static double _median(List<double> v) {
    v.sort();
    final n = v.length;
    return n.isOdd ? v[n ~/ 2] : (v[n ~/ 2 - 1] + v[n ~/ 2]) / 2;
  }

  /// İç bölgede parlaklıktan bağımsız kırmızı-yeşil farkı (yüzde, ortanca).
  static double _redMinusGreen(cv.Mat f, Det b) {
    final x1 = b.x1.toInt(), y1 = b.y1.toInt(), x2 = b.x2.toInt(), y2 = b.y2.toInt();
    final dx = (x2 - x1) ~/ 6, dy = (y2 - y1) ~/ 6;
    if (x2 - x1 - 2 * dx < 1 || y2 - y1 - 2 * dy < 1) return 0;
    final d = f.data, w = f.cols, v = <double>[];
    final step = math.max(1, math.sqrt((x2 - x1) * (y2 - y1) / 20000).floor());
    for (var y = y1 + dy; y < y2 - dy; y += step) {
      for (var x = x1 + dx; x < x2 - dx; x += step) {
        final i = 3 * (y * w + x);
        v.add((d[i + 2] - d[i + 1]) / (d[i] + d[i + 1] + d[i + 2] + 1));
      }
    }
    return v.isEmpty ? 0 : 100 * _median(v);
  }

  /// En canlı %40 pikselin ortalama doygunluğu ve baskı dokusunun kenar yoğunluğu.
  static (double, double) _satAndTexture(cv.Mat crop) {
    final h = crop.rows, w = crop.cols;
    final my = math.max(2, (h * 0.08).toInt()), mx = math.max(2, (w * 0.08).toInt());
    final inner = crop.region(cv.Rect(mx, my, math.max(4, w - 2 * mx), math.max(4, h - 2 * my)));
    final s = cv.resize(inner, (128, 96), interpolation: cv.INTER_AREA);
    final gm = cv.cvtColor(s, cv.COLOR_BGR2GRAY);
    final d = s.data, g = gm.data;
    int at(int x, int y) => g[(y < 0 ? 1 : (y > 95 ? 94 : y)) * 128 + (x < 0 ? 1 : (x > 127 ? 126 : x))];
    var tex = 0.0;
    final sat = <double>[];
    for (var y = 0; y < 96; y++) {
      for (var x = 0; x < 128; x++) {
        final a = at(x - 1, y - 1), b = at(x, y - 1), c = at(x + 1, y - 1), e = at(x - 1, y), i = at(x + 1, y);
        final p = at(x - 1, y + 1), q = at(x, y + 1), r = at(x + 1, y + 1);
        final gx = (c + 2 * i + r - a - 2 * e - p) / 4, gy = (p + 2 * q + r - a - 2 * b - c) / 4;
        tex += math.sqrt(gx * gx + gy * gy);
        final o = 3 * (y * 128 + x);
        final hi = math.max(d[o], math.max(d[o + 1], d[o + 2])), lo = math.min(d[o], math.min(d[o + 1], d[o + 2]));
        if (hi >= 35 && hi <= 248) sat.add(((hi - lo) * 255 / hi).roundToDouble());
      }
    }
    inner.dispose();
    s.dispose();
    gm.dispose();
    tex /= 96 * 128;
    if (sat.length < 30) return (0, tex);
    sat.sort();
    final pos = 0.6 * (sat.length - 1), i = pos.floor();
    final thr = math.max(1.0, sat[i] + (pos - i) * (sat[math.min(i + 1, sat.length - 1)] - sat[i]));
    var sum = 0.0, n = 0;
    for (final v in sat) {
      if (v >= thr) {
        sum += v;
        n++;
      }
    }
    return (n == 0 ? 0 : sum / n, tex);
  }
}
