package com.tlparasayar.app.ui

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.VolumeOff
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.AddCircle
import androidx.compose.material.icons.rounded.CameraAlt
import androidx.compose.material.icons.rounded.FileDownload
import androidx.compose.material.icons.rounded.FlashOff
import androidx.compose.material.icons.rounded.FlashOn
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Lightbulb
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Timer
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.tlparasayar.app.domain.model.DenominationCount
import com.tlparasayar.app.domain.model.MoneyUiState
import com.tlparasayar.app.domain.model.TrackedBanknote
import java.util.Locale
import java.util.concurrent.Executors
import kotlin.math.roundToInt
import kotlin.math.roundToLong

private val ConfirmedGreen = Color(0xFF00E676)
private val VerifyingYellow = Color(0xFFFFD600)
private val OverlapOrange = Color(0xFFFF9100)
private val LowLightAmber = Color(0xFFFFC107)
private val DemoBlue = Color(0xFF2979FF)

@Composable
fun MainScreen(viewModel: MoneyViewModel) {
    val context = LocalContext.current
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()

    var hasCameraPermission by remember {
        mutableStateOf(
            ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) ==
                PackageManager.PERMISSION_GRANTED
        )
    }

    val permissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission()
    ) { granted ->
        hasCameraPermission = granted
    }

    LaunchedEffect(Unit) {
        if (!hasCameraPermission) {
            permissionLauncher.launch(Manifest.permission.CAMERA)
        }
    }

    if (!hasCameraPermission) {
        CameraPermissionScreen(
            onRequestPermission = { permissionLauncher.launch(Manifest.permission.CAMERA) }
        )
        return
    }

    Box(modifier = Modifier.fillMaxSize()) {
        CameraPreviewWithAnalysis(
            isFlashEnabled = uiState.isFlashEnabled,
            onFrame = viewModel::processFrame
        )

        GuideFrameOverlay()

        DetectionOverlay(
            trackedBanknotes = uiState.trackedBanknotes,
            sourceWidth = uiState.sourceWidth,
            sourceHeight = uiState.sourceHeight
        )

        Column(
            modifier = Modifier
                .fillMaxSize()
                .windowInsetsPadding(WindowInsets.statusBars)
        ) {
            TopControlBar(
                isFlashEnabled = uiState.isFlashEnabled,
                isTtsEnabled = uiState.isTtsEnabled,
                isAutoHoldEnabled = uiState.isAutoHoldEnabled,
                isInitializing = uiState.isInitializing,
                isCoinOcrMode = uiState.isCoinOcrMode,
                coinEngineLabel = uiState.coinEngineLabel,
                inferenceTimeMs = uiState.inferenceTimeMs,
                onToggleFlash = viewModel::toggleFlash,
                onToggleTts = viewModel::toggleTts,
                onToggleAutoHold = viewModel::toggleAutoHold
            )

            Spacer(modifier = Modifier.height(8.dp))

            WarningBannerStack(uiState = uiState)

            Spacer(modifier = Modifier.weight(1f))

            BottomSummaryCard(
                uiState = uiState,
                onInstantTotalClick = viewModel::speakInstantTotal,
                onRegisterTotalClick = viewModel::speakRegisterTotal,
                onAddBatch = viewModel::addBatchToRegister,
                onResetAll = viewModel::resetAll,
                onExportExcel = {
                    val file = viewModel.exportToExcel()
                    if (file == null) {
                        Toast.makeText(
                            context,
                            "Aktarılacak sayım verisi yok",
                            Toast.LENGTH_SHORT
                        ).show()
                    } else {
                        val uri = FileProvider.getUriForFile(
                            context,
                            "${context.packageName}.fileprovider",
                            file
                        )
                        val shareIntent = Intent(Intent.ACTION_SEND).apply {
                            type = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
                            putExtra(Intent.EXTRA_STREAM, uri)
                            putExtra(Intent.EXTRA_SUBJECT, "TL Para Sayım Raporu")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        context.startActivity(
                            Intent.createChooser(shareIntent, "Excel Dosyasını Paylaş / Kaydet")
                        )
                    }
                }
            )
        }
    }
}

