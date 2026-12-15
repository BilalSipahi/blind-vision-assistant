(() => {
  "use strict";

  // DOM elemanları
  const video = document.getElementById("cameraVideo");
  const canvas = document.getElementById("overlayCanvas");
  const ctx = canvas.getContext("2d");
  const serverPreviewImg = document.getElementById("serverPreviewImg");
  const stage = document.getElementById("stage");

  const startOverlay = document.getElementById("startOverlay");
  const startCamBtn = document.getElementById("startCamBtn");
  const cameraToggleBtn = document.getElementById("cameraToggleBtn");
  const teachBtn = document.getElementById("teachBtn");
  const torchBtn = document.getElementById("torchBtn");
  const photoInput = document.getElementById("photoInput");
  const camErrorHint = document.getElementById("camErrorHint");

  const connDot = document.getElementById("connDot");
  const calStatus = document.getElementById("calStatus");
  const fpsBadge = document.getElementById("fpsBadge");
  const toast = document.getElementById("toast");
  const excelErrBanner = document.getElementById("excelErrBanner");

  const totalValueEl = document.getElementById("totalValue");
  const itemBreakdownEl = document.getElementById("itemBreakdown");
  const lastSavedMetaEl = document.getElementById("lastSavedMeta");
  const chipsRow = document.getElementById("chipsRow");
  const stabMessageEl = document.getElementById("stabMessage");
  const excelCountMetaEl = document.getElementById("excelCountMeta");
  const progressFill = document.getElementById("progressFill");

  const modeBtn = document.getElementById("modeBtn");
  const modeBtnTitle = document.getElementById("modeBtnTitle");
  const calibBtn = document.getElementById("calibBtn");
  const calibBtnSub = document.getElementById("calibBtnSub");
  const viewBtn = document.getElementById("viewBtn");
  const viewBtnTitle = document.getElementById("viewBtnTitle");
  const historyBtn = document.getElementById("historyBtn");
  const historyBtnTitle = document.getElementById("historyBtnTitle");

  const historyDrawer = document.getElementById("historyDrawer");
  const closeDrawerBtn = document.getElementById("closeDrawerBtn");
  const resetSessionBtn = document.getElementById("resetSessionBtn");
  const recordsList = document.getElementById("recordsList");
  const downloadExcelLink = document.getElementById("downloadExcelLink");

  const teachDrawer = document.getElementById("teachDrawer");
  const closeTeachBtn = document.getElementById("closeTeachBtn");
  const teachInfo = document.getElementById("teachInfo");
  const teachButtonsGrid = document.getElementById("teachButtonsGrid");
  const teachProfileCount = document.getElementById("teachProfileCount");
  const clearProfilesBtn = document.getElementById("clearProfilesBtn");

  // Offscreen gönderim kanvası
  const captureCanvas = document.createElement("canvas");
  const captureCtx = captureCanvas.getContext("2d");

  const VIEW_MODES = [
    { key: "ar", label: "AR Kamera" },
    { key: "warped", label: "Kuş Bakışı" },
    { key: "debug", label: "Debug 2x2" },
  ];

  // Uygulama durumu
  let ws = null;
  let stream = null;
  let videoTrack = null;
  let wakeLock = null;
  let torchOn = false;
  let cameraActive = false;
  let inFlight = false;
  let lastSendTs = 0;
  let viewIndex = 0;
  let currentMode = "YOLO";
  let denomMeta = [];
  let latestResult = null;
  let profilesTotal = 0;
  let yoloRefsTotal = 0;
  let teachTarget = null;
  let smoothedFps = 0;
  let lastResultTs = 0;
  let toastTimer = null;

  function showToast(text, kind = "ok", durationMs = 2400) {
    toast.textContent = text;
    toast.className = "toast show" + (kind === "warn" ? " warn" : kind === "err" ? " err" : "");
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(() => {
      toast.classList.remove("show");
    }, durationMs);
  }

  function formatTL(val) {
    return `${Number(val || 0).toFixed(2)} TL`;
  }

  // WebSocket bağlantısı
  function connectWebSocket() {
    const proto = location.protocol === "https:" ? "wss:" : "ws:";
    const wsUrl = `${proto}//${location.host}/ws/stream`;
    ws = new WebSocket(wsUrl);
    ws.binaryType = "arraybuffer";

    ws.onopen = () => {
      connDot.className = "conn-dot online";
      calStatus.textContent = "Bağlandı — kamera bekleniyor";
      sendCommand({ cmd: "set_view", view: VIEW_MODES[viewIndex].key });
      if (cameraActive) {
        inFlight = false;
        scheduleNextFrame();
      }
    };

    ws.onclose = () => {
      connDot.className = "conn-dot offline";
      calStatus.textContent = "Bağlantı koptu, yeniden bağlanılıyor...";
      inFlight = false;
      setTimeout(connectWebSocket, 1500);
    };

    ws.onerror = () => {
      connDot.className = "conn-dot offline";
    };

    ws.onmessage = (evt) => {
      let data;
      try {
        data = JSON.parse(evt.data);
      } catch {
        return;
      }

      if (data.type === "init") {
        denomMeta = data.denominations || [];
        updateModeUI(data.mode || "YOLO");
        updateExcelCounts(data.total_saved_records || 0, data.pending_count || 0, data.last_error || "");
        updateProfileCount((data.profiles && data.profiles.total) || 0, (data.yolo_refs && data.yolo_refs.total) || 0);
        return;
      }

      if (data.type === "command_result") {
        if (data.mode) updateModeUI(data.mode);
        if (data.profiles || data.yolo_refs) {
          updateProfileCount(
            data.profiles ? data.profiles.total : profilesTotal,
            data.yolo_refs ? data.yolo_refs.total : yoloRefsTotal
          );
        }
        if (data.message) {
          showToast(data.message, data.ok ? "ok" : "err", 2800);
        }
        return;
      }

      if (data.type === "frame_result") {
        inFlight = false;
        const now = performance.now();
        if (lastResultTs > 0) {
          const instFps = 1000 / Math.max(1, now - lastResultTs);
          smoothedFps = smoothedFps ? smoothedFps * 0.8 + instFps * 0.2 : instFps;
        }
        lastResultTs = now;
        fpsBadge.textContent = `${smoothedFps.toFixed(1)} FPS`;

        latestResult = data;
        applyFrameResult(data);
        if (cameraActive) {
          scheduleNextFrame();
        }
      }
    };
  }

  function sendCommand(payload) {
    if (ws && ws.readyState === WebSocket.OPEN) {
      ws.send(JSON.stringify(payload));
    }
  }

  function updateModeUI(mode) {
    currentMode = mode;
    teachBtn.style.display = "inline-block";
    if (mode === "YOLO") {
      modeBtnTitle.textContent = "Mod: AI (YOLO)";
      calibBtnSub.textContent = "Otomatik";
      calibBtn.classList.remove("accent");
    } else if (mode === "A4") {
      modeBtnTitle.textContent = "Mod: A4";
      calibBtnSub.textContent = "A4 İnce Ayar";
      calibBtn.classList.remove("accent");
    } else {
      modeBtnTitle.textContent = "Mod: 1 TL Ref";
      calibBtnSub.textContent = "Ref Kalibre";
      calibBtn.classList.add("accent");
    }
    updateProfileCount(profilesTotal, yoloRefsTotal);
  }

  function updateProfileCount(total, yTotal = yoloRefsTotal) {
    profilesTotal = total || 0;
    yoloRefsTotal = yTotal || 0;
    if (currentMode === "YOLO") {
      teachBtn.textContent = yoloRefsTotal > 0 ? `5 TL Öğret (${yoloRefsTotal})` : "5 TL Öğret";
      teachProfileCount.textContent = `Öğretilen 5 TL / 1 TL deseni: ${yoloRefsTotal}`;
    } else {
      teachBtn.textContent = profilesTotal > 0 ? `Öğret (${profilesTotal})` : "Öğret";
      teachProfileCount.textContent = `Öğretilmiş profil: ${profilesTotal}`;
    }
  }

  function updateExcelCounts(totalSaved, pending, errText) {
    historyBtnTitle.textContent = `Excel (${totalSaved})`;
    excelCountMetaEl.textContent = pending > 0
      ? `Excel: ${totalSaved} (+${pending} kuyruk)`
      : `Excel: ${totalSaved} kayıt`;
    if (errText) {
      excelErrBanner.textContent = errText;
      excelErrBanner.classList.add("show");
    } else {
      excelErrBanner.classList.remove("show");
    }
  }

  function applyFrameResult(data) {
    updateModeUI(data.mode);
    calStatus.textContent = data.cal_status || "";

    totalValueEl.textContent = formatTL(data.total_tl);
    itemBreakdownEl.textContent = `${data.total_banknotes || 0} banknot · ${data.total_coins || 0} madeni`;

    // Aktif kupür çipleri
    const counts = data.counts || {};
    const activeHtml = [];
    for (const d of denomMeta) {
      const cnt = counts[d.code] || 0;
      if (cnt > 0) {
        const dotClass = d.kind === "banknote" ? "chip-dot rect" : "chip-dot";
        activeHtml.push(
          `<span class="denom-chip"><span class="${dotClass}" style="background:${d.color}"></span>${d.label} ×${cnt}</span>`
        );
      }
    }
    chipsRow.innerHTML = activeHtml.length
      ? activeHtml.join("")
      : `<span class="denom-chip empty">Düzlemde para bekleniyor (5 kr – 200 TL)</span>`;

    // Stabilite & otomatik Excel kaydı
    const stab = data.stability || {};
    stabMessageEl.textContent = stab.message || "";
    stabMessageEl.className =
      "stability-msg" +
      (stab.state === "LOGGED" || stab.state === "LOCKED" ? " logged" : stab.state === "MOVING" ? " moving" : "");

    const pct = Math.max(0, Math.min(100, Math.round((stab.progress || 0) * 100)));
    progressFill.style.width = `${pct}%`;
    progressFill.className =
      "progress-fill" +
      (stab.state === "LOGGED" || stab.state === "LOCKED" ? " logged" : stab.state === "MOVING" ? " moving" : "");

    const ex = data.excel || {};
    updateExcelCounts(ex.total_saved || 0, ex.pending || 0, ex.error || "");
    if (typeof data.profiles_total === "number" || typeof data.yolo_refs_total === "number") {
      updateProfileCount(
        typeof data.profiles_total === "number" ? data.profiles_total : profilesTotal,
        typeof data.yolo_refs_total === "number" ? data.yolo_refs_total : yoloRefsTotal
      );
    }
    if (ex.last) {
      lastSavedMetaEl.textContent = `Son: ${ex.last.time} → ${formatTL(ex.last.total_tl)}`;
    }

    if (data.logged_event) {
      if (navigator.vibrate) {
        navigator.vibrate([90, 45, 90]);
      }
      if (data.logged_written) {
        showToast(`Excel'e Kaydedildi: ${formatTL(data.total_tl)}`, "ok", 2600);
      } else {
        showToast("Excel PC'de açık! Kuyruğa alındı", "warn", 3000);
      }
    }

    // Görünüm modu (AR overlay veya sunucu önizleme görüntüsü)
    if (data.view_mode !== "ar" && data.preview_b64) {
      serverPreviewImg.src = `data:image/jpeg;base64,${data.preview_b64}`;
      serverPreviewImg.classList.add("visible");
      ctx.clearRect(0, 0, canvas.width, canvas.height);
    } else {
      serverPreviewImg.classList.remove("visible");
      drawArOverlay(data);
    }
  }

  // Video'nun object-fit: contain içinde çizildiği tam piksel dikdörtgeni
  function getVideoRenderRect() {
    const sw = stage.clientWidth;
    const sh = stage.clientHeight;
    const vw = video.videoWidth || sw;
    const vh = video.videoHeight || sh;
    const scale = Math.min(sw / vw, sh / vh);
    const dw = vw * scale;
    const dh = vh * scale;
    return {
      x: (sw - dw) / 2,
      y: (sh - dh) / 2,
      w: dw,
      h: dh,
    };
  }

  function drawArOverlay(data) {
    const dpr = window.devicePixelRatio || 1;
    const sw = stage.clientWidth;
    const sh = stage.clientHeight;
    if (canvas.width !== Math.round(sw * dpr) || canvas.height !== Math.round(sh * dpr)) {
      canvas.width = Math.round(sw * dpr);
      canvas.height = Math.round(sh * dpr);
    }
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, sw, sh);

    if (!cameraActive || !data) return;
    const r = getVideoRenderRect();
    const toPx = (pt) => [r.x + pt[0] * r.w, r.y + pt[1] * r.h];

    // 1. A4 kağıt yeşil çerçevesi
    if (data.quad && data.quad.length === 4) {
      ctx.save();
      ctx.beginPath();
      data.quad.forEach((pt, idx) => {
        const [px, py] = toPx(pt);
        if (idx === 0) ctx.moveTo(px, py);
        else ctx.lineTo(px, py);
      });
      ctx.closePath();
      ctx.strokeStyle = "rgba(74, 222, 128, 0.9)";
      ctx.lineWidth = 2.5;
      ctx.stroke();
      ctx.restore();
    }

    const isYolo = data.mode === "YOLO";
    // 2. Banknot kutuları
    for (const note of data.banknotes || []) {
      const subText = isYolo
        ? `%${Math.round((note.confidence || 0) * 100)}`
        : `${note.length_mm}×${note.width_mm}mm`;
      drawPolygonAndLabel(
        note.polygon,
        note.center,
        note.unknown ? "?" : note.label,
        subText,
        note.color,
        true,
        toPx,
        Boolean(note.unknown)
      );
    }

    // 3. Madeni para çember çokgenleri
    for (const coin of data.coins || []) {
      const subText = isYolo
        ? `%${Math.round((coin.confidence || 0) * 100)}`
        : `${coin.diameter_mm}mm`;
      drawPolygonAndLabel(
        coin.polygon,
        coin.center,
        coin.unknown ? "?" : coin.label,
        subText,
        coin.color,
        false,
        toPx,
        Boolean(coin.unknown)
      );
    }
  }

  function drawPolygonAndLabel(poly, center, title, sub, color, isBanknote, toPx, isDashed = false) {
    if (!poly || poly.length < 3) return;
    ctx.save();
    ctx.beginPath();
    poly.forEach((pt, idx) => {
      const [px, py] = toPx(pt);
      if (idx === 0) ctx.moveTo(px, py);
      else ctx.lineTo(px, py);
    });
    ctx.closePath();
    ctx.fillStyle = isBanknote ? `${color}28` : `${color}18`;
    ctx.fill();
    if (isDashed) ctx.setLineDash([5, 4]);
    ctx.strokeStyle = color;
    ctx.lineWidth = isBanknote ? 3 : 2.2;
    ctx.stroke();
    ctx.setLineDash([]);

    // Etiket kutusu
    const [cx, cy] = toPx(center);
    ctx.font = isBanknote ? "700 14px system-ui, sans-serif" : "700 12px system-ui, sans-serif";
    const tw = ctx.measureText(title).width;
    ctx.font = "500 10px system-ui, sans-serif";
    const sw = ctx.measureText(sub).width;
    const bw = Math.max(tw, sw) + 14;
    const bh = isBanknote ? 34 : 30;
    const bx = Math.max(4, Math.min(stage.clientWidth - bw - 4, cx - bw / 2));
    const by = Math.max(4, Math.min(stage.clientHeight - bh - 4, cy - bh / 2));

    ctx.fillStyle = "rgba(15, 23, 42, 0.84)";
    ctx.beginPath();
    if (typeof ctx.roundRect === "function") {
      ctx.roundRect(bx, by, bw, bh, 7);
    } else {
      ctx.rect(bx, by, bw, bh);
    }
    ctx.fill();
    ctx.strokeStyle = color;
    ctx.lineWidth = 1.4;
    ctx.stroke();

    ctx.fillStyle = color;
    ctx.textAlign = "center";
    ctx.textBaseline = "top";
    ctx.font = isBanknote ? "700 14px system-ui, sans-serif" : "700 12px system-ui, sans-serif";
    ctx.fillText(title, bx + bw / 2, by + 3);

    ctx.fillStyle = "#e2e8f0";
    ctx.font = "500 10px system-ui, sans-serif";
    ctx.fillText(sub, bx + bw / 2, by + (isBanknote ? 19 : 17));
    ctx.restore();
  }

  // Kamera başlatma (Android arka kamera)
  async function startCamera() {
    camErrorHint.style.display = "none";
    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
      camErrorHint.textContent =
        "Tarayıcı kameraya erişemedi. Adresin 'https://' ile açıldığından emin olun veya 'Tek Fotoğraf Çek' seçeneğini kullanın.";
      camErrorHint.style.display = "block";
      return;
    }

    try {
      stream = await navigator.mediaDevices.getUserMedia({
        audio: false,
        video: {
          facingMode: { ideal: "environment" },
          width: { ideal: 1280 },
          height: { ideal: 720 },
        },
      });

      video.srcObject = stream;
      await video.play();

      videoTrack = stream.getVideoTracks()[0] || null;
      setupTorchButton();
      requestWakeLock();

      cameraActive = true;
      startOverlay.classList.add("hidden");
      cameraToggleBtn.textContent = "Durdur";
      inFlight = false;
      scheduleNextFrame();
    } catch (err) {
      camErrorHint.textContent = `Kamera açılamadı: ${err.message || err}. Kamera iznini verip tekrar deneyin.`;
      camErrorHint.style.display = "block";
    }
  }

  function stopCamera() {
    cameraActive = false;
    inFlight = false;
    torchOn = false;
    torchBtn.classList.remove("active");
    if (stream) {
      stream.getTracks().forEach((t) => t.stop());
      stream = null;
      videoTrack = null;
    }
    video.srcObject = null;
    if (wakeLock) {
      wakeLock.release().catch(() => {});
      wakeLock = null;
    }
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    serverPreviewImg.classList.remove("visible");
    startOverlay.classList.remove("hidden");
    cameraToggleBtn.textContent = "Başlat";
  }

  function setupTorchButton() {
    if (!videoTrack || typeof videoTrack.getCapabilities !== "function") {
      torchBtn.style.display = "none";
      return;
    }
    const caps = videoTrack.getCapabilities();
    torchBtn.style.display = caps && caps.torch ? "inline-block" : "none";
  }

  async function toggleTorch() {
    if (!videoTrack) return;
    try {
      torchOn = !torchOn;
      await videoTrack.applyConstraints({ advanced: [{ torch: torchOn }] });
      torchBtn.classList.toggle("active", torchOn);
    } catch {
      torchOn = false;
      torchBtn.classList.remove("active");
      showToast("Bu cihazda fener kontrolü desteklenmiyor", "warn");
    }
  }

  async function requestWakeLock() {
    if ("wakeLock" in navigator) {
      try {
        wakeLock = await navigator.wakeLock.request("screen");
      } catch {
        // Sessizce geç
      }
    }
  }

  // Geri basınçlı (backpressure) gecikmesiz kare gönderim döngüsü
  function scheduleNextFrame() {
    if (!cameraActive || !ws || ws.readyState !== WebSocket.OPEN) return;
    if (inFlight) return;
    if (video.readyState < 2 || !video.videoWidth) {
      setTimeout(scheduleNextFrame, 120);
      return;
    }

    const maxDim = 1280;
    const vw = video.videoWidth;
    const vh = video.videoHeight;
    const scale = Math.min(1, maxDim / Math.max(vw, vh));
    const cw = Math.round(vw * scale);
    const ch = Math.round(vh * scale);

    if (captureCanvas.width !== cw || captureCanvas.height !== ch) {
      captureCanvas.width = cw;
      captureCanvas.height = ch;
    }

    captureCtx.drawImage(video, 0, 0, cw, ch);
    inFlight = true;
    lastSendTs = performance.now();

    captureCanvas.toBlob(
      (blob) => {
        if (!blob || !cameraActive || !ws || ws.readyState !== WebSocket.OPEN) {
          inFlight = false;
          return;
        }
        blob.arrayBuffer().then((buf) => {
          if (ws && ws.readyState === WebSocket.OPEN) {
            ws.send(buf);
          } else {
            inFlight = false;
          }
        });
      },
      "image/jpeg",
      0.78
    );
  }

  // Ağ takılırsa 3 sn sonra kilidi açıp akışı sürdür
  setInterval(() => {
    if (cameraActive && inFlight && performance.now() - lastSendTs > 3000) {
      inFlight = false;
      scheduleNextFrame();
    }
  }, 1000);

  // Tek fotoğraf analiz yedek akışı
  async function handlePhotoUpload(file) {
    if (!file) return;
    showToast("Fotoğraf analiz ediliyor...", "ok", 1800);
    try {
      const buf = await file.arrayBuffer();
      const resp = await fetch("/api/analyze-photo?save=true", {
        method: "POST",
        headers: { "Content-Type": file.type || "image/jpeg" },
        body: buf,
      });
      const res = await resp.json();
      if (!res.ok) {
        showToast(res.message || "Analiz başarısız", "err", 3200);
        return;
      }

      startOverlay.classList.add("hidden");
      if (res.preview_b64) {
        serverPreviewImg.src = `data:image/jpeg;base64,${res.preview_b64}`;
        serverPreviewImg.classList.add("visible");
      }
      totalValueEl.textContent = formatTL(res.total_tl);
      itemBreakdownEl.textContent = `${res.total_banknotes} banknot · ${res.total_coins} madeni`;
      updateExcelCounts(res.total_saved || 0, 0, "");
      showToast(res.saved_to_excel ? `Excel'e Kaydedildi: ${formatTL(res.total_tl)}` : res.message, "ok", 3000);
    } catch (err) {
      showToast(`Yükleme hatası: ${err.message}`, "err", 3000);
    } finally {
      photoInput.value = "";
    }
  }

  // Excel geçmişi çekmecesi
  async function openHistoryDrawer() {
    historyDrawer.classList.remove("hidden");
    recordsList.innerHTML = `<p style="color:#94a3b8;text-align:center;">Yükleniyor...</p>`;
    downloadExcelLink.href = `/api/excel/download?t=${Date.now()}`;

    try {
      const resp = await fetch("/api/records?limit=60");
      const data = await resp.json();
      const recs = data.records || [];
      if (!recs.length) {
        recordsList.innerHTML = `<p style="color:#94a3b8;text-align:center;">Henüz Excel kaydı yok. Paraları düzleme koyup 1.5 sn bekleyin.</p>`;
        return;
      }

      const labelMap = {};
      for (const d of denomMeta) labelMap[d.code] = d.label;

      recordsList.innerHTML = recs
        .map((r) => {
          const tags = Object.entries(r.counts || {})
            .filter(([, cnt]) => cnt > 0)
            .reverse()
            .map(([code, cnt]) => `<span class="record-tag">${labelMap[code] || code} ×${cnt}</span>`)
            .join("");
          const pendingTag = r.pending ? ` · <span style="color:#fbbf24">Kuyrukta</span>` : "";
          return `
            <div class="record-card">
              <div class="record-top">
                <span class="record-time">#${r.id} · ${r.date} ${r.time}${pendingTag}</span>
                <span class="record-total">${formatTL(r.total_tl)}</span>
              </div>
              <div class="record-chips">${tags || '<span class="record-tag">Boş</span>'}</div>
            </div>
          `;
        })
        .join("");
    } catch {
      recordsList.innerHTML = `<p style="color:#fca5a5;text-align:center;">Kayıtlar okunamadı.</p>`;
    }
  }

  // Gerçek para öğretme / ekrandan dokunup düzeltme
  const COIN_CHOICES = [
    { code: "5kr", label: "5 kr" },
    { code: "10kr", label: "10 kr" },
    { code: "25kr", label: "25 kr" },
    { code: "50kr", label: "50 kr" },
    { code: "1TL", label: "1 TL" },
    { code: "5TL", label: "5 TL" },
  ];
  const BANKNOTE_CHOICES = [
    { code: "5TL", label: "5 TL" },
    { code: "10TL", label: "10 TL" },
    { code: "20TL", label: "20 TL" },
    { code: "50TL", label: "50 TL" },
    { code: "100TL", label: "100 TL" },
    { code: "200TL", label: "200 TL" },
  ];

  function openTeachModal(target) {
    if (!cameraActive || !latestResult) {
      showToast("Önce kamerayı başlatıp parayı kadraja alın", "warn");
      return;
    }

    let chosen = target;
    if (!chosen) {
      const coins = latestResult.coins || [];
      const notes = latestResult.banknotes || [];
      if (coins.length > 0) {
        const c = coins[0];
        chosen = {
          kind: "coin",
          index: c.index ?? 0,
          currentLabel: c.unknown ? "Tanınamadı (?)" : c.label,
          dimsText: `${c.diameter_mm} mm`,
        };
      } else if (notes.length > 0) {
        const n = notes[0];
        chosen = {
          kind: "banknote",
          index: n.index ?? 0,
          currentLabel: n.unknown ? "Tanınamadı (?)" : n.label,
          dimsText: `${n.length_mm}×${n.width_mm} mm`,
        };
      } else {
        showToast("Düzlemde algılanan para yok! Parayı kağıda koyun", "warn", 2800);
        return;
      }
    }

    teachTarget = chosen;
    const isCoin = chosen.kind === "coin";

    if (currentMode === "YOLO") {
      teachInfo.innerHTML =
        `Seçilen madeni para: <b>${chosen.currentLabel}</b> (${chosen.dimsText}). ` +
        `Demir <b>5 TL</b>'nin yazı ve tura yüzünü 1'er kez (isteğe bağlı <b>1 TL</b> ile) öğrettiğinizde ` +
        `masada tek başına dursa bile her açıdan anında tanınır:`;
      teachButtonsGrid.innerHTML = [
        { code: "5TL", label: "Demir 5 TL", cls: "highlight" },
        { code: "1TL", label: "1 TL", cls: "" },
      ]
        .map(
          (ch) =>
            `<button class="teach-choice-btn ${ch.cls}" style="grid-column: span 3;" data-code="${ch.code}" type="button">${ch.label}</button>`
        )
        .join("");
    } else {
      teachInfo.innerHTML =
        `Seçilen ${isCoin ? "madeni para" : "banknot"}: <b>${chosen.currentLabel}</b> (${chosen.dimsText}). ` +
        `Gerçek değerini seçerek bu paranın profilini (eski/kararmış 1 TL dahil) kalıcı olarak öğretin:`;

      const choices = isCoin ? COIN_CHOICES : BANKNOTE_CHOICES;
      teachButtonsGrid.innerHTML = choices
        .map(
          (ch) =>
            `<button class="teach-choice-btn ${ch.code === "1TL" ? "highlight" : ""}" data-code="${ch.code}" type="button">${ch.label}</button>`
        )
        .join("");
    }

    teachButtonsGrid.querySelectorAll(".teach-choice-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        const code = btn.getAttribute("data-code");
        sendCommand({
          cmd: "teach_item",
          kind: teachTarget.kind,
          index: teachTarget.index,
          code,
        });
        if (navigator.vibrate) navigator.vibrate(60);
        teachDrawer.classList.add("hidden");
      });
    });

    teachDrawer.classList.remove("hidden");
  }

  // Ekrandaki herhangi bir paraya/banknota doğrudan dokunarak düzeltme
  stage.addEventListener("click", (evt) => {
    if (!cameraActive || !latestResult || VIEW_MODES[viewIndex].key !== "ar") return;
    if (!startOverlay.classList.contains("hidden")) return;

    const rectStage = stage.getBoundingClientRect();
    const clickX = evt.clientX - rectStage.left;
    const clickY = evt.clientY - rectStage.top;
    const vr = getVideoRenderRect();

    // En yakın madeni parayı kontrol et (46 px dokunma yarıçapı)
    let best = null;
    let bestDist = 52;
    for (const c of latestResult.coins || []) {
      const cx = vr.x + c.center[0] * vr.w;
      const cy = vr.y + c.center[1] * vr.h;
      const d = Math.hypot(clickX - cx, clickY - cy);
      if (d < bestDist) {
        bestDist = d;
        best = {
          kind: "coin",
          index: c.index ?? 0,
          currentLabel: c.unknown ? "Tanınamadı (?)" : c.label,
          dimsText: `${c.diameter_mm} mm`,
        };
      }
    }

    if (!best) {
      for (const n of latestResult.banknotes || []) {
        const cx = vr.x + n.center[0] * vr.w;
        const cy = vr.y + n.center[1] * vr.h;
        const d = Math.hypot(clickX - cx, clickY - cy);
        if (d < 85) {
          best = {
            kind: "banknote",
            index: n.index ?? 0,
            currentLabel: n.unknown ? "Tanınamadı (?)" : n.label,
            dimsText: `${n.length_mm}×${n.width_mm} mm`,
          };
          break;
        }
      }
    }

    if (best) {
      openTeachModal(best);
    }
  });

  // Olay dinleyicileri
  startCamBtn.addEventListener("click", startCamera);
  cameraToggleBtn.addEventListener("click", () => {
    if (cameraActive) stopCamera();
    else startCamera();
  });
  teachBtn.addEventListener("click", () => openTeachModal(null));
  closeTeachBtn.addEventListener("click", () => teachDrawer.classList.add("hidden"));
  teachDrawer.addEventListener("click", (e) => {
    if (e.target === teachDrawer) teachDrawer.classList.add("hidden");
  });
  clearProfilesBtn.addEventListener("click", () => {
    sendCommand({ cmd: "clear_profiles" });
    teachDrawer.classList.add("hidden");
  });
  torchBtn.addEventListener("click", toggleTorch);
  photoInput.addEventListener("change", (e) => {
    if (e.target.files && e.target.files[0]) {
      handlePhotoUpload(e.target.files[0]);
    }
  });

  modeBtn.addEventListener("click", () => sendCommand({ cmd: "toggle_mode" }));
  calibBtn.addEventListener("click", () => {
    if (!cameraActive) {
      showToast("Önce kamerayı başlatın", "warn");
      return;
    }
    sendCommand({ cmd: "calibrate_1tl" });
  });
  viewBtn.addEventListener("click", () => {
    viewIndex = (viewIndex + 1) % VIEW_MODES.length;
    const vm = VIEW_MODES[viewIndex];
    viewBtnTitle.textContent = vm.label;
    sendCommand({ cmd: "set_view", view: vm.key });
    if (vm.key === "ar") {
      serverPreviewImg.classList.remove("visible");
    }
  });
  historyBtn.addEventListener("click", openHistoryDrawer);
  closeDrawerBtn.addEventListener("click", () => historyDrawer.classList.add("hidden"));
  historyDrawer.addEventListener("click", (e) => {
    if (e.target === historyDrawer) historyDrawer.classList.add("hidden");
  });
  resetSessionBtn.addEventListener("click", () => {
    sendCommand({ cmd: "reset_session" });
    historyDrawer.classList.add("hidden");
  });

  window.addEventListener("resize", () => {
    if (latestResult && VIEW_MODES[viewIndex].key === "ar") {
      drawArOverlay(latestResult);
    }
  });

  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible" && cameraActive) {
      requestWakeLock();
    }
  });

  // Başlangıç
  connectWebSocket();
})();
