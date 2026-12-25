import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dartcv4/dartcv.dart' as cv;

import 'native_views.dart';

/// TCMB E9 banknot yüzünün desen noktaları.
class NoteTemplate {
  NoteTemplate(this.code, this.name, this.w, this.h, this.pts, this.weights, this.unique, this.desc)
      : n = weights.length,
        descMat = cv.Mat.zeros(weights.length, 128, cv.MatType.CV_32FC1) {
    floatsOf(descMat).setAll(0, desc);
  }

  final String code;
  final int name;

  /// Desen dosyasında her kupürün önce ön, sonra arka yüzü yer alır.
  bool get front => name.isEven;
  final double w, h;
  final int n;
  final Float32List pts, weights, desc;
  final Uint8List unique;
  final cv.Mat descMat;
}

/// Karede bulunan bir banknot: köşeler (x0,y0,…,x3,y3) çalışılan görüntünün pikselleridir.
class NoteHit {
  NoteHit(this.code, this.support, this.matches, this.quad);
  final String code;
  final double support;
  final int matches;
  final List<double> quad;
}

/// 5-10, 20-50 ve 100-200 TL'nin ön yüzündeki portreler neredeyse aynı kalıptandır; para katlanınca desen ikisini
/// karıştırabilir. Portrenin mürekkep rengi ayırır: küçük kupür, büyük kupür, R-G, B-G ve sabit katsayılar.
const List<(String, String, double, double, double)> _twinInk = <(String, String, double, double, double)>[
  ('5TL', '10TL', -11.631, 4.027, -3.599),
  ('20TL', '50TL', -10.736, -3.772, -1.204),
  ('100TL', '200TL', -7.891, -3.535, -1.753),
];

/// Ön yüzü bulunan banknotun kupürünü portre rengiyle denetler. Dönüş: (kupür, renk kesin mi).
(String, bool) twinByInk(cv.Mat img, String code, List<double> q) {
  final twin = _twinInk.where((t) => t.$1 == code || t.$2 == code).firstOrNull;
  if (twin == null) return (code, false);
  // Birim kareden banknot köşelerine izdüşüm
  final dx1 = q[2] - q[4], dx2 = q[6] - q[4], sx = q[0] - q[2] + q[4] - q[6];
  final dy1 = q[3] - q[5], dy2 = q[7] - q[5], sy = q[1] - q[3] + q[5] - q[7];
  final den = dx1 * dy2 - dx2 * dy1;
  if (den.abs() < 1e-9) return (code, false);
  final g = (sx * dy2 - dx2 * sy) / den, h = (dx1 * sy - sx * dy1) / den;
  final a = q[2] - q[0] + g * q[2], b = q[6] - q[0] + h * q[6];
  final d = q[3] - q[1] + g * q[3], e = q[7] - q[1] + h * q[7];
  final src = img.isContinuous ? img : img.clone();
  final p = src.data, w = src.cols, hh = src.rows;
  final lg = <(double, double, double, double)>[];
  // Portrenin banknot üzerindeki yeri (x: %55-90, y: %15-95), 84x90 noktada örneklenir
  for (var j = 0; j < 90; j++) {
    final v = 0.15 + 0.80 * j / 90;
    for (var i = 0; i < 84; i++) {
      final u = 0.55 + 0.35 * i / 84, z = g * u + h * v + 1;
      final x = (a * u + b * v + q[0]) / z, y = (d * u + e * v + q[1]) / z;
      if (!(x >= 0 && y >= 0 && x < w - 1 && y < hh - 1)) continue;
      final x0 = x.floor(), y0 = y.floor(), fx = x - x0, fy = y - y0, o = 3 * (y0 * w + x0), r = 3 * w;
      double at(int c) =>
          (p[o + c] * (1 - fx) + p[o + c + 3] * fx) * (1 - fy) + (p[o + c + r] * (1 - fx) + p[o + c + r + 3] * fx) * fy;
      final bb = at(0), gg = at(1), rr = at(2), top = math.max(bb, math.max(gg, rr));
      if (top <= 25 || top >= 250) continue;
      final lb = math.log(bb + 1), lgr = math.log(gg + 1), lr = math.log(rr + 1);
      lg.add(((lb + lgr + lr) / 3, lb, lgr, lr));
    }
  }
  if (!identical(src, img)) src.dispose();
  if (lg.length < 3000) return (code, false);
  lg.sort((m, n) => m.$1.compareTo(n.$1));
  // Koyu mürekkep ile açık kâğıt arasındaki log fark ışığın renginden etkilenmez
  final lo = (0.15 * (lg.length - 1)).toInt(), hi = (0.80 * (lg.length - 1)).toInt();
  var db = 0.0, dg = 0.0, dr = 0.0;
  for (var i = hi; i < lg.length; i++) {
    db += lg[i].$2 / (lg.length - hi);
    dg += lg[i].$3 / (lg.length - hi);
    dr += lg[i].$4 / (lg.length - hi);
  }
  for (var i = 0; i <= lo; i++) {
    db -= lg[i].$2 / (lo + 1);
    dg -= lg[i].$3 / (lo + 1);
    dr -= lg[i].$4 / (lo + 1);
  }
  final m = (db + dg + dr) / 3 + 1e-3;
  final score = twin.$3 * (dr - dg) / m + twin.$4 * (db - dg) / m + twin.$5;
  if (score.abs() < 0.5) return (code, false);
  return (score > 0 ? twin.$2 : twin.$1, true);
}

