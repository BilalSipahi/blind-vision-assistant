package com.tlparasayar.app.ui

import android.app.Application
import android.os.SystemClock
import androidx.camera.core.ImageProxy
import androidx.lifecycle.AndroidViewModel
import com.tlparasayar.app.audio.MoneyTtsManager
import com.tlparasayar.app.domain.DenominationMapper
import com.tlparasayar.app.domain.model.CountBatchEntry
import com.tlparasayar.app.domain.model.DenominationCount
import com.tlparasayar.app.domain.model.MoneyUiState
import com.tlparasayar.app.export.ExcelExporter
import com.tlparasayar.app.ml.CoinDetector
import com.tlparasayar.app.ml.FrameQualityAnalyzer
import com.tlparasayar.app.ml.MoneyTracker
import com.tlparasayar.app.ml.YoloMoneyDetector
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

class MoneyViewModel(application: Application) : AndroidViewModel(application) {

    private val mapper = DenominationMapper(application)
    private val detector = YoloMoneyDetector(application, mapper)
    private val coinDetector = CoinDetector(application)
    private val tracker = MoneyTracker()
    private val qualityAnalyzer = FrameQualityAnalyzer()
    private val ttsManager = MoneyTtsManager(application)
    private val excelExporter = ExcelExporter(application)

    private val isProcessing = AtomicBoolean(false)
    private val announcedTrackIds = HashSet<Int>()

    private var lastStableSignature: Map<Pair<Double, Boolean>, Int>? = null
    private var stableStartMs: Long = 0L
    private var waitingForBatchChange: Boolean = false
    private var lastAutoCapturedSignature: Map<Pair<Double, Boolean>, Int>? = null

    private val _uiState = MutableStateFlow(
        MoneyUiState(
            isDemoMode = detector.isDemoMode,
            isCoinOcrMode = coinDetector.isUsingOcrFallback,
            isTtsEnabled = true,
            isAutoHoldEnabled = true
        )
    )
    val uiState: StateFlow<MoneyUiState> = _uiState.asStateFlow()

