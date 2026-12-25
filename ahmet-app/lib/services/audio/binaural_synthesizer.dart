import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/models/obstacle_alert.dart';

/// Kısa, birbirinden kolay ayırt edilen arayüz sesleri (earcon).
enum Earcon {
  /// Mikrofon açıldı: yükselen iki nota (660 Hz → 990 Hz).
  listenStart,

  /// Mikrofon kapandı: alçalan iki nota (990 Hz → 660 Hz).
  listenStop,

  /// TTS çalışmıyor, normal bilgi: tek orta bip.
  speechFallback,

  /// TTS çalışmıyor, ACİL uyarı: üç hızlı tiz bip.
  speechFallbackCritical,

  /// Serbest Yürüyüş moduna geçildi: 1 nota.
  modeFreeWalk,

  /// Kayıp Eşya moduna geçildi: 2 nota.
  modeLostItem,

  /// Para ve Ödeme moduna geçildi: 3 nota.
  modeMoney,

  /// Market moduna geçildi: 4 nota.
  modeMarket,

  /// Hatırlatıcı moduna geçildi: 5 nota.
  modeReminder,

  /// Hata / anlaşılmayan komut: alçalan pes iki nota.
  error,

  /// Alerjen uyarısı: siren gibi inip çıkan dört nota.
  allergen,
}

/// Kablolu ve standart stereo kulaklıklar için gerçek zamanlı 3B Binaural
/// (ITD + ILD + Frekans Modülasyonu) PCM/WAV sonar sentezleyicisi.
///
/// Akademik temel:
/// - Woodworth küresel baş modeliyle ITD (Kulaklar Arası Zaman Gecikmesi):
///   `dt = (r / c) * (theta + sin(theta))` (r = 0.0875 m, c = 343 m/s)
/// - Sabit güç (constant-power) stereo panlama ile ILD (Kulaklar Arası Seviye Farkı)
/// - Skulimowski vd. (2019): Mesafe kısaldıkça artan frekans ve kısalan darbe aralığı
/// - Lucio-Naranjo vd. (2026): Çıtırtısız dinleme için yumuşak Hann pencere zarfı
class BinauralSynthesizer {
  const BinauralSynthesizer({
    this.sampleRate = 44100,
    this.headRadiusMeters = 0.0875,
    this.speedOfSoundMps = 343.0,
  });

  final int sampleRate;
  final double headRadiusMeters;
  final double speedOfSoundMps;

  /// Mesafeye (cm) göre sonar temel frekansını (Hz) hesaplar.
  /// - 350 cm -> ~420 Hz (sakin, pes ton)
  /// - 200 cm -> ~900 Hz (orta ton)
  /// - <= 50 cm -> ~1850 Hz (acil, tiz uyarı tonu)
  double frequencyForDistanceCm(int distanceCm) {
    final clamped = distanceCm.clamp(30, 350);
    final proximity = 1.0 - ((clamped - 30) / 320.0); // 0.0 (uzak) .. 1.0 (çok yakın)
    // Üstel haritalama insan kulağının logaritmik perde algısına daha doğal uyar.
    return 420.0 * math.pow(4.4, proximity);
  }

  /// Mesafeye (cm) göre ardışık iki sonar darbesi arasındaki bekleme süresi (ms).
  /// Yaklaştıkça park sensörü gibi hızlanır: 950 ms (uzak) -> 210 ms (acil).
  Duration pulseIntervalForDistanceCm(int distanceCm) {
    final clamped = distanceCm.clamp(30, 350);
    final ratio = (clamped - 30) / 320.0;
    final ms = (210 + ratio * 740).round();
    return Duration(milliseconds: ms);
  }

  /// Woodworth modeline göre kulaklar arası gecikmeyi (örnek/sample cinsinden) hesaplar.
  /// Negatif azimuth (sol) -> negatif gecikme (sağ kulak gecikir).
  /// Pozitif azimuth (sağ) -> pozitif gecikme (sol kulak gecikir).
  int itdSamplesForAzimuth(double azimuth) {
    final clamped = azimuth.clamp(-1.0, 1.0);
    final theta = clamped * (math.pi / 2.0); // [-pi/2, +pi/2]
    final absTheta = theta.abs();
    final delaySeconds =
        (headRadiusMeters / speedOfSoundMps) * (absTheta + math.sin(absTheta));
    final samples = (delaySeconds * sampleRate).round();
    return clamped < 0 ? -samples : samples;
  }