@Composable
private fun CameraPreviewWithAnalysis(
    isFlashEnabled: Boolean,
    onFrame: (androidx.camera.core.ImageProxy) -> Unit
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val cameraExecutor = remember { Executors.newSingleThreadExecutor() }
    var boundCamera by remember { mutableStateOf<Camera?>(null) }

    LaunchedEffect(isFlashEnabled, boundCamera) {
        boundCamera?.cameraControl?.enableTorch(isFlashEnabled)
    }

    DisposableEffect(Unit) {
        onDispose {
            cameraExecutor.shutdown()
        }
    }

    AndroidView(
        modifier = Modifier.fillMaxSize(),
        factory = { ctx ->
            val previewView = PreviewView(ctx).apply {
                scaleType = PreviewView.ScaleType.FILL_CENTER
                implementationMode = PreviewView.ImplementationMode.COMPATIBLE
            }

            val cameraProviderFuture = ProcessCameraProvider.getInstance(ctx)
            cameraProviderFuture.addListener({
                val cameraProvider = cameraProviderFuture.get()
                val preview = Preview.Builder().build().also {
                    it.surfaceProvider = previewView.surfaceProvider
                }

                val imageAnalysis = ImageAnalysis.Builder()
                    .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                    .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_YUV_420_888)
                    .build()
                    .also { analysis ->
                        analysis.setAnalyzer(cameraExecutor) { imageProxy ->
                            onFrame(imageProxy)
                        }
                    }

                try {
                    cameraProvider.unbindAll()
                    boundCamera = cameraProvider.bindToLifecycle(
                        lifecycleOwner,
                        CameraSelector.DEFAULT_BACK_CAMERA,
                        preview,
                        imageAnalysis
                    )
                } catch (_: Exception) {
                    boundCamera = null
                }
            }, ContextCompat.getMainExecutor(ctx))

            previewView
        }
    )
}

@Composable
private fun GuideFrameOverlay() {
    Canvas(modifier = Modifier.fillMaxSize()) {
        val frameWidth = size.width * 0.86f
        val frameHeight = size.height * 0.44f
        val left = (size.width - frameWidth) / 2f
        val top = size.height * 0.22f

        // Subtle corner guide for placing banknotes
        drawRoundRect(
            color = Color.White.copy(alpha = 0.32f),
            topLeft = Offset(left, top),
            size = Size(frameWidth, frameHeight),
            cornerRadius = CornerRadius(24f, 24f),
            style = Stroke(
                width = 3f,
                pathEffect = PathEffect.dashPathEffect(floatArrayOf(24f, 16f), 0f)
            )
        )
    }
}

@Composable
private fun DetectionOverlay(
    trackedBanknotes: List<TrackedBanknote>,
    sourceWidth: Int,
    sourceHeight: Int
) {
    var canvasSize by remember { mutableStateOf(IntSize.Zero) }
    val density = LocalDensity.current

    // PreviewView ScaleType.FILL_CENTER ile tam eşleşen AR koordinat dönüşümü
    fun mapNormPoint(nx: Float, ny: Float, viewW: Float, viewH: Float): Pair<Float, Float> {
        if (sourceWidth <= 0 || sourceHeight <= 0 || viewW <= 0f || viewH <= 0f) {
            return (nx * viewW) to (ny * viewH)
        }
        val scale = maxOf(viewW / sourceWidth.toFloat(), viewH / sourceHeight.toFloat())
        val scaledW = sourceWidth * scale
        val scaledH = sourceHeight * scale
        val offsetX = (viewW - scaledW) / 2f
        val offsetY = (viewH - scaledH) / 2f
        return (offsetX + nx * scaledW) to (offsetY + ny * scaledH)
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .onSizeChanged { canvasSize = it }
    ) {
        Canvas(modifier = Modifier.fillMaxSize()) {
            val w = size.width
            val h = size.height

            for (note in trackedBanknotes) {
                val box = note.boundingBox
                val (left, top) = mapNormPoint(box.left, box.top, w, h)
                val (right, bottom) = mapNormPoint(box.right, box.bottom, w, h)
                val boxW = (right - left).coerceAtLeast(2f)
                val boxH = (bottom - top).coerceAtLeast(2f)

                val strokeColor = if (note.isConfirmed) ConfirmedGreen else VerifyingYellow
                val strokeStyle = if (note.isConfirmed) {
                    Stroke(width = 6f)
                } else {
                    Stroke(
                        width = 5f,
                        pathEffect = PathEffect.dashPathEffect(floatArrayOf(18f, 12f), 0f)
                    )
                }

                drawRoundRect(
                    color = strokeColor.copy(alpha = 0.10f),
                    topLeft = Offset(left, top),
                    size = Size(boxW, boxH),
                    cornerRadius = CornerRadius(14f, 14f)
                )

                drawRoundRect(
                    color = strokeColor,
                    topLeft = Offset(left, top),
                    size = Size(boxW, boxH),
                    cornerRadius = CornerRadius(14f, 14f),
                    style = strokeStyle
                )
            }
        }

        if (canvasSize.width > 0 && canvasSize.height > 0) {
            val tagOffsetPx = with(density) { 28.dp.roundToPx() }
            val vw = canvasSize.width.toFloat()
            val vh = canvasSize.height.toFloat()
            for (note in trackedBanknotes) {
                val (mappedL, mappedT) = mapNormPoint(note.boundingBox.left, note.boundingBox.top, vw, vh)
                val xPx = mappedL.roundToInt()
                    .coerceIn(0, (canvasSize.width - 120).coerceAtLeast(0))
                val yPx = (mappedT.roundToInt() - tagOffsetPx)
                    .coerceAtLeast(0)

                val bgColor = if (note.isConfirmed) ConfirmedGreen else VerifyingYellow
                val tagText = if (note.isConfirmed) {
                    formatOverlayAmount(note.amount, note.isCoin)
                } else {
                    "Doğrulanıyor..."
                }

                Box(
                    modifier = Modifier
                        .offset { IntOffset(xPx, yPx) }
                        .clip(RoundedCornerShape(8.dp))
                        .background(bgColor)
                        .padding(horizontal = 8.dp, vertical = 3.dp)
                ) {
                    Text(
                        text = tagText,
                        color = Color.Black,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold
                    )
                }
            }
        }
    }
}