    fun processFrame(imageProxy: ImageProxy) {
        if (!isProcessing.compareAndSet(false, true)) {
            imageProxy.close()
            return
        }

        try {
            val bitmap = imageProxy.toBitmap()
            val rotationDegrees = imageProxy.imageInfo.rotationDegrees

            val (banknoteDetections, inferenceMs) = detector.detect(bitmap, rotationDegrees)
            val banknoteBoxes = banknoteDetections.map { it.boundingBox }
            val coinDetections = coinDetector.detect(bitmap, rotationDegrees, banknoteBoxes)

            if (!bitmap.isRecycled) {
                bitmap.recycle()
            }

            val combinedDetections = banknoteDetections + coinDetections
            val trackedBanknotes = tracker.update(combinedDetections)
            val qualityWarning = qualityAnalyzer.analyze(imageProxy, trackedBanknotes)

            val confirmedNotes = trackedBanknotes.filter { it.isConfirmed }
            val instantTotal = confirmedNotes.sumOf { it.amount }
            val currentSignature = confirmedNotes.groupingBy { it.amount to it.isCoin }.eachCount()

            val counts = currentSignature
                .map { (key, count) ->
                    val (amount, isCoin) = key
                    DenominationCount(
                        amount = amount,
                        label = mapper.formatChipText(count, amount, isCoin),
                        count = count,
                        isCoin = isCoin
                    )
                }
                .sortedWith(compareByDescending<DenominationCount> { it.amount }.thenBy { it.isCoin })

            val activeIds = trackedBanknotes.mapTo(HashSet()) { it.trackId }
            announcedTrackIds.retainAll(activeIds)

            var hasNewlyConfirmed = false
            for (note in confirmedNotes) {
                if (announcedTrackIds.add(note.trackId)) {
                    hasNewlyConfirmed = true
                }
            }

            // Evaluate 3.5-second steady auto-hold capture
            val currentState = _uiState.value
            var nextHoldProgress = 0f
            var autoCapturedEntry: CountBatchEntry? = null
            var nextRegisterTotal = currentState.registerTotal

            if (waitingForBatchChange) {
                if (currentSignature.isEmpty() || currentSignature != lastAutoCapturedSignature) {
                    waitingForBatchChange = false
                    lastAutoCapturedSignature = null
                    lastStableSignature = null
                    stableStartMs = 0L
                }
            }

            if (!waitingForBatchChange &&
                currentState.isAutoHoldEnabled &&
                instantTotal > 0.0 &&
                !qualityWarning.hasOverlap
            ) {
                if (currentSignature == lastStableSignature && stableStartMs > 0L) {
                    val elapsed = SystemClock.elapsedRealtime() - stableStartMs
                    nextHoldProgress = (elapsed.toFloat() / AUTO_HOLD_DURATION_MS).coerceIn(0f, 1f)
                    if (elapsed >= AUTO_HOLD_DURATION_MS) {
                        nextRegisterTotal = currentState.registerTotal + instantTotal
                        val banknoteMap = currentSignature
                            .filterKeys { !it.second }
                            .mapKeys { it.key.first }
                        val coinMap = currentSignature
                            .filterKeys { it.second }
                            .mapKeys { it.key.first }
                        val totalMap = confirmedNotes.groupingBy { it.amount }.eachCount()

                        autoCapturedEntry = CountBatchEntry(
                            index = currentState.batchHistory.size + 1,
                            timestampMillis = System.currentTimeMillis(),
                            isAutoCaptured = true,
                            countsByAmount = totalMap,
                            banknoteCounts = banknoteMap,
                            coinCounts = coinMap,
                            batchTotal = instantTotal,
                            cumulativeTotal = nextRegisterTotal
                        )
                        waitingForBatchChange = true
                        lastAutoCapturedSignature = currentSignature
                        lastStableSignature = null
                        stableStartMs = 0L
                        nextHoldProgress = 0f
                    }
                } else {
                    lastStableSignature = currentSignature
                    stableStartMs = SystemClock.elapsedRealtime()
                    nextHoldProgress = 0f
                }
            } else if (!waitingForBatchChange) {
                lastStableSignature = null
                stableStartMs = 0L
                nextHoldProgress = 0f
            }

            if (autoCapturedEntry != null) {
                val addedWords = mapper.formatAmountWords(autoCapturedEntry.batchTotal)
                val totalWords = mapper.formatAmountWords(autoCapturedEntry.cumulativeTotal)
                ttsManager.speakTotal(
                    "$addedWords eklendi. Toplam $totalWords",
                    forceManual = true
                )
            } else if (hasNewlyConfirmed && instantTotal > 0.0 && !waitingForBatchChange) {
                ttsManager.speakTotal(mapper.formatSpokenTotal(instantTotal), forceManual = false)
            }

            _uiState.update { current ->
                current.copy(
                    isDemoMode = detector.isDemoMode,
                    isCoinOcrMode = coinDetector.isUsingOcrFallback,
                    trackedBanknotes = trackedBanknotes,
                    instantTotal = instantTotal,
                    registerTotal = nextRegisterTotal,
                    denominationCounts = counts,
                    qualityWarning = qualityWarning,
                    holdProgress = nextHoldProgress,
                    isWaitingForBatchChange = waitingForBatchChange,
                    batchHistory = if (autoCapturedEntry != null) {
                        current.batchHistory + autoCapturedEntry
                    } else {
                        current.batchHistory
                    },
                    inferenceTimeMs = inferenceMs
                )
            }
        } finally {
            imageProxy.close()
            isProcessing.set(false)
        }
    }

    fun toggleFlash() {
        _uiState.update { it.copy(isFlashEnabled = !it.isFlashEnabled) }
    }

    fun toggleTts() {
        val nextEnabled = !_uiState.value.isTtsEnabled
        ttsManager.isEnabled = nextEnabled
        if (!nextEnabled) {
            ttsManager.stop()
        }
        _uiState.update { it.copy(isTtsEnabled = nextEnabled) }
    }