  /// Sabit güç yasası + kafa gölgeleme etkisiyle sol/sağ kanal kazançları.
  ({double left, double right}) ildGainsForAzimuth(double azimuth) {
    final clamped = azimuth.clamp(-1.0, 1.0);
    // normalizedPan: 0.0 (tam sol) .. 0.5 (merkez) .. 1.0 (tam sağ)
    final pan = (clamped + 1.0) / 2.0;
    final angle = pan * (math.pi / 2.0);
    // Kulağı tamamen sıfırlamak doğal duyumu bozar; uzak kulakta min %14 ses bırak.
    final left = (0.14 + 0.86 * math.cos(angle)).clamp(0.14, 1.0);
    final right = (0.14 + 0.86 * math.sin(angle)).clamp(0.14, 1.0);
    return (left: left, right: right);
  }

  /// Belirtilen engel yönü, mesafesi ve aciliyet seviyesi için 16-bit Stereo WAV
  /// (`Uint8List`) sonar darbesi üretir.
  Uint8List synthesizeSonarWav({
    required double azimuth,
    required int distanceCm,
    required AlertUrgency urgency,
    int durationMs = 110,
  }) {
    final effectiveDurationMs = urgency == AlertUrgency.critical ? 95 : durationMs;
    final numFrames = ((sampleRate * effectiveDurationMs) / 1000.0).round();
    final baseFreq = frequencyForDistanceCm(distanceCm);
    final gains = ildGainsForAzimuth(azimuth);
    final itd = itdSamplesForAzimuth(azimuth);
    final leftDelay = itd > 0 ? itd : 0;
    final rightDelay = itd < 0 ? -itd : 0;

    // Mesafeye bağlı ses yüksekliği (uzak nesneler yumuşak, kritik nesneler güçlü)
    final proximity = 1.0 - ((distanceCm.clamp(30, 350) - 30) / 320.0);
    final masterAmp = (0.28 + 0.52 * proximity).clamp(0.25, 0.82);

    // Kafa gölgesi (head shadow): Uzak kulağın yüksek frekans harmonikleri hafif bastırılır.
    final leftHarmonicMix = azimuth > 0 ? (1.0 - 0.5 * azimuth.abs()) : 1.0;
    final rightHarmonicMix = azimuth < 0 ? (1.0 - 0.5 * azimuth.abs()) : 1.0;

    final pcmBytes = BytesBuilder(copy: false);
    final dataByteLength = numFrames * 2 * 2; // stereo * 16-bit (2 byte)
    pcmBytes.add(_buildWavHeader(dataByteLength));

    final sampleData = ByteData(dataByteLength);
    var offset = 0;

    for (var n = 0; n < numFrames; n++) {
      final leftSample = _sampleWave(
        n - leftDelay,
        numFrames,
        baseFreq,
        urgency,
        leftHarmonicMix,
      ) * gains.left * masterAmp;

      final rightSample = _sampleWave(
        n - rightDelay,
        numFrames,
        baseFreq,
        urgency,
        rightHarmonicMix,
      ) * gains.right * masterAmp;

      final leftInt16 = (leftSample * 32767.0).round().clamp(-32767, 32767);
      final rightInt16 = (rightSample * 32767.0).round().clamp(-32767, 32767);

      sampleData.setInt16(offset, leftInt16, Endian.little);
      offset += 2;
      sampleData.setInt16(offset, rightInt16, Endian.little);
      offset += 2;
    }

    pcmBytes.add(sampleData.buffer.asUint8List());
    return pcmBytes.toBytes();
  }

  /// Kulaklık takılı değilken hoparlörde kullanılabilecek sade acil bip sesi.
  Uint8List synthesizeSimpleBeepWav({
    double frequencyHz = 1100.0,
    int durationMs = 90,
    double amplitude = 0.55,
  }) {
    final numFrames = ((sampleRate * durationMs) / 1000.0).round();
    final dataByteLength = numFrames * 4;
    final out = BytesBuilder(copy: false);
    out.add(_buildWavHeader(dataByteLength));

    final sampleData = ByteData(dataByteLength);
    var offset = 0;
    for (var n = 0; n < numFrames; n++) {
      final env = 0.5 * (1.0 - math.cos((2.0 * math.pi * n) / (numFrames - 1)));
      final t = n / sampleRate;
      final value = math.sin(2.0 * math.pi * frequencyHz * t) * env * amplitude;
      final s16 = (value * 32767.0).round().clamp(-32767, 32767);
      sampleData.setInt16(offset, s16, Endian.little);
      offset += 2;
      sampleData.setInt16(offset, s16, Endian.little);
      offset += 2;
    }

    out.add(sampleData.buffer.asUint8List());
    return out.toBytes();
  }

