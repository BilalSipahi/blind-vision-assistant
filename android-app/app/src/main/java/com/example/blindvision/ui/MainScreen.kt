package com.example.blindvision.ui

import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import com.example.blindvision.camera.ObstacleImageAnalyzer
import com.example.blindvision.decision.NavigationDecision
import com.example.blindvision.decision.NavigationDecisionEngine
import com.example.blindvision.detector.Detection
import com.example.blindvision.detector.ObjectDetectorHelper
import com.example.blindvision.tts.AccessibleTtsManager
import java.util.Locale
import java.util.concurrent.Executors
import kotlin.math.max

@Composable
fun MainScreen(
    hasCameraPermission: Boolean,
    onRequestCameraPermission: () -> Unit,
    detector: ObjectDetectorHelper?,
    crosswalkDetector: ObjectDetectorHelper? = null,
    detectorError: String?,
    decisionEngine: NavigationDecisionEngine,
    ttsManager: AccessibleTtsManager,
    isVoiceListening: Boolean = false,
    isReminderVoiceModeActive: Boolean = false,
    isHandsFreeWakeEnabled: Boolean = false,
    voiceModeSubtitle: String? = null,
    reminderCount: Int = 0,
    isFallDetectionActive: Boolean = false,
    onOpenReminders: () -> Unit = {},
    onOpenSosSettings: () -> Unit = {},
    onTriggerVoiceCommand: () -> Unit = {},
    onLongPressAnywhere: () -> Unit = {}
) {
    if (!hasCameraPermission) {
        CameraPermissionFallback(onRequestCameraPermission = onRequestCameraPermission)
        return
    }

    if (detector == null) {
        DetectorErrorFallback(errorMessage = detectorError ?: "Model yüklenemedi.")
        return
    }

    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val haptic = LocalHapticFeedback.current
    val mainExecutor = remember(context) { ContextCompat.getMainExecutor(context) }

    var detections by remember { mutableStateOf<List<Detection>>(emptyList()) }
    var rankedDecisions by remember { mutableStateOf<List<NavigationDecision>>(emptyList()) }
    var topDecision by remember { mutableStateOf<NavigationDecision?>(null) }
    var sourceWidth by remember { mutableIntStateOf(640) }
    var sourceHeight by remember { mutableIntStateOf(640) }
    var fps by remember { mutableFloatStateOf(0f) }
    var inferenceMs by remember { mutableLongStateOf(0L) }
    var isVoicePaused by remember { mutableStateOf(false) }
    var bannerText by remember { mutableStateOf("Çevre taranıyor...") }
    var cameraError by remember { mutableStateOf<String?>(null) }
    val reminderModeActiveState = androidx.compose.runtime.rememberUpdatedState(isReminderVoiceModeActive)

    val previewView = remember(context) {
        PreviewView(context).apply {
            scaleType = PreviewView.ScaleType.FILL_CENTER
            implementationMode = PreviewView.ImplementationMode.PERFORMANCE
        }
    }

    DisposableEffect(lifecycleOwner, detector, crosswalkDetector, decisionEngine, ttsManager) {
        val analysisExecutor = Executors.newSingleThreadExecutor()
        val cameraProviderFuture = ProcessCameraProvider.getInstance(context)

        val listener = Runnable {
            try {
                val cameraProvider = cameraProviderFuture.get()
                val preview = Preview.Builder().build().also {
                    it.setSurfaceProvider(previewView.surfaceProvider)
                }

                val imageAnalysis = ImageAnalysis.Builder()
                    .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                    .build()

                val analyzer = ObstacleImageAnalyzer(
                    detector = detector,
                    crosswalkDetector = crosswalkDetector,
                    decisionEngine = decisionEngine,
                    onResult = { frame ->
                        mainExecutor.execute {
                            detections = frame.detections
                            rankedDecisions = frame.rankedDecisions
                            topDecision = frame.topDecision
                            sourceWidth = frame.sourceWidth
                            sourceHeight = frame.sourceHeight
                            fps = frame.fps
                            inferenceMs = frame.inferenceTimeMs

                            val primary = frame.topDecision
                            if (primary != null) {
                                bannerText = ttsManager.formatDecisionPhrase(primary)
                                if (!isVoicePaused && !reminderModeActiveState.value) {
                                    ttsManager.announceDecision(primary)
                                }
                            } else {
                                bannerText = "Önünüzde engel görünmüyor"
                            }
                        }
                    },
                    onError = { err ->
                        mainExecutor.execute {
                            cameraError = "Analiz hatası: ${err.localizedMessage}"
                        }
                    }
                )

                imageAnalysis.setAnalyzer(analysisExecutor, analyzer)
                cameraProvider.unbindAll()
                cameraProvider.bindToLifecycle(
                    lifecycleOwner,
                    CameraSelector.DEFAULT_BACK_CAMERA,
                    preview,
                    imageAnalysis
                )
            } catch (e: Exception) {
                cameraError = "Kamera başlatılamadı: ${e.localizedMessage}"
            }
        }

        cameraProviderFuture.addListener(listener, mainExecutor)

        onDispose {
            try {
                cameraProviderFuture.get().unbindAll()
            } catch (_: Exception) {
            }
            analysisExecutor.shutdown()
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .pointerInput(Unit) {
                detectTapGestures(
                    onLongPress = {
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        onLongPressAnywhere()
                    }
                )
            }
    ) {
        // 1. Tam ekran CameraX önizlemesi
        AndroidView(
            factory = { previewView },
            modifier = Modifier.fillMaxSize()
        )

        // 2. Canvas ile tespit kutuları, Türkçe/İngilizce sınıf adı ve güven skoru
        DetectionOverlayCanvas(
            detections = detections,
            topDecision = topDecision,
            sourceWidth = sourceWidth,
            sourceHeight = sourceHeight,
            labelTranslator = ttsManager::translateLabel,
            modifier = Modifier.fillMaxSize()
        )

        // 3. Sol üst köşede jüri demo kaydı için anlık FPS & Çıkarım Süresi (ms) kartı
        TelemetryHudCard(
            fps = fps,
            inferenceMs = inferenceMs,
            detectionCount = detections.size,
            isGpuActive = detector.isGpuDelegateActive,
            modifier = Modifier
                .align(Alignment.TopStart)
                .safeDrawingPadding()
                .padding(14.dp)
        )

        // 3b. Sağ üst köşe: Hatırlatıcı listesi ve Türkçe Sesli Komut butonları
        Column(
            modifier = Modifier
                .align(Alignment.TopEnd)
                .safeDrawingPadding()
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            horizontalAlignment = Alignment.End
        ) {
            Button(
                onClick = {
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                    onOpenReminders()
                },
                modifier = Modifier
                    .height(48.dp)
                    .semantics {
                        contentDescription = "İlaç ve randevu hatırlatıcıları. Şu an $reminderCount aktif hatırlatıcı var."
                    },
                shape = RoundedCornerShape(14.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = Color(0xCC10141A),
                    contentColor = Color(0xFFFFD600)
                ),
                border = BorderStroke(1.5.dp, Color(0xFFFFD600)),
                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp)
            ) {
                Text(
                    text = if (reminderCount > 0) "Hatırlatıcı ($reminderCount)" else "Hatırlatıcı",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.ExtraBold
                )
            }

            Button(
                onClick = {
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                    onTriggerVoiceCommand()
                },
                modifier = Modifier
                    .height(48.dp)
                    .semantics {
                        contentDescription = if (isReminderVoiceModeActive) {
                            "Sesli hatırlatıcı modu açık. Kapatmak için dokunun."
                        } else {
                            "Sesli hatırlatıcı modu. Ekrana uzun basarak, ses kısma tuşuyla veya hatırlatıcı modu diyerek açabilirsiniz."
                        }
                    },
                shape = RoundedCornerShape(14.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = when {
                        isReminderVoiceModeActive -> Color(0xFF00E676)
                        isHandsFreeWakeEnabled -> Color(0xCC0D2A24)
                        else -> Color(0xCC10141A)
                    },
                    contentColor = if (isReminderVoiceModeActive) Color.Black else Color(0xFF00E5FF)
                ),
                border = BorderStroke(
                    1.5.dp,
                    if (isReminderVoiceModeActive) Color.White else Color(0xFF00E5FF)
                ),
                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp)
            ) {
                Text(
                    text = when {
                        isReminderVoiceModeActive && isVoiceListening -> "Dinliyorum..."
                        isReminderVoiceModeActive -> "Hatırlatıcı Modu"
                        isHandsFreeWakeEnabled -> "Sesli Mod Hazır"
                        else -> "Sesli Komut"
                    },
                    fontSize = 13.sp,
                    fontWeight = FontWeight.ExtraBold
                )
            }

            Button(
                onClick = {
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                    onOpenSosSettings()
                },
                modifier = Modifier
                    .height(44.dp)
                    .semantics {
                        contentDescription = if (isFallDetectionActive) {
                            "Acil durum SOS ayarları. Düşme algılama aktif."
                        } else {
                            "Acil durum SOS ayarları."
                        }
                    },
                shape = RoundedCornerShape(14.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = Color(0xCC2A0B0B),
                    contentColor = Color(0xFFFF5252)
                ),
                border = BorderStroke(1.5.dp, Color(0xFFFF5252)),
                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp)
            ) {
                Text(
                    text = if (isFallDetectionActive) "SOS • Düşme Açık" else "SOS Ayarları",
                    fontSize = 12.sp,
                    fontWeight = FontWeight.ExtraBold
                )
            }
        }

        // 3c. Sesli Hatırlatıcı Modu aktifken ekran ortasında yüksek kontrastlı bilgi kartı
        if (isReminderVoiceModeActive) {
            Surface(
                modifier = Modifier
                    .align(Alignment.Center)
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp),
                shape = RoundedCornerShape(22.dp),
                color = Color(0xEB10141A),
                border = BorderStroke(3.dp, Color(0xFF00E676))
            ) {
                Column(
                    modifier = Modifier.padding(20.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text(
                        text = if (isVoiceListening) "SESLİ HATIRLATICI • DİNLİYORUM" else "SESLİ HATIRLATICI MODU",
                        color = Color(0xFF00E676),
                        fontSize = 16.sp,
                        fontWeight = FontWeight.ExtraBold,
                        textAlign = TextAlign.Center
                    )
                    Text(
                        text = voiceModeSubtitle ?: "İlaç mı yoksa randevu mu eklemek istersiniz?",
                        color = Color.White,
                        fontSize = 17.sp,
                        lineHeight = 23.sp,
                        textAlign = TextAlign.Center
                    )
                    Text(
                        text = "Çıkmak için \"İptal\" deyin veya ekrana uzun basın",
                        color = Color(0xFFB0BEC5),
                        fontSize = 12.sp,
                        textAlign = TextAlign.Center
                    )
                }
            }
        }

        // 4. Alt kısım: canlı uyarı bandı + yüksek kontrastlı erişilebilir iki büyük buton
        Column(
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .safeDrawingPadding()
                .padding(horizontal = 14.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            LiveStatusBanner(
                text = cameraError ?: bannerText,
                isCritical = topDecision?.isCritical == true,
                isVoicePaused = isVoicePaused
            )

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                // Buton 1: Sesli Uyarıyı Duraklat / Başlat
                val pauseButtonText = if (isVoicePaused) {
                    "Sesli Uyarıyı Başlat"
                } else {
                    "Sesli Uyarıyı Duraklat"
                }
                val pauseButtonDescription = if (isVoicePaused) {
                    "Sesli uyarılar duraklatıldı. Sesli uyarıları yeniden başlatmak için dokunun."
                } else {
                    "Sesli uyarılar aktif. Sesli uyarıları duraklatmak için dokunun."
                }

                Button(
                    onClick = {
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        val nextPaused = !isVoicePaused
                        isVoicePaused = nextPaused
                        ttsManager.setMuted(nextPaused)
                        if (!nextPaused) {
                            ttsManager.speakSystemMessage("Sesli uyarılar başlatıldı.")
                        }
                    },
                    modifier = Modifier
                        .weight(1f)
                        .height(78.dp)
                        .semantics { contentDescription = pauseButtonDescription },
                    shape = RoundedCornerShape(18.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = if (isVoicePaused) Color(0xFF00E676) else Color(0xFFD50000),
                        contentColor = if (isVoicePaused) Color.Black else Color.White
                    ),
                    border = BorderStroke(2.dp, Color.White),
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp)
                ) {
                    Text(
                        text = pauseButtonText,
                        fontSize = 17.sp,
                        fontWeight = FontWeight.ExtraBold,
                        textAlign = TextAlign.Center,
                        lineHeight = 20.sp
                    )
                }

                // Buton 2: Şimdi Oku (cooldown beklemeden anlık sahne özeti)
                Button(
                    onClick = {
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        val summary = ttsManager.speakImmediateSummary(
                            decisions = rankedDecisions,
                            maxItems = 3,
                            ignoreMute = true
                        )
                        if (summary != null) {
                            bannerText = summary
                        }
                    },
                    modifier = Modifier
                        .weight(1f)
                        .height(78.dp)
                        .semantics {
                            contentDescription =
                                "Şimdi Oku. Bekleme süresi olmadan önünüzdeki en kritik engelleri hemen sesli özetler."
                        },
                    shape = RoundedCornerShape(18.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = Color(0xFFFFD600),
                        contentColor = Color.Black
                    ),
                    border = BorderStroke(2.dp, Color.White),
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp)
                ) {
                    Text(
                        text = "Şimdi Oku",
                        fontSize = 19.sp,
                        fontWeight = FontWeight.ExtraBold,
                        textAlign = TextAlign.Center
                    )
                }
            }
        }
    }
}