    fun toggleAutoHold() {
        val nextEnabled = !_uiState.value.isAutoHoldEnabled
        lastStableSignature = null
        stableStartMs = 0L
        waitingForBatchChange = false
        lastAutoCapturedSignature = null
        _uiState.update {
            it.copy(
                isAutoHoldEnabled = nextEnabled,
                holdProgress = 0f,
                isWaitingForBatchChange = false
            )
        }
    }

    fun speakInstantTotal() {
        val amount = _uiState.value.instantTotal
        ttsManager.speakTotal(mapper.formatSpokenTotal(amount), forceManual = true)
    }

    fun speakRegisterTotal() {
        val amount = _uiState.value.registerTotal
        ttsManager.speakTotal(mapper.formatSpokenTotal(amount), forceManual = true)
    }

    fun addBatchToRegister() {
        val current = _uiState.value
        val batch = current.instantTotal
        if (batch <= 0.0) return

        val banknoteMap = current.denominationCounts
            .filter { !it.isCoin }
            .associate { it.amount to it.count }
        val coinMap = current.denominationCounts
            .filter { it.isCoin }
            .associate { it.amount to it.count }
        val totalMap = current.denominationCounts
            .groupBy { it.amount }
            .mapValues { (_, list) -> list.sumOf { it.count } }

        val newRegisterTotal = current.registerTotal + batch
        val entry = CountBatchEntry(
            index = current.batchHistory.size + 1,
            timestampMillis = System.currentTimeMillis(),
            isAutoCaptured = false,
            countsByAmount = totalMap,
            banknoteCounts = banknoteMap,
            coinCounts = coinMap,
            batchTotal = batch,
            cumulativeTotal = newRegisterTotal
        )

        tracker.reset()
        announcedTrackIds.clear()
        lastStableSignature = null
        stableStartMs = 0L
        waitingForBatchChange = false
        lastAutoCapturedSignature = null

        _uiState.update { state ->
            state.copy(
                registerTotal = newRegisterTotal,
                instantTotal = 0.0,
                trackedBanknotes = emptyList(),
                denominationCounts = emptyList(),
                holdProgress = 0f,
                isWaitingForBatchChange = false,
                batchHistory = state.batchHistory + entry
            )
        }

        ttsManager.speakTotal(mapper.formatSpokenTotal(newRegisterTotal), forceManual = true)
    }

    fun resetAll() {
        tracker.reset()
        announcedTrackIds.clear()
        lastStableSignature = null
        stableStartMs = 0L
        waitingForBatchChange = false
        lastAutoCapturedSignature = null
        ttsManager.stop()

        _uiState.update { current ->
            current.copy(
                instantTotal = 0.0,
                registerTotal = 0.0,
                trackedBanknotes = emptyList(),
                denominationCounts = emptyList(),
                holdProgress = 0f,
                isWaitingForBatchChange = false,
                batchHistory = emptyList()
            )
        }
    }

    fun exportToExcel(): File? {
        val current = _uiState.value
        val entries = if (current.batchHistory.isNotEmpty()) {
            current.batchHistory
        } else if (current.instantTotal > 0.0) {
            val banknoteMap = current.denominationCounts
                .filter { !it.isCoin }
                .associate { it.amount to it.count }
            val coinMap = current.denominationCounts
                .filter { it.isCoin }
                .associate { it.amount to it.count }
            val totalMap = current.denominationCounts
                .groupBy { it.amount }
                .mapValues { (_, list) -> list.sumOf { it.count } }
            listOf(
                CountBatchEntry(
                    index = 1,
                    timestampMillis = System.currentTimeMillis(),
                    isAutoCaptured = false,
                    countsByAmount = totalMap,
                    banknoteCounts = banknoteMap,
                    coinCounts = coinMap,
                    batchTotal = current.instantTotal,
                    cumulativeTotal = current.instantTotal
                )
            )
        } else {
            return null
        }

        return excelExporter.export(entries)
    }

    override fun onCleared() {
        super.onCleared()
        detector.close()
        coinDetector.close()
        ttsManager.shutdown()
    }

    companion object {
        const val AUTO_HOLD_DURATION_MS = 3500L
    }
}