  /// Telefon yere düştüğünde görme engelli kullanıcının ses yönünü takip ederek
  /// cihazı kolayca bulmasını sağlayan yüksek ve ayırt edici çift tonlu bulucu sinyal.
  Uint8List synthesizeDropBeaconWav({int durationMs = 520}) {
    final numFrames = ((sampleRate * durationMs) / 1000.0).round();
    final dataByteLength = numFrames * 4;
    final out = BytesBuilder(copy: false);
    out.add(_buildWavHeader(dataByteLength));

    final sampleData = ByteData(dataByteLength);
    var offset = 0;
    final half = numFrames ~/ 2;
    for (var n = 0; n < numFrames; n++) {
      final isSecondHalf = n >= half;
      final localN = isSecondHalf ? (n - half) : n;
      final segLen = isSecondHalf ? (numFrames - half) : half;
      final env = 0.5 * (1.0 - math.cos((2.0 * math.pi * localN) / (segLen - 1)));
      final freq = isSecondHalf ? 1760.0 : 1175.0;
      final t = n / sampleRate;
      final wave = (math.sin(2.0 * math.pi * freq * t) * 0.72 +
              math.sin(2.0 * math.pi * (freq * 2.0) * t) * 0.28) *
          env *
          0.92;
      final s16 = (wave * 32767.0).round().clamp(-32767, 32767);
      sampleData.setInt16(offset, s16, Endian.little);
      offset += 2;
      sampleData.setInt16(offset, s16, Endian.little);
      offset += 2;
    }

    out.add(sampleData.buffer.asUint8List());
    return out.toBytes();
  }

  /// Earcon'un nota dizisi (`hz == 0` sessiz aralık demektir).
  List<({double hz, int ms})> earconTones(Earcon earcon) {
    switch (earcon) {
      case Earcon.listenStart:
        return const [(hz: 660.0, ms: 60), (hz: 990.0, ms: 70)];
      case Earcon.listenStop:
        return const [(hz: 990.0, ms: 60), (hz: 660.0, ms: 70)];
      case Earcon.speechFallback:
        return const [(hz: 880.0, ms: 150)];
      case Earcon.speechFallbackCritical:
        return const [
          (hz: 1450.0, ms: 70),
          (hz: 0.0, ms: 50),
          (hz: 1450.0, ms: 70),
          (hz: 0.0, ms: 50),
          (hz: 1450.0, ms: 70),
        ];
      case Earcon.modeFreeWalk:
        return _modeMotif(1);
      case Earcon.modeLostItem:
        return _modeMotif(2);
      case Earcon.modeMoney:
        return _modeMotif(3);
      case Earcon.modeMarket:
        return _modeMotif(4);
      case Earcon.modeReminder:
        return _modeMotif(5);
      case Earcon.error:
        return const [(hz: 440.0, ms: 110), (hz: 0.0, ms: 30), (hz: 311.0, ms: 170)];
      case Earcon.allergen:
        return const [(hz: 1480.0, ms: 130), (hz: 740.0, ms: 130), (hz: 1480.0, ms: 130), (hz: 740.0, ms: 220)];
    }
  }

  // Mod motifi: nota sayısı = mod sırası + 1, her nota bir öncekinden tiz (do-mi-sol-do-mi).
  static const List<double> _modeScale = <double>[
    523.25, 659.25, 783.99, 1046.5, 1318.51,
  ];

  List<({double hz, int ms})> _modeMotif(int notes) {
    final tones = <({double hz, int ms})>[];
    for (var i = 0; i < notes; i++) {
      // 5 notalı motif de 0,4 saniyeyi geçmesin diye notaları kısadır.
      if (i > 0) tones.add((hz: 0.0, ms: notes > 4 ? 25 : 30));
      tones.add((hz: _modeScale[i], ms: notes > 4 ? 55 : 70));
    }
    return tones;
  }

  /// Earcon'un toplam çalma süresi.
  Duration earconDuration(Earcon earcon) {
    final totalMs =
        earconTones(earcon).fold<int>(0, (sum, tone) => sum + tone.ms);
    return Duration(milliseconds: totalMs);
  }