@Composable
private fun TopControlBar(
    isFlashEnabled: Boolean,
    isTtsEnabled: Boolean,
    isAutoHoldEnabled: Boolean,
    isInitializing: Boolean,
    isCoinOcrMode: Boolean,
    coinEngineLabel: String,
    inferenceTimeMs: Long,
    onToggleFlash: () -> Unit,
    onToggleTts: () -> Unit,
    onToggleAutoHold: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween
    ) {
        Surface(
            color = Color.Black.copy(alpha = 0.58f),
            shape = RoundedCornerShape(16.dp),
            modifier = Modifier.weight(1f, fill = false)
        ) {
            Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        text = "TL Para Sayar",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.Bold,
                        color = Color.White
                    )
                    if (inferenceTimeMs > 0L) {
                        Text(
                            text = "${inferenceTimeMs} ms",
                            style = MaterialTheme.typography.labelSmall,
                            color = ConfirmedGreen
                        )
                    }
                }
                val subtitleText = when {
                    isInitializing -> "Yapay zeka modelleri yükleniyor..."
                    coinEngineLabel.isNotBlank() -> coinEngineLabel
                    isCoinOcrMode -> "Madeni paralar: Yazı yüzü okuma aktif"
                    else -> ""
                }
                if (subtitleText.isNotBlank()) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier.padding(top = 2.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Info,
                            contentDescription = null,
                            tint = if (isCoinOcrMode || isInitializing) VerifyingYellow else ConfirmedGreen,
                            modifier = Modifier.size(13.dp)
                        )
                        Text(
                            text = subtitleText,
                            style = MaterialTheme.typography.labelSmall,
                            color = if (isCoinOcrMode || isInitializing) VerifyingYellow else ConfirmedGreen,
                            fontSize = 10.sp
                        )
                    }
                }
            }
        }

        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            IconButton(
                onClick = onToggleAutoHold,
                modifier = Modifier
                    .size(46.dp)
                    .clip(CircleShape)
                    .background(
                        if (isAutoHoldEnabled) DemoBlue else Color.Black.copy(alpha = 0.58f)
                    )
            ) {
                Icon(
                    imageVector = Icons.Rounded.Timer,
                    contentDescription = "3.5 sn Otomatik Ekle",
                    tint = Color.White
                )
            }

            IconButton(
                onClick = onToggleFlash,
                modifier = Modifier
                    .size(46.dp)
                    .clip(CircleShape)
                    .background(
                        if (isFlashEnabled) VerifyingYellow else Color.Black.copy(alpha = 0.58f)
                    )
            ) {
                Icon(
                    imageVector = if (isFlashEnabled) Icons.Rounded.FlashOn else Icons.Rounded.FlashOff,
                    contentDescription = "Flaş",
                    tint = if (isFlashEnabled) Color.Black else Color.White
                )
            }

            IconButton(
                onClick = onToggleTts,
                modifier = Modifier
                    .size(46.dp)
                    .clip(CircleShape)
                    .background(
                        if (isTtsEnabled) ConfirmedGreen else Color.Black.copy(alpha = 0.58f)
                    )
            ) {
                Icon(
                    imageVector = if (isTtsEnabled) {
                        Icons.AutoMirrored.Rounded.VolumeUp
                    } else {
                        Icons.AutoMirrored.Rounded.VolumeOff
                    },
                    contentDescription = "Sesli Okuma",
                    tint = if (isTtsEnabled) Color.Black else Color.White
                )
            }
        }
    }
}

