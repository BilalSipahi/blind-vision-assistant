import 'dart:io';

import 'package:blindvision/core/text/turkish_text.dart';
import 'package:blindvision/features/lost_item/domain/item_detector.dart';
import 'package:blindvision/features/lost_item/domain/item_lexicon.dart';
import 'package:blindvision/features/lost_item/domain/item_query_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ItemLexicon', () {
    test('COCO kayıtları labels.txt sırasıyla birebir eşleşir', () {
      final labels = File('assets/models/labels.txt').readAsLinesSync().where((l) => l.trim().isNotEmpty).toList();
      expect(labels.length, 80);
      expect(ItemLexicon.coco.length, 80);
      for (var i = 0; i < 80; i++) {
        final entry = ItemLexicon.coco[i];
        expect(entry.cocoClasses, contains(i), reason: '${entry.display} sınıfı $i olmalı');
        // labels.txt'teki Türkçe ad, kaydın adlarından birinin sadeleştirilmiş hâliyle
        // ya da İngilizce karşılığıyla aynı kavramı anlatmalı: ilk kelimesi bir kökle başlamalı.
        final label = normalizeTurkish(labels[i]);
        final display = normalizeTurkish(entry.display);
        final ok = label == display ||
            entry.stems.any((s) => label.startsWith(s) || s.startsWith(label.split(' ').first)) ||
            display.startsWith(label.split(' ').first) ||
            label.contains(display.split(' ').first);
        expect(ok, isTrue, reason: 'sıra $i: labels.txt "${labels[i]}" ↔ sözlük "${entry.display}"');
      }
    });

    test('kökler sadeleştirilmiş biçimdedir', () {
      for (final e in ItemLexicon.all) {
        for (final s in e.stems) {
          expect(normalizeTurkish(s), s, reason: '${e.display}: "$s"');
        }
      }
    });

    test('eşanlamlılar aynı sınıfa gider', () {
      const cases = <String, int>{
        'su şişesi': 39,
        'pet şişe': 39,
        'matara': 39,
        'kupa': 41,
        'fincan': 41,
        'çay bardağı': 41,
        'dizüstü': 63,
        'bilgisayar': 63,
        'laptop': 63,
        'cep telefonu': 67,
        'telefonum': 67,
        'uzaktan kumanda': 65,
        'televizyon kumandası': 65,
        'kitabım': 73,
        'valiz': 28,
        'sırt çantası': 24,
      };
      cases.forEach((text, cls) {
        expect(ItemLexicon.matchRaw(text)?.entry.cocoClasses, contains(cls), reason: text);
      });
    });

    test('en uzun eşleşme kazanır; kısa kökler başka kelimeyi yutmaz', () {
      expect(ItemLexicon.matchRaw('ilaç kutumu')?.entry.display, 'ilaç kutusu');
      expect(ItemLexicon.matchRaw('kol saatim')?.entry.display, 'kol saati');
      expect(ItemLexicon.matchRaw('duvar saati')?.entry.display, 'saat');
      expect(ItemLexicon.matchRaw('şarj kablosu')?.entry.display, 'şarj kablosu');
      expect(ItemLexicon.matchRaw('şarj cihazımı')?.entry.display, 'şarj aleti');
      expect(ItemLexicon.matchRaw('güneş gözlüğüm')?.entry.display, 'güneş gözlüğü');
      expect(ItemLexicon.matchRaw('atkımı')?.entry.display, 'atkı'); // "at" değil
      expect(ItemLexicon.matchRaw('banka kartım')?.entry.display, 'kart'); // "bank" değil
      expect(ItemLexicon.matchRaw('salı günü'), isNull);
    });

    test('modelde olmayan kişisel eşyalar VLM için işaretlidir', () {
      for (final item in ['anahtar', 'cüzdan', 'gözlük', 'şarj aleti', 'ilaç kutusu', 'kulaklık']) {
        final e = ItemLexicon.all.firstWhere((x) => x.display == item);
        expect(e.inModelVocabulary, isFalse, reason: item);
        expect(e.english, isNotEmpty);
      }
    });
  });

  group('ItemQueryParser', () {
    ItemQuery q(String text) {
      final r = ItemQueryParser.parse(text);
      expect(r, isNotNull, reason: text);
      expect(r!.searchable, isTrue, reason: text);
      return r.query;
    }

    test('doğal Türkçe cümlelerden hedefi çıkarır', () {
      const cases = <String, String>{
        'Anahtarımı bul': 'anahtar',
        'Mavi kupa nerede?': 'bardak',
        'Şarj cihazını ara': 'şarj aleti',
        'Kitap görüyor musun?': 'kitap',
        'Telefonumu bulur musun': 'telefon',
        'gözlüğüm nerde': 'gözlük',
        'ilaç kutumu kaybettim': 'ilaç kutusu',
        'kulaklığım kayboldu': 'kulaklık',
        'kumandayı nereye koydum': 'kumanda',
        'bardak': 'bardak',
        'su şişesi': 'şişe',
      };
      cases.forEach((text, target) => expect(q(text).target, target, reason: text));
    });

    test('renk ve nitelikleri ayırır', () {
      final cup = q('Mavi kupa nerede?');
      expect(cup.color, ItemColor.blue);
      expect(cup.cocoClasses, [41]);
      expect(cup.spokenName, 'mavi bardak');

      final remote = q('siyah kumandayı bul');
      expect(remote.color, ItemColor.black);
      expect(remote.inModelVocabulary, isTrue);

      final bag = q('büyük kırmızı çantamı bul');
      expect(bag.color, ItemColor.red);
      expect(bag.attributes, [ItemAttribute.big]);
      expect(bag.hasNonColorAttributes, isTrue);

      final cable = q('siyah şarj kablosu nerede');
      expect(cable.color, ItemColor.black);
      expect(cable.inModelVocabulary, isFalse);
      expect(cable.englishHint, 'charging cable');
    });

    test('sözlük dışı kişisel eşyalar reddedilmez', () {
      final r = q('tespihimi bul');
      expect(r.target, 'tespih');
      final free = q('abdest havlumu bulur musun');
      expect(free.target, 'abdest havlum');
      expect(free.fromLexicon, isFalse);
      expect(free.inModelVocabulary, isFalse);
      expect(free.rawText, 'abdest havlumu bulur musun');
    });

    test('arama olmayan cümleler ve aranmayan nesneler', () {
      for (final text in <String>[
        'kapı nerede', // yer/sahne sorusu, iyelik yok
        'en yakın eczaneyi bul',
        'yolu bul',
        'bardak çok sıcak', // fiil yok ve eşya tek başına değil
        'merhaba',
        'bulut',
        '',
      ]) {
        expect(ItemQueryParser.parse(text), isNull, reason: text);
      }
      final car = ItemQueryParser.parse('araba nerede');
      expect(car?.searchable, isFalse);
    });
  });
}
