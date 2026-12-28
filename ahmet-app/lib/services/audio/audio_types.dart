/// Ses hattı genelinde paylaşılan küçük tipler.
library;

/// Bas-Konuş dinleme oturumunun nasıl bittiği.
///
/// Her oturum bu nedenlerden **yalnızca biriyle ve yalnızca bir kez** biter;
/// mikrofon kilidi de tam bu noktada açılır.
enum ListeningEndReason {
  /// Anlamlı bir metin tanındı.
  result,

  /// Dinleme çalıştı ama konuşma algılanmadı (sessizlik, `error_no_match`).
  noSpeech,

  /// Konuşma tanıma motoru hata verdi.
  error,

  /// Kullanıcı dinlemeyi kendisi bitirdi ve hiçbir şey söylemedi.
  cancelled,

  /// Motor hiçbir bitiş olayı göndermedi; emniyet zamanlayıcısı devreye girdi.
  timeout,

  /// Mikrofon veya konuşma tanıma hiç başlatılamadı.
  startFailed,

  /// Telefon Türkçeyi kendi içinde tanıyamıyor, internete izin verilmedi.
  onDeviceUnavailable,

  /// İnternetli tanıma seçili ama bağlantı yok.
  networkUnavailable,

  /// Mikrofon izni verilmemiş.
  microphoneDenied,
}

/// TTS motoruna verilen konuşma isteğinin sonucu.
enum SpeakOutcome {
  /// Metin TTS motoruna iletildi.
  started,

  /// Başka bir konuşma veya dinleme sürdüğü için atlandı.
  skippedBusy,

  /// TTS motoru yok veya metni kabul etmedi; yedek bip + titreşim gerekir.
  unavailable,
}