/// Ön yüzü bulunan banknotu ikizinden ayırır. [gap] desenin ikizden ne kadar ayrıldığı, [portrait] eşleşmelerin
/// portrede kalan oranıdır. Dönüş: (kupür, ikizi kesin elendi mi). Yalnız portre görünüyor ve rengi de
/// belirsizse kupür bilinemez: null.
(String?, bool) settleTwin(cv.Mat img, String code, List<double> quad, double gap, double portrait) {
  if (gap >= 2.6) return (code, true); // renge bakılmaz: portrenin üstünü başka banknot örtmüş olabilir
  if (portrait < 0.65) return (code, false);
  final (c, sure) = twinByInk(img, code, quad);
  return sure ? (c, true) : (null, false);
}

/// Kırpılmış tek banknotun doğrulama sonucu. [quad] kırpıntı pikselleridir.
class NoteMatch {
  NoteMatch(this.code, this.weighted, this.raw, this.ratio, this.quad);
  final List<double> quad;
  final String code;
  final double weighted, ratio;
  final int raw;

  double get confidence => (0.62 + 0.012 * weighted + 0.06 * math.min(ratio - 1.0, 2.5)).clamp(0.60, 0.99);
  bool get strong => weighted >= 9.5 && raw >= 10 && ratio >= 1.32;
}

typedef _Part = ({List<int> cells, int x, int y, int w, int h});

class _Fit {
  _Fit(this.support, this.matches, this.quad, this.used, this.seen);
  final double support;
  final int matches;
  final List<double> quad;
  final List<int> used;
  final List<double> seen;
}

class _Pool {
  _Pool(this.tpl, this.q, this.t);
  final NoteTemplate tpl;
  final Int32List q, t;
}

/// Banknotları gravür deseninden tanır. Üst üste duranlar da açıkta kalan kısımlarından bulunur.
class BanknoteSift {
  BanknoteSift(Uint8List bank, {this.maxFeatures = 4000})
      : _all = cv.SIFT.create(nfeatures: maxFeatures, contrastThreshold: 0.02),
        _crop = cv.SIFT.create(nfeatures: 900, contrastThreshold: 0.03),
        _clahe = cv.CLAHE.create(2.2, (8, 8)) {
    _load(bank);
  }

  static const double _ratio = 0.87, _guidedSim = 0.91;
  static const int _minRaw = 6, _minGuided = 12, _minUnique = 13;

  final int maxFeatures;
  final cv.SIFT _all, _crop;
  final cv.CLAHE _clahe;
  final List<NoteTemplate> templates = <NoteTemplate>[];
  final Map<String, int> stages = <String, int>{};

  void _load(Uint8List bank) {
    final d = ByteData.sublistView(bank);
    var o = 0;
    int i32() {
      final v = d.getInt32(o, Endian.little);
      o += 4;
      return v;
    }

    final count = i32();
    for (var k = 0; k < count; k++) {
      final value = i32(), w = i32(), h = i32(), n = i32();
      final pts = Float32List(n * 2), we = Float32List(n), un = Uint8List(n), desc = Float32List(n * 128);
      for (var i = 0; i < n * 2; i++, o += 4) {
        pts[i] = d.getFloat32(o, Endian.little);
      }
      for (var i = 0; i < n; i++, o += 4) {
        we[i] = d.getFloat32(o, Endian.little);
      }
      for (var i = 0; i < n; i++, o++) {
        un[i] = d.getUint8(o);
      }
      for (var i = 0; i < n; i++) {
        var s = 0.0;
        for (var j = 0; j < 128; j++, o += 2) {
          final v = d.getUint16(o, Endian.little) / 65535.0;
          desc[i * 128 + j] = v;
          s += v * v;
        }
        s = 1 / (math.sqrt(s) + 1e-7);
        for (var j = 0; j < 128; j++) {
          desc[i * 128 + j] *= s;
        }
      }
      templates.add(NoteTemplate('${value}TL', k, w.toDouble(), h.toDouble(), pts, we, un, desc));
    }
  }

  /// Anahtar noktalar ve RootSIFT tanımlayıcıları.
  (Float32List, cv.Mat)? _features(cv.SIFT sift, cv.Mat bgr) {
    final gray = cv.cvtColor(bgr, cv.COLOR_BGR2GRAY);
    final eq = _clahe.apply(gray);
    final none = cv.Mat.empty();
    final (kps, desc) = sift.detectAndCompute(eq, none);
    gray.dispose();
    eq.dispose();
    none.dispose();
    final n = desc.rows;
    if (n < 10) {
      kps.dispose();
      desc.dispose();
      return null;
    }
    final pts = keyPointsXY(kps, n);
    kps.dispose();
    final v = floatsOf(desc);
    for (var i = 0; i < n; i++) {
      final a = i * 128;
      var s = 0.0;
      for (var j = 0; j < 128; j++) {
        s += v[a + j];
      }
      s = 1 / (s + 1e-7);
      var e = 0.0;
      for (var j = 0; j < 128; j++) {
        final x = v[a + j] * s;
        e += x;
        v[a + j] = math.sqrt(x);
      }
      e = 1 / (math.sqrt(e) + 1e-7);
      for (var j = 0; j < 128; j++) {
        v[a + j] *= e;
      }
    }
    return (pts, desc);
  }

  /// Her sorgu noktasının şablondaki en yakın iki komşusuna göre oran testi.
  (Int32List, Int32List) _match(cv.Mat desc, NoteTemplate t, double ratio) {
    final (dist, idx) = cv.batchDistance(desc, t.descMat, cv.MatType.CV_32F, normType: cv.NORM_L2, K: 2);
    final d = floatsOf(dist), ix = intsOf(idx);
    final q = <int>[], m = <int>[];
    for (var i = 0; i < desc.rows; i++) {
      final a = d[2 * i], b = math.max(d[2 * i + 1], 1e-3);
      if (a < ratio * b && a < 0.85) {
        q.add(i);
        m.add(ix[2 * i]);
      }
    }
    dist.dispose();
    idx.dispose();
    return (Int32List.fromList(q), Int32List.fromList(m));
  }

