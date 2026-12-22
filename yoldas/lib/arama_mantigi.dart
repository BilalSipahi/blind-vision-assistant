/// Kayıp eşya aramasının hesap kısmı: yön tarifi, titreşim hızı, "çok yakın" kararı.
/// Bu dosyada Flutter yok, bu yüzden test etmesi kolay.
library;

/// Modelin bulduğu tek bir nesne.
/// Koordinatlar 0-1 arası, telefon dik tutulmuş görüntüye göre (0,0 sol üst).
class Tespit {
  const Tespit({
    required this.sinif,
    required this.skor,
    required this.ust,
    required this.sol,
    required this.alt,
    required this.sag,
  });

  /// Modelin sınıf numarası (COCO numarası eksi 1). Bkz. [cocoEtiketleri].
  final int sinif;
  final double skor;
  final double ust, sol, alt, sag;

  double get ortaX => (sol + sag) / 2;
  double get ortaY => (ust + alt) / 2;

  /// Kutunun görüntünün ne kadarını kapladığı. Yaklaştıkça büyür.
  double get alan =>
      (sag - sol).clamp(0.0, 1.0).toDouble() *
      (alt - ust).clamp(0.0, 1.0).toDouble();
}

/// Nesnenin görüntüdeki yerini söze çevirir: "solda, biraz aşağıda".
String yonTarifi(double x, double y) {
  final yatay = x < 0.35 ? 'solda' : (x > 0.65 ? 'sağda' : null);
  final dikey = y < 0.35 ? 'yukarıda' : (y > 0.65 ? 'aşağıda' : null);
  if (yatay == null && dikey == null) return 'tam önünde';
  if (yatay == null) return 'önünde, biraz $dikey';
  if (dikey == null) return yatay;
  return '$yatay, biraz $dikey';
}

/// Titreşimler arası süre. Nesne büyüdükçe (yaklaştıkça) kısalır:
/// uzakta saniyede 1 kez, çok yakında saniyede 6-7 kez.
Duration nabizAraligi(double alan) {
  final t = ((alan - 0.01) / 0.29).clamp(0.0, 1.0);
  return Duration(milliseconds: (900 - 750 * t).round());
}

/// Nesne ekranın ortasında ve görüntünün en az %30'unu kaplıyorsa
/// kullanıcı elini uzatınca ulaşabilir.
bool cokYakin(Tespit t) =>
    t.alan >= 0.30 && yonTarifi(t.ortaX, t.ortaY) == 'tam önünde';

/// Cümle başı için ilk harfi büyütür ("solda" -> "Solda").
String buyukBasla(String s) =>
    s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

/// SSD MobileNet (COCO) etiketleri, COCO numarasına göre. "???" boş numaralardır.
/// Model sınıf olarak "COCO numarası eksi 1" verir: 0 = person.
const cocoEtiketleri = [
  '???', 'person', 'bicycle', 'car', 'motorcycle', 'airplane', 'bus', 'train',
  'truck', 'boat', 'traffic light', 'fire hydrant', '???', 'stop sign',
  'parking meter', 'bench', 'bird', 'cat', 'dog', 'horse', 'sheep', 'cow',
  'elephant', 'bear', 'zebra', 'giraffe', '???', 'backpack', 'umbrella', '???',
  '???', 'handbag', 'tie', 'suitcase', 'frisbee', 'skis', 'snowboard',
  'sports ball', 'kite', 'baseball bat', 'baseball glove', 'skateboard',
  'surfboard', 'tennis racket', 'bottle', '???', 'wine glass', 'cup', 'fork',
  'knife', 'spoon', 'bowl', 'banana', 'apple', 'sandwich', 'orange',
  'broccoli', 'carrot', 'hot dog', 'pizza', 'donut', 'cake', 'chair', 'couch',
  'potted plant', 'bed', '???', 'dining table', '???', '???', 'toilet', '???',
  'tv', 'laptop', 'mouse', 'remote', 'keyboard', 'cell phone', 'microwave',
  'oven', 'toaster', 'sink', 'refrigerator', '???', 'book', 'clock', 'vase',
  'scissors', 'teddy bear', 'hair drier', 'toothbrush',
];

/// Model sınıf numarasının İngilizce adı (ekranda hata ayıklamak için).
String cocoAdi(int sinif) {
  final i = sinif + 1;
  return i >= 0 && i < cocoEtiketleri.length ? cocoEtiketleri[i] : '?';
}
