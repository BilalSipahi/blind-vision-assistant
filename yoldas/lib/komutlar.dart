/// Kullanıcının söylediği cümleyi bir komuta çevirir.
/// Bu dosyada Flutter yok, bu yüzden test etmesi çok kolay.
enum Komut { kayipEsya, paraOdeme, market, yardim, hangiMod, anlasilmadi }

/// "ÖDEME" -> "odeme", "Kayıp" -> "kayip"
/// Dart'ın toLowerCase'i Türkçe I/İ harflerini bilmez, önce onları çeviriyoruz.
String sadelestir(String metin) {
  var s = metin.replaceAll('İ', 'i').replaceAll('I', 'ı').toLowerCase();
  const harfler = {
    'ç': 'c', 'ğ': 'g', 'ı': 'i', 'ö': 'o', 'ş': 's', 'ü': 'u',
    'â': 'a', 'î': 'i', 'û': 'u',
  };
  harfler.forEach((eski, yeni) => s = s.replaceAll(eski, yeni));
  return s;
}

List<String> _kelimeler(String metin) =>
    sadelestir(metin).split(RegExp(r'[^a-z0-9]+'));

/// "para" ile başlayan ama parayla ilgisi olmayan kelimeler.
const _paraOlmayan = [
  'paragraf', 'parasut', 'parazit', 'parantez', 'paravan', 'parafin',
  'parametre', 'paralel', 'parapet',
];

bool _paraKelimesi(String k) =>
    k.startsWith('para') && !_paraOlmayan.any(k.startsWith);

Komut komutuCoz(String metin) {
  final kelimeler = _kelimeler(metin);

  // Türkçe sondan eklemeli: "markete", "marketi" hepsi "market" ile başlar.
  bool ileBaslar(List<String> kokler) =>
      kelimeler.any((k) => kokler.any(k.startsWith));
  // Kısa kelimelerde tam eşleşme: "bul" olsun ama "bulut" olmasın.
  bool tamVar(List<String> aranan) => kelimeler.any(aranan.contains);

  if (ileBaslar(['yardim'])) return Komut.yardim;
  if (tamVar(['hangi', 'neredeyim'])) return Komut.hangiMod;
  // "bul" paradan önce gelir: "paramı bul" bir kayıp eşya isteğidir.
  // "anahtarım nerede" de kayıp eşya isteğidir.
  if (tamVar(['bul', 'bulur', 'bulucu', 'nerede', 'nerde']) ||
      ileBaslar(['kayip', 'kayb', 'esya'])) {
    return Komut.kayipEsya;
  }
  if (ileBaslar(['market', 'alisveris'])) return Komut.market;
  if (kelimeler.any(_paraKelimesi) || ileBaslar(['odeme'])) {
    return Komut.paraOdeme;
  }
  // Yalnızca eşyanın adını söylediyse ("bardak") onu arıyordur.
  if (arananEsya(metin) != null) return Komut.kayipEsya;
  return Komut.anlasilmadi;
}

/// Aranabilecek bir eşya.
class Esya {
  const Esya(this.kokler, [this.siniflar = const []]);

  /// Sadeleştirilmiş kelime kökleri; "bardag" kökü "bardağımı" sözünü yakalar.
  final List<String> kokler;

  /// Nesne tanıma modelindeki sınıf numaraları (COCO numarası eksi 1).
  /// Boşsa model bu eşyayı henüz tanıyamıyor.
  final List<int> siniflar;

  bool get taninabilir => siniflar.isNotEmpty;
}

/// Ekrana ve sese giden ad -> eşya.
/// Anahtar, cüzdan, gözlük, kalem ve baston hazır modelde yok;
/// bunlar için ileride kendi veri setimizle model eğitmemiz gerekecek.
const esyalar = <String, Esya>{
  'anahtar': Esya(['anahtar']),
  'bardak': Esya(['bardak', 'bardag'], [46, 45]), // cup, wine glass
  'baston': Esya(['baston']),
  'bavul': Esya(['bavul', 'valiz'], [32]), // suitcase
  'bilgisayar': Esya(['bilgisayar', 'laptop'], [72]), // laptop
  'cüzdan': Esya(['cuzdan']),
  'çanta': Esya(['canta'], [26, 30]), // backpack, handbag
  'fincan': Esya(['fincan'], [46]), // cup
  'gözlük': Esya(['gozluk', 'gozlug']),
  'kalem': Esya(['kalem']),
  'kase': Esya(['kase'], [50]), // bowl
  'kitap': Esya(['kitap', 'kitab'], [83]), // book
  'kumanda': Esya(['kumanda'], [74]), // remote
  'makas': Esya(['makas'], [86]), // scissors
  'sandalye': Esya(['sandalye'], [61]), // chair
  'şemsiye': Esya(['semsiye'], [27]), // umbrella
  'şişe': Esya(['sise'], [43]), // bottle
  'telefon': Esya(['telefon'], [76]), // cell phone
};

/// Modelin tanıyabildiği eşyaların adları, sesli listelemek için.
List<String> get taninabilenEsyalar =>
    [for (final e in esyalar.entries) if (e.value.taninabilir) e.key];

/// "bardağımı bul" -> "bardak". Bilinen bir eşya yoksa null.
String? arananEsya(String metin) {
  final kelimeler = _kelimeler(metin);
  for (final esya in esyalar.entries) {
    if (kelimeler.any((k) => esya.value.kokler.any(k.startsWith))) {
      return esya.key;
    }
  }
  return null;
}