@Composable
private fun WarningBannerStack(uiState: MoneyUiState) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        AnimatedVisibility(
            visible = uiState.isDemoMode,
            enter = fadeIn(),
            exit = fadeOut()
        ) {
            StatusBanner(
                backgroundColor = DemoBlue.copy(alpha = 0.90f),
                contentColor = Color.White,
                icon = Icons.Rounded.Warning,
                text = "Demo Modu (Model bekleniyor)"
            )
        }

        AnimatedVisibility(
            visible = uiState.qualityWarning.hasOverlap,
            enter = fadeIn(),
            exit = fadeOut()
        ) {
            StatusBanner(
                backgroundColor = OverlapOrange.copy(alpha = 0.92f),
                contentColor = Color.Black,
                icon = Icons.Rounded.Warning,
                text = "Paralar üst üste binmiş, lütfen ayırın"
            )
        }

        AnimatedVisibility(
            visible = uiState.qualityWarning.hasLowLight,
            enter = fadeIn(),
            exit = fadeOut()
        ) {
            StatusBanner(
                backgroundColor = LowLightAmber.copy(alpha = 0.92f),
                contentColor = Color.Black,
                icon = Icons.Rounded.Lightbulb,
                text = "Düşük ışık: Lütfen ortamı aydınlatın veya flaşı açın"
            )
        }
    }
}

@Composable
private fun StatusBanner(
    backgroundColor: Color,
    contentColor: Color,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    text: String
) {
    Surface(
        color = backgroundColor,
        shape = RoundedCornerShape(12.dp),
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = contentColor,
                modifier = Modifier.size(18.dp)
            )
            Text(
                text = text,
                color = contentColor,
                style = MaterialTheme.typography.bodySmall,
                fontWeight = FontWeight.SemiBold
            )
        }
    }
}