  /// Homografi (satır öncelikli 9 sayı) ve iç nokta maskesi.
  (List<double>, List<bool>)? _homography(List<double> src, List<double> dst, int method, double thr, int iters) {
    final n = src.length ~/ 2;
    if (n < 4) return null;
    final a = pointsMat(src), b = pointsMat(dst), mask = cv.Mat.empty();
    try {
      final H = cv.findHomography(a, b, method: method, ransacReprojThreshold: thr, mask: mask, maxIters: iters);
      if (H.isEmpty || mask.isEmpty) {
        H.dispose();
        return null;
      }
      final h = List<double>.of(doublesOf(H));
      final m = <bool>[for (final x in mask.data) x != 0];
      H.dispose();
      return (h, m);
    } on Object {
      return null;
    } finally {
      a.dispose();
      b.dispose();
      mask.dispose();
    }
  }

  /// Desenin ikiz kupürden ne kadar ayrıldığı ve eşleşmelerin ([seen]: şablondaki x,y) portrede kalan oranı.
  (double, double) _twinEvidence(NoteTemplate t, List<double> seen, List<int> q, Float32List d) {
    final pair = _twinInk.where((x) => x.$1 == t.code || x.$2 == t.code).firstOrNull;
    if (pair == null || !t.front || q.isEmpty) return (99, 1);
    final other = pair.$1 == t.code ? pair.$2 : pair.$1;
    final twin = templates.where((x) => x.front && x.code == other).firstOrNull;
    if (twin == null) return (99, 1);
    double best(NoteTemplate m, int i) {
      var b = -1.0;
      for (var j = 0; j < m.n; j++) {
        final s = _dot(d, i * 128, m.desc, j * 128);
        if (s > b) b = s;
      }
      return b;
    }

    var gap = 0.0;
    for (final i in q) {
      gap += best(t, i) - best(twin, i);
    }
    var inside = 0;
    for (var i = 0; i < seen.length; i += 2) {
      final x = seen[i] / t.w, y = seen[i + 1] / t.h;
      if (x > 0.55 && x < 0.90 && y > 0.15 && y < 0.95) inside++;
    }
    return (gap, inside / (seen.length / 2));
  }

  /// Kırpılmış banknotu 12 yüzle karşılaştırır.
  NoteMatch? verifyCrop(cv.Mat crop) {
    if (math.min(crop.rows, crop.cols) < 28) return null;
    const side = 448;
    final s = side / math.max(crop.rows, crop.cols);
    final up = math.min(2.5, s);
    var img = crop;
    var scale = 1.0;
    if (up > 1.05) {
      img = cv.resize(crop, ((crop.cols * up).round(), (crop.rows * up).round()), interpolation: cv.INTER_CUBIC);
    } else if (s < 0.999) {
      scale = s;
      img = cv.resize(crop, (math.max(32, (crop.cols * s).round()), math.max(32, (crop.rows * s).round())),
          interpolation: cv.INTER_AREA);
    }
    try {
      return _verify(img, scale, up > 1.05 ? up : 1.0);
    } finally {
      if (!identical(img, crop)) img.dispose();
    }
  }

  NoteMatch? _verify(cv.Mat img, double scale, double up) {
    final f = _features(_crop, img);
    if (f == null) return null;
    final (pts, desc) = f;
    final cands = <(double, NoteTemplate, Int32List, Int32List)>[];
    for (final t in templates) {
      final (q, m) = _match(desc, t, 0.78);
      if (q.length < 6) continue;
      var w = 0.0;
      for (final i in m) {
        w += t.weights[i];
      }
      cands.add((w, t, q, m));
    }
    final d = Float32List.fromList(floatsOf(desc));
    desc.dispose();
    cands.sort((a, b) => b.$1.compareTo(a.$1));
    final best = <String, (double, int, List<double>, NoteTemplate, List<int>, List<double>)>{};
    for (final (_, t, q, m) in cands.take(4)) {
      final r = _homography(<double>[for (final i in m) ...<double>[t.pts[2 * i], t.pts[2 * i + 1]]],
          <double>[for (final i in q) ...<double>[pts[2 * i], pts[2 * i + 1]]], cv.RANSAC, 6, 600);
      if (r == null) continue;
      final (h, inl) = r;
      final det = h[0] * h[4] - h[1] * h[3];
      if (det <= 1e-4 || det > 250) continue;
      var raw = 0, w = 0.0;
      final inQ = <int>[], inT = <double>[];
      var x0 = 1e9, y0 = 1e9, x1 = -1e9, y1 = -1e9;
      for (var i = 0; i < inl.length; i++) {
        if (!inl[i]) continue;
        raw++;
        w += t.weights[m[i]];
        inQ.add(q[i]);
        inT
          ..add(t.pts[2 * m[i]])
          ..add(t.pts[2 * m[i] + 1]);
        final x = pts[2 * q[i]] / scale, y = pts[2 * q[i] + 1] / scale;
        x0 = math.min(x0, x);
        x1 = math.max(x1, x);
        y0 = math.min(y0, y);
        y1 = math.max(y1, y);
      }
      if (raw < 8 || x1 - x0 < 24 || y1 - y0 < 24) continue;
      final p = best[t.code];
      if (p == null || w > p.$1) best[t.code] = (w, raw, _quadOf(h, t), t, inQ, inT);
    }
    if (best.isEmpty) return null;
    final e = best.entries.toList()..sort((a, b) => b.value.$1.compareTo(a.value.$1));
    final top = e[0].value, quad = top.$3;
    var code = e[0].key, second = e.length > 1 ? e[1].value.$1 : 0.0;
    if (top.$4.front) {
      final (gap, portrait) = _twinEvidence(top.$4, top.$6, top.$5, d);
      final (c, sure) = settleTwin(img, code, quad, gap, portrait);
      if (c == null) {
        second = math.max(second, top.$1); // hangi ikiz olduğu bilinmiyor; kesin sayılmaz
      } else if (sure) {
        // İkizi elenen banknotun ikizi rakip sayılmaz
        final t = _twinInk.firstWhere((t) => t.$1 == c || t.$2 == c);
        second = e.where((x) => x.key != t.$1 && x.key != t.$2).firstOrNull?.value.$1 ?? 0.0;
        code = c;
      }
    }
    return NoteMatch(code, top.$1, top.$2, top.$1 / math.max(second, 0.5), <double>[for (final v in quad) v / (scale * up)]);
  }