@Composable
private fun DetectionOverlayCanvas(
    detections: List<Detection>,
    topDecision: NavigationDecision?,
    sourceWidth: Int,
    sourceHeight: Int,
    labelTranslator: (String) -> String,
    modifier: Modifier = Modifier
) {
    val labelTextPaint = remember {
        Paint().apply {
            isAntiAlias = true
            textSize = 36f
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        }
    }
    val labelBgPaint = remember {
        Paint().apply {
            isAntiAlias = true
            style = Paint.Style.FILL
        }
    }

    Canvas(modifier = modifier) {
        if (detections.isEmpty() || sourceWidth <= 0 || sourceHeight <= 0) return@Canvas

        // PreviewView.ScaleType.FILL_CENTER ile eşleşen ölçekleme dönüşümü
        val scale = max(size.width / sourceWidth.toFloat(), size.height / sourceHeight.toFloat())
        val scaledWidth = sourceWidth * scale
        val scaledHeight = sourceHeight * scale
        val offsetX = (size.width - scaledWidth) * 0.5f
        val offsetY = (size.height - scaledHeight) * 0.5f

        val primaryDetection = topDecision?.detection

        for (detection in detections) {
            val isPrimary = primaryDetection == detection
            val isCriticalPrimary = isPrimary && topDecision?.isCritical == true

            val boxColor = when {
                isCriticalPrimary -> Color(0xFFFF1744)
                isPrimary -> Color(0xFFFFD600)
                else -> Color(0xFF00E5FF)
            }

            val box = detection.boundingBox
            val left = (box.left * scaledWidth + offsetX).coerceIn(0f, size.width)
            val top = (box.top * scaledHeight + offsetY).coerceIn(0f, size.height)
            val right = (box.right * scaledWidth + offsetX).coerceIn(0f, size.width)
            val bottom = (box.bottom * scaledHeight + offsetY).coerceIn(0f, size.height)
            val rectWidth = (right - left).coerceAtLeast(0f)
            val rectHeight = (bottom - top).coerceAtLeast(0f)
            if (rectWidth <= 2f || rectHeight <= 2f) continue

            drawRoundRect(
                color = boxColor,
                topLeft = Offset(left, top),
                size = Size(rectWidth, rectHeight),
                cornerRadius = CornerRadius(14f, 14f),
                style = Stroke(width = if (isPrimary) 8f else 5f)
            )

            val trLabel = labelTranslator(detection.label)
            val confPercent = (detection.confidence * 100f).toInt()
            val caption = "$trLabel / ${detection.label} %$confPercent"

            val textWidth = labelTextPaint.measureText(caption)
            val textHeight = labelTextPaint.fontMetrics.run { bottom - top }
            val padH = 14f
            val padV = 8f
            val pillWidth = textWidth + padH * 2f
            val pillHeight = textHeight + padV * 2f

            val pillLeft = left.coerceIn(0f, (size.width - pillWidth).coerceAtLeast(0f))
            val pillTop = (top - pillHeight - 6f).coerceIn(0f, (size.height - pillHeight).coerceAtLeast(0f))

            labelBgPaint.color = if (isPrimary) {
                boxColor.toArgb()
            } else {
                android.graphics.Color.argb(210, 12, 16, 24)
            }
            labelTextPaint.color = if (isPrimary && !isCriticalPrimary) {
                android.graphics.Color.BLACK
            } else {
                android.graphics.Color.WHITE
            }

            drawContext.canvas.nativeCanvas.apply {
                drawRoundRect(
                    RectF(pillLeft, pillTop, pillLeft + pillWidth, pillTop + pillHeight),
                    10f,
                    10f,
                    labelBgPaint
                )
                drawText(
                    caption,
                    pillLeft + padH,
                    pillTop + padV - labelTextPaint.fontMetrics.top,
                    labelTextPaint
                )
            }
        }
    }
}

