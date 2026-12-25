/* Görme engelliler için sesli yönlendirme (tr-TR). Ekrana bakmadan kullanılacak her bilgi buradan geçer. */
window.Ses = (() => {
  "use strict";

  const live = document.getElementById("liveRegion");
  const synth = window.speechSynthesis || null;
  let on = true;
  try { on = localStorage.getItem("ses") !== "kapali"; } catch { /* gizli sekme */ }
  let last = "";
  let lastHint = "";
  let lastHintTs = -1e9;
  let busyUntil = 0;

  function trVoice() {
    return synth ? synth.getVoices().find((v) => /^tr\b/i.test(v.lang.replace("_", "-"))) || null : null;
  }

  // urgent: süren konuşmayı keser. remember: "Tekrar oku" bunu okur.
  function say(text, { urgent = true, remember = true } = {}) {
    if (!text) return;
    if (remember) last = text;
    if (!on || !synth) {
      // Ses kapalıysa TalkBack okusun; ses açıkken yazılmaz ki iki ses üst üste binmesin
      live.textContent = "";
      setTimeout(() => { live.textContent = text; }, 60);
      return;
    }
    if (urgent) synth.cancel();
    const u = new SpeechSynthesisUtterance(text);
    u.lang = "tr-TR";
    const v = trVoice();
    if (v) u.voice = v;
    busyUntil = performance.now() + 1200 + text.length * 75;
    u.onend = () => { busyUntil = performance.now() + 700; };
    synth.speak(u);
  }

  // Yönlendirme ipucu: sonucu asla kesmez, aynı ipucu sık tekrarlanmaz
  function hint(text, repeatMs = 12000) {
    const now = performance.now();
    if (now < busyUntil || now - lastHintTs < 5000) return false;
    if (text === lastHint && now - lastHintTs < repeatMs) return false;
    lastHint = text;
    lastHintTs = now;
    say(text, { urgent: false, remember: false });
    return true;
  }

  function money(tl) {
    const kr = Math.round(Number(tl || 0) * 100);
    const lira = Math.floor(kr / 100);
    const rest = kr % 100;
    if (!lira && !rest) return "0 lira";
    return [lira ? `${lira} lira` : "", rest ? `${rest} kuruş` : ""].filter(Boolean).join(" ");
  }

  // {"100TL":1,"50kr":2} -> "1 adet 100 lira, 2 adet 50 kuruş" (büyükten küçüğe)
  function describe(counts) {
    const value = (c) => (c.endsWith("kr") ? parseInt(c, 10) / 100 : parseInt(c, 10));
    return Object.entries(counts || {})
      .filter(([, n]) => n > 0)
      .sort((a, b) => value(b[0]) - value(a[0]))
      .map(([c, n]) => `${n} adet ${money(value(c))}`)
      .join(", ");
  }

  function setOn(v) {
    on = v;
    try { localStorage.setItem("ses", v ? "acik" : "kapali"); } catch { /* gizli sekme */ }
    if (!v && synth) synth.cancel();
  }

  function vibrate(pattern) {
    if (navigator.vibrate) navigator.vibrate(pattern);
  }

  return {
    say, hint, money, describe, setOn, vibrate,
    repeat: () => say(last || "Henüz sayılmış para yok."),
    isOn: () => on,
    hasTurkish: () => Boolean(trVoice()),
    supported: Boolean(synth),
  };
})();