  /// Masanın renginden ayrılan yerler: 160 piksellik maske, ölçeği ve masanın BGR rengi.
  static ({Uint8List mask, int w, int h, double k, List<int> table}) _offTable(cv.Mat frame) {
    final k = 160 / math.max(frame.rows, frame.cols);
    final mw = math.max(8, (frame.cols * k).round()), mh = math.max(8, (frame.rows * k).round()), n = mw * mh;
    final small = cv.resize(frame, (mw, mh), interpolation: cv.INTER_AREA);
    final labMat = cv.cvtColor(small, cv.COLOR_BGR2Lab);
    final lab = Uint8List.fromList(labMat.data), bgr = Uint8List.fromList(small.data);
    small.dispose();
    labMat.dispose();

    // Masa: karede en çok görülen renk (L 16'lık, a ve b 6'lık kutular)
    int bin(int i) => (lab[3 * i] ~/ 16) * 2500 + (lab[3 * i + 1] ~/ 6) * 50 + lab[3 * i + 2] ~/ 6;
    final hist = Int32List(16 * 2500);
    for (var i = 0; i < n; i++) {
      hist[bin(i)]++;
    }
    var top = 0;
    for (var i = 1; i < hist.length; i++) {
      if (hist[i] > hist[top]) top = i;
    }
    final table = <int>[for (var i = 0; i < n; i++) if (bin(i) == top) i];
    int middle(Uint8List v, int c) {
      final s = <int>[for (final i in table) v[3 * i + c]]..sort();
      return s[s.length ~/ 2];
    }

    final t = <int>[for (var c = 0; c < 3; c++) middle(lab, c)];
    final mask = Uint8List(n);
    for (var i = 0; i < n; i++) {
      final d = (lab[3 * i] - t[0]).abs() ~/ 2 + (lab[3 * i + 1] - t[1]).abs() + (lab[3 * i + 2] - t[2]).abs();
      if (d > 16) mask[i] = 1;
    }
    return (mask: mask, w: mw, h: mh, k: k, table: <int>[for (var c = 0; c < 3; c++) middle(bgr, c)]);
  }

  static void _eraseCoins(Uint8List mask, int w, int h, double k, List<List<double>> coins) {
    for (final c in coins) {
      for (var y = math.max(0, (c[1] * k).toInt() - 1); y <= math.min(h - 1, (c[3] * k).toInt() + 1); y++) {
        for (var x = math.max(0, (c[0] * k).toInt() - 1); x <= math.min(w - 1, (c[2] * k).toInt() + 1); x++) {
          mask[y * w + x] = 0;
        }
      }
    }
  }

  /// Bulunan banknotların dışında kalanı denetler. unexplained: banknota bitişik, tanınmamış bir parça var,
  /// altta sayılmayan para olabilir. stacked: bulunan banknotlar birbirinin üstünde.
  static ({bool unexplained, bool stacked}) checkRest(cv.Mat frame, List<List<double>> quads, List<List<double>> coins) {
    if (quads.isEmpty) return (unexplained: false, stacked: false);
    final off = _offTable(frame);
    final w = off.w, h = off.h, n = w * h;
    final known = Uint8List(n);
    var stacked = false;
    final parts = <Uint8List>[];
    for (final q in quads) {
      final p = Uint8List(n);
      var size = 0;
      _eachInside(<double>[for (final v in q) v * off.k], w, h, (i) {
        p[i] = known[i] = 1;
        size++;
      });
      for (final o in parts) {
        var both = 0, other = 0;
        for (var i = 0; i < n; i++) {
          other += o[i];
          both += o[i] & p[i];
        }
        if (both > 0.06 * math.min(size, other)) stacked = true;
      }
      parts.add(p);
    }
    var mask = off.mask;
    _eraseCoins(mask, w, h, off.k, coins);
    for (var i = 0; i < n; i++) {
      if (known[i] == 1) mask[i] = 0;
    }
    mask = _open5(mask, w, h);
    bool near(int i) {
      final x = i % w, y = i ~/ w;
      for (var b = math.max(0, y - 3); b <= math.min(h - 1, y + 3); b++) {
        for (var a = math.max(0, x - 3); a <= math.min(w - 1, x + 3); a++) {
          if (known[b * w + a] == 1) return true;
        }
      }
      return false;
    }

    // Görüntünün kenarından giren parça banknotu tutan el veya koldur
    final rest = _parts(mask, w, h).any((p) =>
        p.cells.length >= 0.008 * n &&
        p.x > 1 && p.y > 1 && p.x + p.w < w - 1 && p.y + p.h < h - 1 &&
        p.cells.where(near).length >= 40);
    return (unexplained: rest, stacked: stacked);
  }

