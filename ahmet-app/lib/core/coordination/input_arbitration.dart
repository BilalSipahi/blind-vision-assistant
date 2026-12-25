/// Kullanıcının ekrana bakmadan yapabildiği her giriş.
enum InputGesture {
  tap,
  doubleTap,
  tripleTap,
  longPress,
  swipeLeft,
  swipeRight,
  swipeUp,
  swipeDown,

  /// Ses kısma / kulaklık tuşu (ileride şakak düğmesi).
  keyShort,
  keyLong,

  /// Ses açma tuşu.
  keySecondary,
}

enum InputAction {
  nextMode,
  previousMode,
  modeSummary,
  torch,
  pushToTalk,
  nextSubFunction,
  previousSubFunction,
  whereAmI,
  toggleMute,

  /// Süren işi durdurur: konuşma, arama, sayma.
  stopActive,
}

/// Bütün girişlerin tek haritası.
///
/// Yatay kaydırma, çift dokunma ve tuşlar her modda aynıdır; hiçbir mod
/// değiştiremez. Dikey kaydırma, alt işlevi olan modlarda (Para, Market) alt
/// işlevi değiştirir; ötekilerde konum ve susturma için kalır.
abstract final class InputArbitration {
  static InputAction resolve(InputGesture gesture, {required bool hasSubFunctions}) => switch (gesture) {
        InputGesture.tap || InputGesture.swipeLeft => InputAction.nextMode,
        InputGesture.swipeRight => InputAction.previousMode,
        InputGesture.doubleTap || InputGesture.keySecondary => InputAction.modeSummary,
        InputGesture.tripleTap => InputAction.torch,
        InputGesture.longPress || InputGesture.keyShort => InputAction.pushToTalk,
        InputGesture.keyLong => InputAction.stopActive,
        InputGesture.swipeUp => hasSubFunctions ? InputAction.nextSubFunction : InputAction.whereAmI,
        InputGesture.swipeDown => hasSubFunctions ? InputAction.previousSubFunction : InputAction.toggleMute,
      };
}