  /// Earcon için 16-bit stereo WAV üretir. Her nota kendi Hann zarfıyla
  /// başlayıp bittiği için notalar arasında çıtırtı olmaz.
  Uint8List synthesizeEarconWav(Earcon earcon, {double amplitude = 0.6}) {
    final tones = earconTones(earcon);
    final frameCounts = [
      for (final tone in tones) ((sampleRate * tone.ms) / 1000.0).round(),
    ];
    final numFrames = frameCounts.fold<int>(0, (sum, n) => sum + n);
    final dataByteLength = numFrames * 4;
    final out = BytesBuilder(copy: false);
    out.add(_buildWavHeader(dataByteLength));

    final sampleData = ByteData(dataByteLength);
    var offset = 0;
    for (var i = 0; i < tones.length; i++) {
      final hz = tones[i].hz;
      final segFrames = frameCounts[i];
      for (var n = 0; n < segFrames; n++) {
        var value = 0.0;
        if (hz > 0 && segFrames > 1) {
          final env = 0.5 * (1.0 - math.cos((2.0 * math.pi * n) / (segFrames - 1)));
          final t = n / sampleRate;
          value = math.sin(2.0 * math.pi * hz * t) * env * amplitude;
        }
        final s16 = (value * 32767.0).round().clamp(-32767, 32767);
        sampleData.setInt16(offset, s16, Endian.little);
        offset += 2;
        sampleData.setInt16(offset, s16, Endian.little);
        offset += 2;
      }
    }

    out.add(sampleData.buffer.asUint8List());
    return out.toBytes();
  }

  double _sampleWave(
    int index,
    int totalFrames,
    double baseFreq,
    AlertUrgency urgency,
    double harmonicScale,
  ) {
    if (index < 0 || index >= totalFrames) return 0.0;
    // Hann penceresi: başlangıç ve bitişte sıfır geçişi sağlayarak klik/çıtırtıyı yok eder.
    final envelope =
        0.5 * (1.0 - math.cos((2.0 * math.pi * index) / (totalFrames - 1)));
    final t = index / sampleRate;

    final fundamental = math.sin(2.0 * math.pi * baseFreq * t);
    final secondHarmonic =
        math.sin(2.0 * math.pi * (baseFreq * 2.0) * t) * 0.22 * harmonicScale;

    if (urgency == AlertUrgency.critical) {
      // Kritik mesafede dikkat çekici 3. harmonik dokunuşu
      final thirdHarmonic =
          math.sin(2.0 * math.pi * (baseFreq * 2.5) * t) * 0.14 * harmonicScale;
      return ((fundamental * 0.72 + secondHarmonic + thirdHarmonic) * envelope)
          .clamp(-1.0, 1.0);
    }

    return ((fundamental * 0.80 + secondHarmonic) * envelope).clamp(-1.0, 1.0);
  }

  Uint8List _buildWavHeader(int dataByteLength) {
    final header = ByteData(44);
    const numChannels = 2;
    const bitsPerSample = 16;
    final byteRate = sampleRate * numChannels * (bitsPerSample ~/ 8);
    const blockAlign = numChannels * (bitsPerSample ~/ 8);

    // "RIFF"
    header.setUint8(0, 0x52);
    header.setUint8(1, 0x49);
    header.setUint8(2, 0x46);
    header.setUint8(3, 0x46);
    header.setUint32(4, 36 + dataByteLength, Endian.little);
    // "WAVE"
    header.setUint8(8, 0x57);
    header.setUint8(9, 0x41);
    header.setUint8(10, 0x56);
    header.setUint8(11, 0x45);
    // "fmt "
    header.setUint8(12, 0x66);
    header.setUint8(13, 0x6D);
    header.setUint8(14, 0x74);
    header.setUint8(15, 0x20);
    header.setUint32(16, 16, Endian.little); // PCM alt başlık boyutu
    header.setUint16(20, 1, Endian.little); // PCM format = 1
    header.setUint16(22, numChannels, Endian.little);
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, byteRate, Endian.little);
    header.setUint16(32, blockAlign, Endian.little);
    header.setUint16(34, bitsPerSample, Endian.little);
    // "data"
    header.setUint8(36, 0x64);
    header.setUint8(37, 0x61);
    header.setUint8(38, 0x74);
    header.setUint8(39, 0x61);
    header.setUint32(40, dataByteLength, Endian.little);

    return header.buffer.asUint8List();
  }
}