  /// [findAll]'ın atladığı küçük veya katlı banknotları arar: masanın renginden ayrılan ve henüz
  /// açıklanamayan bölgelere yakından bakar. [coins] x1,y1,x2,y2 kutularıdır.
  List<NoteHit> findMissed(cv.Mat frame, List<String> codes, List<List<double>> quads, List<List<double>> coins,
      {int maxLooks = 5}) {
    final fw = frame.cols, fh = frame.rows;
    final off = _offTable(frame);
    final k = off.k, mw = off.w, mh = off.h, fill = off.table;
    var mask = off.mask;
    final img = frame.clone(); // bulunan banknotlar kapatılır ki yeniden bulunmasın
    final px = img.data;
    void paint(List<double> q) => _eachInside(q, fw, fh, (i) {
          px[3 * i] = fill[0];
          px[3 * i + 1] = fill[1];
          px[3 * i + 2] = fill[2];
        });
    void erase(List<double> q) => _eachInside(<double>[for (final v in q) v * k], mw, mh, (i) => mask[i] = 0);

    try {
      for (final q in quads) {
        paint(q);
        erase(q);
      }
      _eraseCoins(mask, mw, mh, k, coins);
      mask = _open5(mask, mw, mh);

      NoteHit? look(double x, double y, double w, double h) {
        final x0 = math.max(0, (x - 0.06 * w).toInt()), y0 = math.max(0, (y - 0.06 * h).toInt());
        final x1 = math.min(fw, (x + 1.06 * w).toInt()), y1 = math.min(fh, (y + 1.06 * h).toInt());
        final roi = img.region(cv.Rect(x0, y0, x1 - x0, y1 - y0));
        final crop = roi.clone();
        roi.dispose();
        final m = verifyCrop(crop);
        crop.dispose();
        if (m == null || !m.strong) return null;
        return NoteHit(m.code, m.weighted, m.raw, <double>[for (var i = 0; i < 8; i++) m.quad[i] + (i.isEven ? x0 : y0)]);
      }

      final found = <NoteHit>[];
      final known = <(String, List<double>)>[for (var i = 0; i < codes.length; i++) (codes[i], quads[i])];
      var looks = 0;
      while (looks < maxLooks) {
        final part = _largestPart(mask, mw, mh);
        if (part == null) break;
        final x = part.x / k, y = part.y / k, w = part.w / k, h = part.h / k;
        // Yan yana duran banknotlar tek bölge olur ve birbirine rakip çıkar; yarımlara da bakılır
        final views = <(double, double, double, double)>[
          (x, y, w, h),
          if (w >= h) ...<(double, double, double, double)>[(x, y, 0.6 * w, h), (x + 0.4 * w, y, 0.6 * w, h)],
          if (w < h) ...<(double, double, double, double)>[(x, y, w, 0.6 * h), (x, y + 0.4 * h, w, 0.6 * h)],
        ];
        NoteHit? hit;
        for (final v in views) {
          if (hit != null || looks >= maxLooks) break;
          looks++;
          hit = look(v.$1, v.$2, v.$3, v.$4);
        }
        var shrunk = false;
        if (hit != null) {
          final q = hit.quad, before = mask.fold<int>(0, (s, v) => s + v);
          double len(int a, int b) =>
              math.sqrt(math.pow(q[2 * a] - q[2 * b], 2) + math.pow(q[2 * a + 1] - q[2 * b + 1], 2));
          final size = 0.5 * (len(1, 0) + len(2, 3));
          double mid(List<double> v, int c) => (v[c] + v[c + 2] + v[c + 4] + v[c + 6]) / 4;
          // Aynı kupür hemen yanındaysa katlı tek banknotun öbür katıdır
          final again = known.any((o) =>
              o.$1 == hit!.code &&
              math.sqrt(math.pow(mid(q, 0) - mid(o.$2, 0), 2) + math.pow(mid(q, 1) - mid(o.$2, 1), 2)) < 0.7 * size);
          if (!again) {
            found.add(hit);
            known.add((hit.code, q));
          }
          erase(q);
          paint(q);
          mask = _open5(mask, mw, mh);
          shrunk = mask.fold<int>(0, (s, v) => s + v) < before;
        }
        if (!shrunk) {
          for (final i in part.cells) {
            mask[i] = 0;
          }
        }
      }
      return found;
    } finally {
      img.dispose();
    }
  }

  /// Dörtgenin içindeki her pikselin sırasını verir (köşe yönü fark etmez).
  static void _eachInside(List<double> q, int w, int h, void Function(int) f) {
    final ys = <double>[q[1], q[3], q[5], q[7]];
    final y0 = math.max(0, ys.reduce(math.min).round()), y1 = math.min(h - 1, ys.reduce(math.max).round());
    for (var y = y0; y <= y1; y++) {
      var a = double.infinity, b = double.negativeInfinity;
      for (var e = 0; e < 4; e++) {
        final xa = q[2 * e], ya = q[2 * e + 1], xb = q[(2 * e + 2) % 8], yb = q[(2 * e + 3) % 8];
        if (y < math.min(ya, yb) - 0.5 || y > math.max(ya, yb) + 0.5) continue;
        final s = (yb - ya).abs() < 1e-6 ? 0.0 : ((y - ya) / (yb - ya)).clamp(0.0, 1.0);
        final x = xa + s * (xb - xa);
        a = math.min(a, (yb - ya).abs() < 1e-6 ? math.min(xa, xb) : x);
        b = math.max(b, (yb - ya).abs() < 1e-6 ? math.max(xa, xb) : x);
      }
      if (a > b) continue;
      for (var x = math.max(0, a.round()); x <= math.min(w - 1, b.round()); x++) {
        f(y * w + x);
      }
    }
  }