@Composable
private fun TelemetryHudCard(
    fps: Float,
    inferenceMs: Long,
    detectionCount: Int,
    isGpuActive: Boolean,
    modifier: Modifier = Modifier
) {
    Surface(
        modifier = modifier.semantics {
            contentDescription = String.format(
                Locale.US,
                "Performans bilgisi: Saniyede %.1f kare, çıkarım süresi %d milisaniye.",
                fps,
                inferenceMs
            )
        },
        shape = RoundedCornerShape(16.dp),
        color = Color(0xDD0B0F17),
        border = BorderStroke(1.5.dp, Color(0xFF00E5FF))
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = String.format(Locale.US, "FPS: %.1f", fps),
                color = Color(0xFF00E676),
                fontSize = 18.sp,
                fontWeight = FontWeight.ExtraBold
            )
            Text(
                text = "Çıkarım: $inferenceMs ms",
                color = Color(0xFFFFD600),
                fontSize = 16.sp,
                fontWeight = FontWeight.Bold
            )
            Text(
                text = "${if (isGpuActive) "GPU" else "CPU"} • Nesne: $detectionCount",
                color = Color(0xFFE0E6F0),
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold
            )
        }
    }
}

@Composable
private fun LiveStatusBanner(
    text: String,
    isCritical: Boolean,
    isVoicePaused: Boolean
) {
    val borderColor = when {
        isVoicePaused -> Color(0xFFFF9100)
        isCritical -> Color(0xFFFF1744)
        else -> Color(0xFF00E5FF)
    }

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .semantics {
                liveRegion = LiveRegionMode.Polite
                contentDescription = "Canlı durum: $text"
            },
        shape = RoundedCornerShape(16.dp),
        color = Color(0xE60B0F17),
        border = BorderStroke(2.dp, borderColor)
    ) {
        Text(
            text = if (isVoicePaused) "$text (Ses Duraklatıldı)" else text,
            color = Color.White,
            fontSize = 19.sp,
            fontWeight = FontWeight.Bold,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp)
        )
    }
}

