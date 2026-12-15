import 'package:blindvision/main.dart';
import 'package:blindvision/services/location/location_navigation_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geocoding/geocoding.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('LocationNavigationService Yardımcıları', () {
    test('sesli rota komutundan hedef yer adını doğru ayıklar', () {
      expect(
        LocationNavigationService.extractNavigationDestination(
          "Beni Taksim'e götür",
        ),
        'Taksim',
      );
      expect(
        LocationNavigationService.extractNavigationDestination(
          'En yakın eczaneye yürüme rotası aç',
        ),
        contains('eczaneye'),
      );
      expect(
        LocationNavigationService.extractNavigationDestination(
          'Önümde ne var?',
        ),
        isNull,
      );
    });

    test('Türkçe sokak ve ilçe adresini tekrarsız biçimlendirir', () {
      const place = Placemark(
        thoroughfare: 'İstiklal Caddesi',
        subLocality: 'Tomtom',
        subAdministrativeArea: 'Beyoğlu',
        administrativeArea: 'İstanbul',
      );
      expect(
        LocationNavigationService.formatTurkishAddress(place),
        'İstiklal Caddesi, Tomtom, Beyoğlu, İstanbul',
      );
    });
  });

  group('BlindVision Hibrit Bilal UI + Gözsüz Hareket Arayüz Testleri', () {
    testWidgets('Bilal hibrit üst HUD, telemetri kartı, Şimdi Oku, Sesli Asistan ve 4 mod sekmesi mevcuttur',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const BlindVisionApp(autoStartPlatformServices: false),
      );

      expect(find.byKey(const Key('eyes_free_surface')), findsOneWidget);
      expect(find.byKey(const Key('telemetry_hud_card')), findsOneWidget);
      expect(find.byKey(const Key('btn_read_now')), findsOneWidget);
      expect(find.byKey(const Key('btn_voice_assistant')), findsOneWidget);
      expect(find.byKey(const Key('btn_replay_announcement')), findsOneWidget);
      expect(find.byKey(const Key('btn_toggle_mute')), findsOneWidget);
      expect(find.text('Nesne ve Engel Tespiti'), findsOneWidget);

      // Alt 4 mod sekmesine dokunarak doğrudan mod seçimi
      await tester.tap(find.byKey(const Key('mode_tab_currencyRecognition')));
      await tester.pumpAndSettle();
      expect(find.text('TL Para Tanıma'), findsOneWidget);

      await tester.tap(find.byKey(const Key('mode_tab_textReading')));
      await tester.pumpAndSettle();
      expect(find.text('Metin ve İlaç Okuma'), findsOneWidget);

      // Şimdi Oku ve Sesli Asistan butonları çalışır
      await tester.tap(find.byKey(const Key('btn_read_now')));
      await tester.pump();
      expect(find.textContaining('metin'), findsWidgets);

      await tester.tap(find.byKey(const Key('btn_voice_assistant')));
      await tester.pump();
      expect(find.text('DİNLENİYOR...'), findsOneWidget);
    });

    testWidgets('tek dokunma modu değiştirmez; 2 dokunma 4 modu döndürür; 3 dokunma fener onayı ister',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const BlindVisionApp(autoStartPlatformServices: false),
      );

      // Tek dokunma -> yanlışlıkla mod DEĞİŞMEMELİ
      await tester.tapAt(const Offset(200, 300));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Nesne ve Engel Tespiti'), findsOneWidget);

      // 2 dokunma -> Detaylı Çevre Tarifi
      await tester.tapAt(const Offset(200, 300));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(const Offset(200, 300));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Detaylı Çevre Tarifi'), findsOneWidget);

      // 2 dokunma -> Metin ve İlaç Okuma
      await tester.tapAt(const Offset(200, 300));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(const Offset(200, 300));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Metin ve İlaç Okuma'), findsOneWidget);

      // 2 dokunma -> TL Para Tanıma
      await tester.tapAt(const Offset(200, 300));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(const Offset(200, 300));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('TL Para Tanıma'), findsOneWidget);

      // 2 dokunma -> Nesne ve Engel Tespiti
      await tester.tapAt(const Offset(200, 300));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(const Offset(200, 300));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Nesne ve Engel Tespiti'), findsOneWidget);

      // 3 dokunma -> Önce fener açılsın mı diye sorar, ikinci 3 dokunmada açar
      for (var i = 0; i < 3; i++) {
        await tester.tapAt(const Offset(200, 300));
        await tester.pump(const Duration(milliseconds: 70));
      }
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('Feneri açayım mı?'), findsOneWidget);

      for (var i = 0; i < 3; i++) {
        await tester.tapAt(const Offset(200, 300));
        await tester.pump(const Duration(milliseconds: 70));
      }
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('Fener açıldı'), findsOneWidget);
    });

    testWidgets('tam ekranda uzun basma dinlemeyi açar; yukarı kaydırma konum, aşağı kaydırma susturma yapar',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const BlindVisionApp(autoStartPlatformServices: false),
      );

      final surface = find.byKey(const Key('eyes_free_surface'));

      // Uzun basma (ekranın herhangi bir yeri) -> Sesli Komut dinleme açılır
      await tester.longPress(surface);
      await tester.pump();
      expect(find.text('DİNLENİYOR...'), findsOneWidget);

      // Tekrar uzun basma -> Dinlemeyi kapatır
      await tester.longPress(surface);
      await tester.pump();
      expect(find.text('DİNLENİYOR...'), findsNothing);

      // Sola kaydırma -> Bir sonraki moda geçer (Detaylı Çevre Tarifi)
      await tester.fling(surface, const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.text('Detaylı Çevre Tarifi'), findsOneWidget);

      // Yukarı kaydırma -> Hızlı "Neredeyim?" konum sorgusu
      await tester.fling(surface, const Offset(0, -300), 1000);
      await tester.pumpAndSettle();
      expect(find.textContaining('Konum bilgisi'), findsOneWidget);

      // Aşağı kaydırma -> Sessiz moda alır, tekrar aşağı kaydırma devam ettirir
      await tester.fling(surface, const Offset(0, 300), 1000);
      await tester.pumpAndSettle();
      expect(find.textContaining('SESSİZ'), findsOneWidget);

      await tester.fling(surface, const Offset(0, 300), 1000);
      await tester.pumpAndSettle();
      expect(find.textContaining('devam ediyor'), findsOneWidget);
    });
  });
}