  /// 5x5 aşındırma ve genişletme: ince çizgi ve benekleri siler.
  static Uint8List _open5(Uint8List m, int w, int h) {
    Uint8List pass(Uint8List s, bool low, int step, int len, int other, int jump) {
      final o = Uint8List(s.length);
      for (var j = 0; j < other; j++) {
        for (var i = 0; i < len; i++) {
          var v = low ? 1 : 0;
          for (var d = math.max(0, i - 2); d <= math.min(len - 1, i + 2); d++) {
            final p = s[j * jump + d * step];
            if (low ? p < v : p > v) v = p;
          }
          o[j * jump + i * step] = v;
        }
      }
      return o;
    }

    var r = m;
    for (final low in <bool>[true, false]) {
      r = pass(pass(r, low, 1, w, h, w), low, w, h, w, 1);
    }
    return r;
  }

  /// En büyük aday bölge.
  static _Part? _largestPart(Uint8List m, int w, int h) {
    _Part? best;
    for (final p in _parts(m, w, h)) {
      final sides = <bool>[p.x <= 1, p.y <= 1, p.x + p.w >= w - 1, p.y + p.h >= h - 1].where((v) => v).length;
      // İki kenara birden dayanan bölge banknot değil, masanın dışında kalan zemindir
      if (p.cells.length < 0.008 * m.length || math.min(p.w, p.h) < 10 || sides >= 2) continue;
      if (best == null || p.cells.length > best.cells.length) best = p;
    }
    return best;
  }

  /// Maskenin bitişik bölgeleri.
  static List<_Part> _parts(Uint8List m, int w, int h) {
    final seen = Uint8List(m.length);
    final out = <_Part>[];
    for (var s = 0; s < m.length; s++) {
      if (m[s] == 0 || seen[s] == 1) continue;
      final cells = <int>[s];
      seen[s] = 1;
      var x0 = w, y0 = h, x1 = 0, y1 = 0;
      void go(int p) {
        if (m[p] == 1 && seen[p] == 0) {
          seen[p] = 1;
          cells.add(p);
        }
      }

      for (var i = 0; i < cells.length; i++) {
        final c = cells[i], x = c % w, y = c ~/ w;
        x0 = math.min(x0, x);
        x1 = math.max(x1, x);
        y0 = math.min(y0, y);
        y1 = math.max(y1, y);
        if (x > 0) go(c - 1);
        if (x < w - 1) go(c + 1);
        if (y > 0) go(c - w);
        if (y < h - 1) go(c + w);
      }
      out.add((cells: cells, x: x0, y: y0, w: x1 - x0 + 1, h: y1 - y0 + 1));
    }
    return out;
  }

  /// Karedeki bütün banknotlar. Bulunan banknotun yalnız kendi noktaları havuzdan çıkar; böylece altındaki de bulunur.
  List<NoteHit> findAll(cv.Mat frame, {int maxSide = 960, int maxNotes = 12}) {
    final sw = Stopwatch()..start();
    final k = math.min(2.5, maxSide / math.max(frame.rows, frame.cols));
    final small = (k - 1).abs() < 1e-6
        ? frame
        : cv.resize(frame, ((frame.cols * k).round(), (frame.rows * k).round()),
            interpolation: k < 1 ? cv.INTER_AREA : cv.INTER_CUBIC);
    try {
      return _findAll(small, k, maxNotes, sw);
    } finally {
      if (!identical(small, frame)) small.dispose();
    }
  }

  List<NoteHit> _findAll(cv.Mat small, double k, int maxNotes, Stopwatch sw) {
    final fw = small.cols, fh = small.rows;
    final f = _features(_all, small);
    stages['sift'] = sw.elapsedMilliseconds;
    if (f == null) return <NoteHit>[];
    final (pts, desc) = f;
    sw.reset();
    final pool = <_Pool>[];
    for (final t in templates) {
      final (q, m) = _match(desc, t, _ratio);
      pool.add(_Pool(t, q, m));
    }
    stages['esle'] = sw.elapsedMilliseconds;
    sw.reset();
    final d = floatsOf(desc);
    final used = Uint8List(desc.rows);
    final order = Int32List.fromList(List<int>.generate(desc.rows, (i) => i)..sort((a, b) => pts[2 * a + 1].compareTo(pts[2 * b + 1])));
    final found = <NoteHit>[];
    final seen = <(int, List<double>, List<double>)>[];
    final evidence = <(double, double)>[];
    final places = <List<int>>[];
    final dead = <int>{};
    final cache = <int, _Fit>{};
    for (var step = 0; step < maxNotes * 3; step++) {
      for (var i = 0; i < pool.length; i++) {
        if (dead.contains(i) || cache.containsKey(i)) continue;
        final h = _fit(pool[i], pts, used, fw, fh);
        final g = h == null ? null : _guided(pool[i].tpl, h, pts, d, used, order);
        if (g == null) {
          dead.add(i);
        } else {
          cache[i] = g;
        }
      }
      if (cache.isEmpty) break;
      var bi = -1;
      for (final e in cache.entries) {
        if (bi < 0 || e.value.support > cache[bi]!.support || (e.value.support == cache[bi]!.support && e.key < bi)) {
          bi = e.key;
        }
      }
      final b = cache.remove(bi)!, tpl = pool[bi].tpl;
      for (final u in b.used) {
        used[u] = 1;
      }
      cache.removeWhere((_, v) => v.used.any((u) => used[u] != 0));
      if (!found.any((x) => _same(b.quad, tpl.code, x.quad, x.code)) &&
          !seen.any((x) => x.$1 == tpl.name && _otherHalf(b.quad, b.seen, x.$2, x.$3)) &&
          !places.any((o) => _mixed(b.quad, b.used, o, pts))) {
        places.add(b.used);
        found.add(NoteHit(tpl.code, b.support, b.matches, b.quad));
        seen.add((tpl.name, b.quad, b.seen));
        evidence.add(_twinEvidence(tpl, b.seen, b.used, d));
        if (found.length >= maxNotes) break;
      }
    }
    desc.dispose();
    stages['bul'] = sw.elapsedMilliseconds;
    final out = <NoteHit>[];
    for (final (i, x) in found.indexed) {
      final (gap, portrait) = evidence[i];
      final code = templates[seen[i].$1].front ? settleTwin(small, x.code, x.quad, gap, portrait).$1 : x.code;
      if (code != null) out.add(NoteHit(code, x.support, x.matches, <double>[for (final v in x.quad) v / k]));
    }
    return out;
  }

