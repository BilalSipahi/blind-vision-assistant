import 'dart:async';
import 'dart:ui';

import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';
import '../logging/app_logger.dart';

/// Kullanıcının anlık GPS konumu ve Türkçe ters-coğrafi kodlama (sokak/ilçe) özeti.
class LocationSnapshot {
  const LocationSnapshot({
    this.latitude,
    this.longitude,
    this.accuracyMeters,
    this.address,
    this.isTracking = false,
    this.errorMessage,
  });

  final double? latitude;
  final double? longitude;
  final double? accuracyMeters;
  final String? address;
  final bool isTracking;
  final String? errorMessage;

  bool get hasCoordinates => latitude != null && longitude != null;

  LocationSnapshot copyWith({
    double? latitude,
    double? longitude,
    double? accuracyMeters,
    String? address,
    bool? isTracking,
    String? errorMessage,
    bool clearError = false,
  }) {
    return LocationSnapshot(
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      accuracyMeters: accuracyMeters ?? this.accuracyMeters,
      address: address ?? this.address,
      isTracking: isTracking ?? this.isTracking,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

/// API Key gerektirmeden canlı GPS konumu, Türkçe adres okuma ("Neredeyim?") ve
/// doğrudan Google Maps sesli yürüme navigasyonu başlatma servisi.
class LocationNavigationService {
  final StreamController<LocationSnapshot> _controller =
      StreamController<LocationSnapshot>.broadcast();

  StreamSubscription<Position>? _positionSub;
  LocationSnapshot _snapshot = const LocationSnapshot();
  DateTime _lastGeocodeAt = DateTime.fromMillisecondsSinceEpoch(0);

  LocationSnapshot get snapshot => _snapshot;
  Stream<LocationSnapshot> get stream => _controller.stream;

  /// Konum iznini kontrol edip canlı GPS takibini başlatır.
  Future<bool> startTracking() async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        _emit(
          _snapshot.copyWith(
            isTracking: false,
            errorMessage: 'Telefonun konum (GPS) servisi kapalı.',
          ),
        );
        return false;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _emit(
          _snapshot.copyWith(
            isTracking: false,
            errorMessage: 'Konum izni verilmedi.',
          ),
        );
        return false;
      }

      // İlk açılışta hızlı yanıt için son bilinen konumu al
      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null) {
        await _onPositionUpdate(lastKnown);
      }

      final current = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
      await _onPositionUpdate(current);

      _positionSub?.cancel();
      _positionSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 8,
        ),
      ).listen(
        (pos) => _onPositionUpdate(pos),
        onError: (_) {},
      );

      _emit(_snapshot.copyWith(isTracking: true, clearError: true));
      return true;
    } catch (e) {
      _emit(
        _snapshot.copyWith(
          isTracking: false,
          errorMessage: 'Konum alınamadı: $e',
        ),
      );
      return false;
    }
  }

  Future<void> _onPositionUpdate(Position pos) async {
    _emit(
      _snapshot.copyWith(
        latitude: pos.latitude,
        longitude: pos.longitude,
        accuracyMeters: pos.accuracy,
        isTracking: true,
        clearError: true,
      ),
    );

    final now = DateTime.now();
    if (now.difference(_lastGeocodeAt) < const Duration(seconds: 12) &&
        _snapshot.address != null) {
      return;
    }
    _lastGeocodeAt = now;

    try {
      final geocoder = Geocoding(locale: const Locale('tr', 'TR'));
      final placemarks = await geocoder.placemarkFromCoordinates(
        pos.latitude,
        pos.longitude,
      );
      if (placemarks.isNotEmpty) {
        final formatted = formatTurkishAddress(placemarks.first);
        if (formatted.isNotEmpty) {
          _emit(_snapshot.copyWith(address: formatted));
        }
      }
    } catch (e, st) {
      log.warning('Konum', '_onPositionUpdate başarısız', e, st);
    }
  }

  /// Placemark verisinden doğal Türkçe sokak/mahalle/ilçe cümlesi oluşturur.
  static String formatTurkishAddress(Placemark p) {
    final parts = <String>[
      if ((p.thoroughfare ?? '').trim().isNotEmpty) p.thoroughfare!.trim(),
      if ((p.subLocality ?? '').trim().isNotEmpty) p.subLocality!.trim(),
      if ((p.subAdministrativeArea ?? '').trim().isNotEmpty)
        p.subAdministrativeArea!.trim(),
      if ((p.administrativeArea ?? '').trim().isNotEmpty)
        p.administrativeArea!.trim(),
    ];
    // Tekrarlanan kısımları temizle
    final unique = <String>[];
    for (final part in parts) {
      if (!unique.any((e) => e.toLowerCase() == part.toLowerCase())) {
        unique.add(part);
      }
    }
    return unique.join(', ');
  }

  /// Sesli komut içinden rota hedefini ayıklar (örn: "Beni Taksim'e götür" -> "Taksim").
  static String? extractNavigationDestination(String spokenText) {
    final trimmed = spokenText.trim();
    if (trimmed.isEmpty) return null;

    final lower = trimmed.toLowerCase();
    final isNavIntent = lower.contains('götür') ||
        lower.contains('gotur') ||
        lower.contains('rota') ||
        lower.contains('yol tarifi') ||
        lower.contains('navigasyon');
    if (!isNavIntent) return null;

    var cleaned = trimmed.replaceAll(
      RegExp(
        r'\b(beni|google\s*maps|harita|haritada|yürüme|yurume|rotası|rotasi|rota|yol\s*tarifi|navigasyon|götür|gotur|aç|ac|başlat|baslat|gidelim|git)\b',
        caseSensitive: false,
      ),
      ' ',
    );
    cleaned = cleaned.replaceAll(RegExp(r"['’](?:a|e|ya|ye|na|ne)\b", caseSensitive: false), '');
    cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
    return cleaned.length >= 2 ? cleaned : null;
  }

  /// API Key gerektirmeden doğrudan Google Maps Sesli Yürüme Navigasyonunu başlatır.
  Future<bool> openGoogleMapsWalkingTo(String destination) async {
    final encoded = Uri.encodeComponent(destination.trim());
    // 1. Android Google Maps doğrudan adım adım sesli yürüme modu
    final nativeNavUri = Uri.parse('google.navigation:q=$encoded&mode=w');
    if (await canLaunchUrl(nativeNavUri)) {
      return launchUrl(nativeNavUri, mode: LaunchMode.externalApplication);
    }
    // 2. Yedek: Google Maps HTTPS yönlendirme linki (telefonda Google Maps uygulamasını açar)
    final webUri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1&travelmode=walking&destination=$encoded',
    );
    return launchUrl(webUri, mode: LaunchMode.externalApplication);
  }

  /// Kullanıcının o anki konumunu Google Maps uygulamasında açar.
  Future<bool> openCurrentLocationInGoogleMaps() async {
    if (!_snapshot.hasCoordinates) {
      final fallback = Uri.parse('https://www.google.com/maps');
      return launchUrl(fallback, mode: LaunchMode.externalApplication);
    }
    final lat = _snapshot.latitude!;
    final lng = _snapshot.longitude!;
    final geoUri = Uri.parse('geo:$lat,$lng?q=$lat,$lng(Konumum)');
    if (await canLaunchUrl(geoUri)) {
      return launchUrl(geoUri, mode: LaunchMode.externalApplication);
    }
    final webUri = Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lng');
    return launchUrl(webUri, mode: LaunchMode.externalApplication);
  }

  void _emit(LocationSnapshot next) {
    _snapshot = next;
    if (!_controller.isClosed) {
      _controller.add(_snapshot);
    }
  }

  Future<void> dispose() async {
    await _positionSub?.cancel();
    await _controller.close();
  }
}
