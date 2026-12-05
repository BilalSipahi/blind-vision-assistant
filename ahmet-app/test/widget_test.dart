import 'package:blindvision/main.dart';
import 'package:blindvision/services/location/location_navigation_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geocoding/geocoding.dart';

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

  group('BlindVision Tek Tam Ekran "Sıfır Karmaşa" Arayüz Testleri', () {
    testWidgets('uygulama Nesne ve Engel Tespiti modunda açılır ve kısa dokunma ile mod değiştirir',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const BlindVisionApp(autoStartPlatformServices: false),
      );

      expect(find.text('Nesne ve Engel Tespiti'), findsOneWidget);
      expect(find.byKey(const Key('push_to_talk_button')), findsOneWidget);

      // Ekranın merkezine kısa dokunma -> Metin ve İlaç Okuma modu
      await tester.tapAt(const Offset(200, 300));
      await tester.pumpAndSettle();
      expect(find.text('Metin ve İlaç Okuma'), findsOneWidget);

      // Tekrar kısa dokunma -> TL Para Tanıma modu
      await tester.tapAt(const Offset(200, 300));
      await tester.pumpAndSettle();
      expect(find.text('TL Para Tanıma'), findsOneWidget);

      // Tekrar kısa dokunma -> Nesne ve Engel Tespiti modu
      await tester.tapAt(const Offset(200, 300));
      await tester.pumpAndSettle();
      expect(find.text('Nesne ve Engel Tespiti'), findsOneWidget);
    });

    testWidgets('Bağlantı paneli USB, Bluetooth SPP, Simülasyon ve 3B Ses test butonlarını gösterir',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const BlindVisionApp(autoStartPlatformServices: false),
      );

      await tester.tap(find.byKey(const Key('open_hardware_button')));
      await tester.pumpAndSettle();

      expect(find.text('3B Ses ve ESP32 Bağlantı Paneli'), findsOneWidget);
      expect(find.text('◀ SOL'), findsOneWidget);
      expect(find.text('▲ ORTA'), findsOneWidget);
      expect(find.text('SAĞ ▶'), findsOneWidget);
      expect(find.text('USB-OTG Kablolu Bağlantı (Serial)'), findsOneWidget);
      expect(find.text('Bluetooth SPP (BlindVision_ESP32)'), findsOneWidget);
      expect(find.textContaining('Simülasyon Modu'), findsOneWidget);
    });

    testWidgets('Harita paneli canlı konum ve Google Maps yürüme rotası butonlarını açar',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const BlindVisionApp(autoStartPlatformServices: false),
      );

      await tester.tap(find.byKey(const Key('open_map_button')));
      await tester.pumpAndSettle();

      expect(find.text('Harita ve Google Maps Navigasyon'), findsOneWidget);
      expect(find.text('Neredeyim? (Oku)'), findsOneWidget);
      expect(find.text('En Yakın Eczane'), findsOneWidget);
      expect(find.text('Google Maps Aç'), findsOneWidget);
    });
  });
}