  static List<double> _project(List<double> h, double x, double y) {
    final w = h[6] * x + h[7] * y + h[8];
    return <double>[(h[0] * x + h[1] * y + h[2]) / w, (h[3] * x + h[4] * y + h[5]) / w];
  }

  static List<double> _quadOf(List<double> h, NoteTemplate t) => <double>[
        ..._project(h, 0, 0),
        ..._project(h, t.w, 0),
        ..._project(h, t.w, t.h),
        ..._project(h, 0, t.h),
      ];

  static double _area(List<double> q) {
    var a = 0.0;
    for (var i = 0; i < 4; i++) {
      final j = (i + 1) % 4;
      a += q[2 * i] * q[2 * j + 1] - q[2 * j] * q[2 * i + 1];
    }
    return a / 2;
  }

  static bool _convex(List<double> q) {
    var pos = 0, neg = 0;
    for (var i = 0; i < 4; i++) {
      final j = (i + 1) % 4, k = (i + 2) % 4;
      final c = (q[2 * j] - q[2 * i]) * (q[2 * k + 1] - q[2 * j + 1]) - (q[2 * j + 1] - q[2 * i + 1]) * (q[2 * k] - q[2 * j]);
      if (c > 0) pos++;
      if (c < 0) neg++;
    }
    return pos == 0 || neg == 0;
  }

  static double _len(List<double> q, int i, int j) {
    final dx = q[2 * i] - q[2 * j], dy = q[2 * i + 1] - q[2 * j + 1];
    return math.sqrt(dx * dx + dy * dy);
  }

  List<double>? _fit(_Pool p, Float32List pts, Uint8List used, int fw, int fh) {
    final t = p.tpl;
    final src = <double>[], dst = <double>[], ti = <int>[];
    for (var i = 0; i < p.q.length; i++) {
      final q = p.q[i];
      if (used[q] != 0) continue;
      final m = p.t[i];
      src
        ..add(t.pts[2 * m])
        ..add(t.pts[2 * m + 1]);
      dst
        ..add(pts[2 * q])
        ..add(pts[2 * q + 1]);
      ti.add(m);
    }
    if (ti.length < _minRaw) return null;
    final r = _homography(src, dst, cv.USAC_MAGSAC, 5, 3000);
    if (r == null) return null;
    final (h, inl) = r;
    final uniq = <int>{};
    var x0 = 1e9, y0 = 1e9, x1 = -1e9, y1 = -1e9;
    for (var i = 0; i < inl.length; i++) {
      if (!inl[i]) continue;
      uniq.add(ti[i]);
      x0 = math.min(x0, dst[2 * i]);
      x1 = math.max(x1, dst[2 * i]);
      y0 = math.min(y0, dst[2 * i + 1]);
      y1 = math.max(y1, dst[2 * i + 1]);
    }
    if (uniq.length < _minRaw) return null;
    for (final (x, y) in <(double, double)>[(0, 0), (t.w, 0), (t.w, t.h), (0, t.h)]) {
      if (h[6] * x + h[7] * y + h[8] <= 0) return null;
    }
    final q = _quadOf(h, t), area = _area(q);
    if (!_convex(q) || area <= 0) return null;
    final e = <double>[for (var j = 0; j < 4; j++) _len(q, (j + 1) % 4, j)];
    if (e.reduce(math.min) < 20 ||
        math.max(e[0], e[2]) > 1.6 * math.min(e[0], e[2]) ||
        math.max(e[1], e[3]) > 1.6 * math.min(e[1], e[3])) {
      return null;
    }
    final ar = ((e[0] + e[2]) / (e[1] + e[3])) / (t.w / t.h);
    final fill = area / math.max(1.0, 0.25 * (e[0] + e[2]) * (e[1] + e[3]));
    final part = area / (fw * fh);
    if (ar < 0.55 || ar > 1.8 || fill < 0.75 || part < 0.008 || part > 3) return null;
    if (math.min(x1 - x0, y1 - y0) < 12) return null;
    return h;
  }

