import 'package:blindvision/core/models/app_mode.dart';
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
        'En yakın eczaneye',
      );
      expect(
        LocationNavigationService.extractNavigationDestination(
          "Bana Kadıköy'e yol tarifi ver",
        ),
        'Kadıköy',
      );
      expect(
        LocationNavigationService.extractNavigationDestination(
          'Önümde ne var?',
        ),
        isNull,
      );
    });

    test('yürüyüp uzaklaşınca eski adresi "buradasın" diye okumaz', () {
      const here = LocationSnapshot(
        latitude: 41.0369,
        longitude: 28.9850,
        address: 'İstiklal Caddesi',
        addressLatitude: 41.0369,
        addressLongitude: 28.9850,
      );
      expect(here.spokenLocation, 'Şu an bulunduğun konum: İstiklal Caddesi.');
      final moved = here.copyWith(latitude: 41.0400); // ~340 m
      expect(moved.isAddressCurrent, isFalse);
      expect(moved.spokenLocation, contains('Son bilinen adres: İstiklal Caddesi'));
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
      expect(find.text('Serbest Yürüyüş'), findsOneWidget);
      for (final mode in AppMode.values) {
        expect(find.byKey(Key('mode_tab_${mode.name}')), findsOneWidget);
      }

      // Alt 4 mod sekmesine dokunarak doğrudan mod seçimi
      await tester.tap(find.byKey(const Key('mode_tab_money')));
      await tester.pumpAndSettle();
      expect(find.text('Para ve Ödeme'), findsOneWidget);

      await tester.tap(find.byKey(const Key('mode_tab_lostItem')));
      await tester.pumpAndSettle();
      expect(find.text('Kayıp Eşya'), findsOneWidget);

      await tester.tap(find.byKey(const Key('mode_tab_market')));
      await tester.pumpAndSettle();
      expect(find.text('Market'), findsWidgets);

      // Şimdi Oku ve Sesli Asistan butonları çalışır
      await tester.tap(find.byKey(const Key('btn_read_now')));
      await tester.pump();
      expect(find.textContaining('metin'), findsWidgets);

      await tester.tap(find.byKey(const Key('btn_voice_assistant')));
      await tester.pump();
      expect(find.text('DİNLENİYOR...'), findsOneWidget);
    });

    testWidgets('tek dokunma sıradaki moda geçip adını söyler; 2 dokunma aktif modun özetini okur; kaydırma 4 modu döndürür; 3 dokunma fener onayı ister',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const BlindVisionApp(autoStartPlatformServices: false),
      );
      final surface = find.byKey(const Key('eyes_free_surface'));

      // Tek dokunma -> sıradaki mod; söylenen mod duyurusu durum metnine de yazılır
      for (final expected in <AppMode>[
        AppMode.lostItem,
        AppMode.money,
        AppMode.market,
        AppMode.freeWalk,
      ]) {
        await tester.tapAt(const Offset(200, 300));
        // Çift/üçlü dokunma olabileceği için pencere dolmadan geçmez.
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text(expected.spokenAnnouncement), findsNothing);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text(expected.title), findsWidgets, reason: expected.title);
        expect(find.text(expected.spokenAnnouncement), findsOneWidget);
      }

      // 2 dokunma -> mod DEĞİŞMEZ, aktif modun (Kayıp Eşya) özeti okunur
      await tester.tap(find.byKey(const Key('mode_tab_lostItem')));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(200, 300));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(const Offset(200, 300));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Kayıp Eşya'), findsOneWidget);
      expect(find.textContaining('aranabilir eşya görmüyorum'), findsOneWidget);

      await tester.tap(find.byKey(const Key('mode_tab_freeWalk')));
      await tester.pumpAndSettle();

      // Sola kaydırma -> sıradaki mod: Yürüyüş -> Eşya -> Para -> Market -> Yürüyüş
      for (final expected in <String>[
        'Kayıp Eşya',
        'Para ve Ödeme',
        'Market',
        'Serbest Yürüyüş',
      ]) {
        await tester.fling(surface, const Offset(-300, 0), 1000);
        await tester.pumpAndSettle();
        expect(find.text(expected), findsWidgets, reason: expected);
      }

      // Sağa kaydırma -> önceki mod (Market)
      await tester.fling(surface, const Offset(300, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.text('Market'), findsWidgets);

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

      // Üçlü dokunmalar modu değiştirmedi.
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Market'), findsWidgets);
      expect(find.text(AppMode.freeWalk.title), findsNothing);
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

      // Sola kaydırma -> Bir sonraki moda geçer (Kayıp Eşya)
      await tester.fling(surface, const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.text('Kayıp Eşya'), findsOneWidget);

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
