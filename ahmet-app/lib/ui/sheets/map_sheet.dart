import 'package:material_ui/material_ui.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../services/location/location_navigation_service.dart';

/// API Key gerektirmeden çalışan canlı GPS haritası (OpenStreetMap) ve
/// doğrudan Google Maps sesli yürüme navigasyonu paneli.
class MapNavigationSheet extends StatefulWidget {
  const MapNavigationSheet({
    super.key,
    required this.locationService,
    required this.onSpeak,
    required this.onRequestVoiceDestination,
    this.enableMapTiles = true,
  });

  final LocationNavigationService locationService;
  final Future<void> Function(String text) onSpeak;
  final VoidCallback onRequestVoiceDestination;

  /// Widget testlerinde ağ çağrısı yapmamak için kapatılabilir.
  final bool enableMapTiles;

  @override
  State<MapNavigationSheet> createState() => _MapNavigationSheetState();
}

class _MapNavigationSheetState extends State<MapNavigationSheet> {
  final TextEditingController _destinationController = TextEditingController();

  @override
  void dispose() {
    _destinationController.dispose();
    super.dispose();
  }

  Future<void> _launchWalkingRoute(String destination) async {
    final target = destination.trim();
    if (target.isEmpty) {
      await widget.onSpeak('Lütfen bir hedef adı girin veya sesle söyleyin.');
      return;
    }
    await widget.onSpeak('$target için Google Haritalar yürüme rotası açılıyor.');
    await widget.locationService.openGoogleMapsWalkingTo(target);
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<LocationSnapshot>(
      stream: widget.locationService.stream,
      initialData: widget.locationService.snapshot,
      builder: (context, snap) {
        final loc = snap.data ?? const LocationSnapshot();
        final center = loc.hasCoordinates
            ? LatLng(loc.latitude!, loc.longitude!)
            : const LatLng(41.0082, 28.9784); // Varsayılan önizleme: İstanbul

        return SafeArea(
          child: Container(
            color: Colors.black,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const Icon(Icons.map, color: Color(0xFFFFD600), size: 28),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Harita ve Google Maps Navigasyon',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Haritayı kapat',
                      icon: const Icon(Icons.close, color: Colors.white),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 8),

                // Canlı GPS adres etiketi
                Semantics(
                  liveRegion: true,
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1A1A1A),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFFFD600), width: 1.5),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          loc.address ??
                              loc.errorMessage ??
                              'GPS konumu alınıyor...',
                          style: const TextStyle(
                            color: Color(0xFFFFD600),
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (loc.hasCoordinates)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              'Enlem: ${loc.latitude!.toStringAsFixed(5)}  •  Boylam: ${loc.longitude!.toStringAsFixed(5)}',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),

                // API Key'siz canlı OpenStreetMap görünümü
                SizedBox(
                  height: 210,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: widget.enableMapTiles
                        ? FlutterMap(
                            options: MapOptions(
                              initialCenter: center,
                              initialZoom: loc.hasCoordinates ? 16.5 : 12.0,
                            ),
                            children: <Widget>[
                              TileLayer(
                                urlTemplate:
                                    'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                                userAgentPackageName: 'com.example.blindvision',
                              ),
                              MarkerLayer(
                                markers: <Marker>[
                                  Marker(
                                    point: center,
                                    width: 44,
                                    height: 44,
                                    child: const Icon(
                                      Icons.my_location,
                                      color: Color(0xFFFF1744),
                                      size: 36,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          )
                        : Container(
                            color: const Color(0xFF151515),
                            alignment: Alignment.center,
                            child: const Text(
                              'Canlı Harita Önizlemesi',
                              style: TextStyle(color: Colors.white70),
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 12),

                // Hedef girişi + Google Maps Yürüme Rotası
                Row(
                  children: <Widget>[
                    Expanded(
                      child: TextField(
                        controller: _destinationController,
                        style: const TextStyle(color: Colors.white),
                        decoration: InputDecoration(
                          hintText: 'Hedef (örn: Eczane, Metro...)',
                          hintStyle: const TextStyle(color: Colors.white54),
                          filled: true,
                          fillColor: const Color(0xFF1E1E1E),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: const BorderSide(color: Colors.white30),
                          ),
                        ),
                        onSubmitted: _launchWalkingRoute,
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFFD600),
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 16,
                        ),
                      ),
                      onPressed: () =>
                          _launchWalkingRoute(_destinationController.text),
                      icon: const Icon(Icons.directions_walk),
                      label: const Text(
                        'Git',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),

                // Görme engelli dostu büyük hızlı erişim butonları
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    _AccessibleActionButton(
                      icon: Icons.record_voice_over,
                      label: 'Neredeyim? (Oku)',
                      onTap: () {
                        final msg = loc.address != null
                            ? 'Şu an bulunduğun konum: ${loc.address}.'
                            : 'Konum bilgisi henüz alınamadı, GPS aranıyor.';
                        widget.onSpeak(msg);
                      },
                    ),
                    _AccessibleActionButton(
                      icon: Icons.mic,
                      label: 'Sesle Rota Söyle',
                      onTap: () {
                        Navigator.of(context).pop();
                        widget.onRequestVoiceDestination();
                      },
                    ),
                    _AccessibleActionButton(
                      icon: Icons.local_pharmacy,
                      label: 'En Yakın Eczane',
                      onTap: () => _launchWalkingRoute('en yakın eczane'),
                    ),
                    _AccessibleActionButton(
                      icon: Icons.open_in_new,
                      label: 'Google Maps Aç',
                      onTap: () {
                        widget.onSpeak('Google Haritalar açılıyor.');
                        widget.locationService.openCurrentLocationInGoogleMaps();
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _AccessibleActionButton extends StatelessWidget {
  const _AccessibleActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: Colors.white,
        side: const BorderSide(color: Color(0xFFFFD600), width: 1.5),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      ),
      onPressed: onTap,
      icon: Icon(icon, color: const Color(0xFFFFD600), size: 20),
      label: Text(
        label,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
    );
  }
}