@Composable
private fun CameraPermissionFallback(
    onRequestCameraPermission: () -> Unit
) {
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .padding(24.dp),
        contentAlignment = Alignment.Center
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Text(
                text = "Kamera İzni Gerekli",
                color = Color(0xFFFFD600),
                fontSize = 24.sp,
                fontWeight = FontWeight.ExtraBold,
                textAlign = TextAlign.Center
            )
            Text(
                text = "Engel tespiti ve sesli yönlendirme için kamera erişimine izin vermeniz gerekir.",
                color = Color.White,
                fontSize = 18.sp,
                textAlign = TextAlign.Center
            )
            Spacer(modifier = Modifier.height(8.dp))
            Button(
                onClick = onRequestCameraPermission,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(72.dp)
                    .semantics { contentDescription = "Kamera izni ver butonu" },
                shape = RoundedCornerShape(16.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = Color(0xFFFFD600),
                    contentColor = Color.Black
                )
            ) {
                Text(
                    text = "Kamera İzni Ver",
                    fontSize = 20.sp,
                    fontWeight = FontWeight.ExtraBold
                )
            }
        }
    }
}

@Composable
private fun DetectorErrorFallback(errorMessage: String) {
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .padding(24.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = "Yapay Zeka Modeli Başlatılamadı:\n$errorMessage",
            color = Color(0xFFFF5252),
            fontSize = 18.sp,
            fontWeight = FontWeight.Bold,
            textAlign = TextAlign.Center
        )
    }
}