  /// Konumu kabaca bilinen banknotun kalan desenini beklenen yerlerde arar, kanıtı buna göre sayar.
  _Fit? _guided(NoteTemplate t, List<double> h0, Float32List pts, Float32List d, Uint8List used, Int32List order) {
    var h = h0;
    var quad = _quadOf(h, t);
    final lim = _guidedSim - 0.03;
    final px = Float64List(t.n), py = Float64List(t.n);
    var used1 = <int>[];
    var ts = <int>[], qs = <int>[];
    // Python sürümü arama penceresini ilk uydurmanın köşelerinden alır
    final lx = <double>[quad[0], quad[2], quad[4], quad[6]], ly = <double>[quad[1], quad[3], quad[5], quad[7]];
    final x0 = lx.reduce(math.min) - 8, x1 = lx.reduce(math.max) + 8;
    final y0 = ly.reduce(math.min) - 8, y1 = ly.reduce(math.max) + 8;
    for (var round = 0; round < 2; round++) {
      for (var i = 0; i < t.n; i++) {
        final p = _project(h, t.pts[2 * i], t.pts[2 * i + 1]);
        px[i] = p[0];
        py[i] = p[1];
      }
      final byY = List<int>.generate(t.n, (i) => i)..sort((a, b) => py[a].compareTo(py[b]));
      final bestQ = <int, int>{}, bestS = <int, double>{};
      used1 = <int>[];
      var count = 0, lo = 0;
      for (final q in order) {
        final y = pts[2 * q + 1];
        while (lo < byY.length && py[byY[lo]] < y - 7) {
          lo++;
        }
        if (used[q] != 0 || y < y0 || y > y1) continue;
        final x = pts[2 * q];
        if (x < x0 || x > x1) continue;
        count++;
        var bs = -1.0, bt = -1;
        for (var a = lo; a < byY.length; a++) {
          final i = byY[a];
          final dy = py[i] - y;
          if (dy > 7) break;
          final dx = px[i] - x;
          if (dx * dx + dy * dy > 49) continue;
          final s = _dot(d, q * 128, t.desc, i * 128);
          if (s > bs || (s == bs && i < bt)) {
            bs = s;
            bt = i;
          }
        }
        if (bs >= lim) used1.add(q);
        if (bs >= _guidedSim && bs > (bestS[bt] ?? -1)) {
          bestS[bt] = bs;
          bestQ[bt] = q;
        }
      }
      if (count < _minRaw || bestQ.length < _minGuided) return null;
      ts = bestQ.keys.toList()..sort();
      qs = <int>[for (final i in ts) bestQ[i]!];
      final r = _homography(<double>[for (final i in ts) ...<double>[t.pts[2 * i], t.pts[2 * i + 1]]],
          <double>[for (final q in qs) ...<double>[pts[2 * q], pts[2 * q + 1]]], cv.RANSAC, 4, 2000);
      if (r == null) return null;
      h = r.$1;
    }
    quad = _quadOf(h, t);
    if (!_convex(quad)) return null;
    final e = <double>[for (var j = 0; j < 4; j++) _len(quad, (j + 1) % 4, j)];
    if (math.max(e[0], e[2]) > 1.9 * math.min(e[0], e[2]) || math.max(e[1], e[3]) > 1.9 * math.min(e[1], e[3])) return null;
    var uniq = 0;
    for (final i in ts) {
      uniq += t.unique[i];
    }
    if (uniq < _minUnique) return null;
    return _Fit(uniq + 0.1 * ts.length, ts.length, quad, used1,
        <double>[for (final i in ts) ...<double>[t.pts[2 * i], t.pts[2 * i + 1]]]);
  }

  static double _dot(Float32List a, int i, Float32List b, int j) {
    var s = 0.0;
    for (var k = 0; k < 128; k += 4) {
      s += a[i + k] * b[j + k] +
          a[i + k + 1] * b[j + k + 1] +
          a[i + k + 2] * b[j + k + 2] +
          a[i + k + 3] * b[j + k + 3];
    }
    return s;
  }

  static double _shift(List<double> a, List<double> b) {
    var s = 0.0;
    for (var i = 0; i < 4; i++) {
      final dx = a[2 * i] - b[2 * i], dy = a[2 * i + 1] - b[2 * i + 1];
      s += math.sqrt(dx * dx + dy * dy);
    }
    return s / 4;
  }

  static bool _same(List<double> q1, String c1, List<double> q2, String c2) {
    final len = 0.5 * (_len(q2, 1, 0) + _len(q2, 2, 3));
    return _shift(q1, q2) / math.max(len, 1) < (c1 == c2 ? 0.13 : 0.20);
  }

  /// İki banknot aynı yerde birlikte görünemez: noktaları öncekinin noktalarına karışan aday hayalidir.
  static bool _mixed(List<double> quad, List<int> a, List<int> b, Float32List pts) {
    final r = 0.03 * 0.5 * (_len(quad, 1, 0) + _len(quad, 2, 3));
    var near = 0;
    for (final i in a) {
      for (final j in b) {
        final dx = pts[2 * i] - pts[2 * j], dy = pts[2 * i + 1] - pts[2 * j + 1];
        if (dx * dx + dy * dy < r * r) {
          near++;
          break;
        }
      }
    }
    return near >= 0.10 * a.length;
  }

  /// Kıvrık tek banknotun öbür yarısı mı? Öyleyse ilkinde görülen desenin aynısını tekrar göstermez.
  static bool _otherHalf(List<double> q1, List<double> t1, List<double> q2, List<double> t2) {
    final len = 0.5 * (_len(q2, 1, 0) + _len(q2, 2, 3));
    if (_shift(q1, q2) > 0.6 * len) return false;
    var near = 0;
    for (var i = 0; i < t1.length; i += 2) {
      for (var j = 0; j < t2.length; j += 2) {
        final dx = t1[i] - t2[j], dy = t1[i + 1] - t2[j + 1];
        if (dx * dx + dy * dy < 196) {
          near++;
          break;
        }
      }
    }
    return near / (t1.length / 2) < 0.5;
  }
}