@Composable
private fun BottomSummaryCard(
    uiState: MoneyUiState,
    onInstantTotalClick: () -> Unit,
    onRegisterTotalClick: () -> Unit,
    onAddBatch: () -> Unit,
    onResetAll: () -> Unit,
    onExportExcel: () -> Unit
) {
    Surface(
        color = Color(0xE8161B22),
        shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp),
        tonalElevation = 8.dp,
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 18.dp, vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            if (uiState.isAutoHoldEnabled && uiState.holdProgress > 0f) {
                val remainingSec = ((1f - uiState.holdProgress) * 3.5f).coerceAtLeast(0f)
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        text = String.format(Locale("tr", "TR"), "Sabit tutuluyor: %.1f sn sonra kasaya eklenecek", remainingSec),
                        style = MaterialTheme.typography.labelSmall,
                        color = VerifyingYellow,
                        fontWeight = FontWeight.SemiBold
                    )
                    LinearProgressIndicator(
                        progress = { uiState.holdProgress },
                        color = ConfirmedGreen,
                        trackColor = Color(0xFF30363D),
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(6.dp)
                            .clip(RoundedCornerShape(3.dp))
                    )
                }
            } else if (uiState.isWaitingForBatchChange) {
                Text(
                    text = "Kasaya eklendi ✓ Yeni para bekleniyor...",
                    style = MaterialTheme.typography.labelSmall,
                    color = ConfirmedGreen,
                    fontWeight = FontWeight.SemiBold
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(
                    modifier = Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(12.dp))
                        .clickable(onClick = onInstantTotalClick)
                        .padding(vertical = 4.dp)
                ) {
                    Text(
                        text = "Anlık Toplam",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Text(
                        text = formatCurrencyDisplay(uiState.instantTotal),
                        style = MaterialTheme.typography.headlineMedium,
                        fontWeight = FontWeight.ExtraBold,
                        color = ConfirmedGreen
                    )
                }

                Column(
                    horizontalAlignment = Alignment.End,
                    modifier = Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(12.dp))
                        .clickable(onClick = onRegisterTotalClick)
                        .padding(vertical = 4.dp)
                ) {
                    Text(
                        text = "Kasa Toplamı (${uiState.batchHistory.size} Küme)",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Text(
                        text = formatCurrencyDisplay(uiState.registerTotal),
                        style = MaterialTheme.typography.headlineSmall,
                        fontWeight = FontWeight.Bold,
                        color = Color.White
                    )
                }
            }

            if (uiState.denominationCounts.isNotEmpty()) {
                LazyRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    contentPadding = PaddingValues(vertical = 2.dp)
                ) {
                    items(uiState.denominationCounts, key = { "${it.amount}_${it.isCoin}" }) { item ->
                        DenominationChip(item = item)
                    }
                }
            } else {
                Text(
                    text = "Paraları çerçeve içine yerleştirin (3.5 sn sabit tutunca otomatik eklenir)",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Button(
                    onClick = onAddBatch,
                    enabled = uiState.instantTotal > 0.0,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = ConfirmedGreen,
                        contentColor = Color.Black
                    ),
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier
                        .weight(1.2f)
                        .height(48.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.AddCircle,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp)
                    )
                    Spacer(modifier = Modifier.width(6.dp))
                    Text(
                        text = "Ekle",
                        fontWeight = FontWeight.Bold
                    )
                }

                FilledTonalButton(
                    onClick = onExportExcel,
                    enabled = uiState.batchHistory.isNotEmpty() || uiState.instantTotal > 0.0,
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier
                        .weight(1.1f)
                        .height(48.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.FileDownload,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp)
                    )
                    Spacer(modifier = Modifier.width(4.dp))
                    Text(
                        text = "Excel",
                        fontWeight = FontWeight.Bold
                    )
                }

                OutlinedButton(
                    onClick = onResetAll,
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier
                        .weight(0.95f)
                        .height(48.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Refresh,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp)
                    )
                    Spacer(modifier = Modifier.width(4.dp))
                    Text(
                        text = "Sıfırla",
                        fontWeight = FontWeight.SemiBold
                    )
                }
            }
        }
    }
}

@Composable
private fun DenominationChip(item: DenominationCount) {
    Surface(
        color = if (item.isCoin) Color(0xFF1F2B38) else Color(0xFF21262D),
        shape = RoundedCornerShape(10.dp)
    ) {
        Text(
            text = item.label,
            color = Color.White,
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp)
        )
    }
}

private fun formatCurrencyDisplay(amount: Double): String {
    val totalKurus = (amount * 100).roundToLong()
    val lira = totalKurus / 100
    val kurus = totalKurus % 100
    return if (kurus == 0L) {
        "$lira ₺"
    } else {
        String.format(Locale("tr", "TR"), "%d,%02d ₺", lira, kurus)
    }
}

private fun formatOverlayAmount(amount: Double, isCoin: Boolean): String {
    return when {
        isCoin && amount < 1.0 -> "${(amount * 100).roundToLong()} kr"
        isCoin && amount == 5.0 -> "5 ₺ (Madeni)"
        else -> "${amount.roundToLong()} ₺"
    }
}

@Composable
private fun CameraPermissionScreen(onRequestPermission: () -> Unit) {
    Surface(
        modifier = Modifier.fillMaxSize(),
        color = MaterialTheme.colorScheme.background
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(32.dp),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Icon(
                imageVector = Icons.Rounded.CameraAlt,
                contentDescription = null,
                tint = ConfirmedGreen,
                modifier = Modifier.size(64.dp)
            )
            Spacer(modifier = Modifier.height(16.dp))
            Text(
                text = "Kamera İzni Gerekli",
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onBackground
            )
            Spacer(modifier = Modifier.height(8.dp))
            Text(
                text = "Kağıt paraları gerçek zamanlı tanıyabilmek için kamera erişimine izin vermeniz gerekiyor.",
                style = MaterialTheme.typography.bodyMedium,
                textAlign = TextAlign.Center,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Spacer(modifier = Modifier.height(24.dp))
            Button(
                onClick = onRequestPermission,
                colors = ButtonDefaults.buttonColors(
                    containerColor = ConfirmedGreen,
                    contentColor = Color.Black
                ),
                shape = RoundedCornerShape(14.dp)
            ) {
                Text(
                    text = "Kamera İzni Ver",
                    fontWeight = FontWeight.Bold
                )
            }
        }
    }
}
