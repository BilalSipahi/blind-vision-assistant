package com.example.blindvision

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.CountDownTimer
import android.view.KeyEvent
import android.view.WindowManager
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import com.example.blindvision.decision.NavigationDecisionEngine
import com.example.blindvision.detector.ObjectDetectorHelper
import com.example.blindvision.distance.CameraHeuristicDistanceProvider
import com.example.blindvision.distance.DistanceProvider
import com.example.blindvision.reminder.ActiveReminderAlertDialog
import com.example.blindvision.reminder.GoogleMapsLauncher
import com.example.blindvision.reminder.ReminderItem
import com.example.blindvision.reminder.ReminderManagerDialog
import com.example.blindvision.reminder.ReminderNotificationHelper
import com.example.blindvision.reminder.ReminderRepeat
import com.example.blindvision.reminder.ReminderRepository
import com.example.blindvision.reminder.ReminderScheduleCalculator
import com.example.blindvision.reminder.ReminderScheduler
import com.example.blindvision.reminder.ReminderSessionOutcome
import com.example.blindvision.reminder.ReminderType
import com.example.blindvision.reminder.ReminderVoiceCommand
import com.example.blindvision.reminder.ReminderVoiceListener
import com.example.blindvision.reminder.ReminderVoiceSession
import com.example.blindvision.reminder.TurkishReminderVoiceParser
import com.example.blindvision.sos.EmergencyConfig
import com.example.blindvision.sos.EmergencyContactRepository
import com.example.blindvision.sos.EmergencySettingsDialog
import com.example.blindvision.sos.EmergencySosDispatcher
import com.example.blindvision.sos.FallSensorMonitor
import com.example.blindvision.sos.SosCountdownDialog
import com.example.blindvision.tts.AccessibleTtsManager
import com.example.blindvision.ui.MainScreen

class MainActivity : AppCompatActivity() {

    private var hasCameraPermission by mutableStateOf(false)
    private var hasAudioPermission by mutableStateOf(false)
    private var objectDetectorHelper: ObjectDetectorHelper? = null
    private var crosswalkDetectorHelper: ObjectDetectorHelper? = null
    private var detectorInitError: String? = null

    private var reminders by mutableStateOf<List<ReminderItem>>(emptyList())
    private var showReminderDialog by mutableStateOf(false)
    private var activeAlertReminder by mutableStateOf<ReminderItem?>(null)
    private var isVoiceListening by mutableStateOf(false)
    private var isReminderVoiceModeActive by mutableStateOf(false)
    private var voiceModeSubtitle by mutableStateOf<String?>(null)

    private var emergencyConfig by mutableStateOf(EmergencyConfig())
    private var showSosSettingsDialog by mutableStateOf(false)
    private var isSosCountdownActive by mutableStateOf(false)
    private var sosSecondsRemaining by mutableStateOf(15)
    private var sosReasonText by mutableStateOf("Düşme algılandı")
    private var sosCountDownTimer: CountDownTimer? = null

    private lateinit var distanceProvider: DistanceProvider
    private lateinit var decisionEngine: NavigationDecisionEngine
    private lateinit var ttsManager: AccessibleTtsManager
    private lateinit var reminderRepository: ReminderRepository
    private lateinit var voiceListener: ReminderVoiceListener
    private lateinit var emergencyRepository: EmergencyContactRepository
    private lateinit var fallSensorMonitor: FallSensorMonitor
    private val voiceSession = ReminderVoiceSession()

    private val requestInitialPermissionsLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { results ->
        hasCameraPermission = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.CAMERA
        ) == PackageManager.PERMISSION_GRANTED
        hasAudioPermission = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED

        if (!hasCameraPermission) {
            ttsManager.speakSystemMessage("Kamera izni verilmedi. Lütfen kamera izni verin.")
        }
        if (hasAudioPermission) {
            voiceListener.setStandbyEnabled(true)
        }
    }

    private val requestAudioPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        hasAudioPermission = granted
        if (granted) {
            voiceListener.setStandbyEnabled(true)
            openVoiceReminderMode()
        } else {
            ttsManager.speakSystemMessage("Sesli hatırlatıcı modu için mikrofon izni verilmedi.")
        }
    }

    private val requestSosPermissionsLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { /* Location & SMS permissions handled gracefully at dispatch time */ }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        distanceProvider = CameraHeuristicDistanceProvider()
        decisionEngine = NavigationDecisionEngine(distanceProvider = distanceProvider)
        ttsManager = AccessibleTtsManager(context = this, lifecycle = lifecycle)
        reminderRepository = ReminderRepository(this)
        ReminderNotificationHelper.ensureChannel(this)
        reminders = reminderRepository.getAll()

        emergencyRepository = EmergencyContactRepository(this)
        emergencyConfig = emergencyRepository.load()
        fallSensorMonitor = FallSensorMonitor(this) { event ->
            runOnUiThread {
                if (emergencyConfig.fallDetectionEnabled && !isSosCountdownActive) {
                    startSosCountdown(
                        reason = "Düşme algılandı (şiddet: %.1fg)".format(event.peakImpactG)
                    )
                }
            }
        }

        voiceListener = ReminderVoiceListener(
            context = this,
            isTtsSpeaking = { ttsManager.isSpeakingNow() },
            onListeningChanged = { listening, _ ->
                runOnUiThread {
                    isVoiceListening = listening
                }
            },
            onResult = { spoken, _ ->
                runOnUiThread {
                    handleSessionUtterance(spoken)
                }
            },
            onSessionMiss = {
                runOnUiThread {
                    val outcome = voiceSession.onListeningMiss()
                    applySessionOutcome(outcome)
                }
            },
            onHardError = { message ->
                runOnUiThread {
                    isReminderVoiceModeActive = false
                    voiceModeSubtitle = null
                    ttsManager.speakSystemMessage(message, ignoreMute = true)
                }
            }
        )

        try {
            crosswalkDetectorHelper = ObjectDetectorHelper(
                context = this,
                modelPath = "yaya_gecidi_416.tflite",
                labelPath = "labels_yaya_gecidi.txt",
                confidenceThreshold = 0.58f,
                iouThreshold = 0.45f,
                useGpuDelegate = false,
                numThreads = 2
            )
        } catch (_: Exception) {
            crosswalkDetectorHelper = null
        }

        try {
            objectDetectorHelper = ObjectDetectorHelper(
                context = this,
                ignoredClasses = if (crosswalkDetectorHelper != null) setOf("zebra cross") else emptySet()
            )
        } catch (e: Exception) {
            detectorInitError = e.localizedMessage ?: e.javaClass.simpleName
        }

        hasCameraPermission = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.CAMERA
        ) == PackageManager.PERMISSION_GRANTED
        hasAudioPermission = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED

        requestMissingStartupPermissions()
        handleReminderIntent(intent)

        setContent {
            MainScreen(
                hasCameraPermission = hasCameraPermission,
                onRequestCameraPermission = { requestMissingStartupPermissions() },
                detector = objectDetectorHelper,
                crosswalkDetector = crosswalkDetectorHelper,
                detectorError = detectorInitError,
                decisionEngine = decisionEngine,
                ttsManager = ttsManager,
                isVoiceListening = isVoiceListening,
                isReminderVoiceModeActive = isReminderVoiceModeActive || isSosCountdownActive,
                isHandsFreeWakeEnabled = hasAudioPermission,
                voiceModeSubtitle = voiceModeSubtitle,
                reminderCount = reminders.count { it.enabled },
                isFallDetectionActive = emergencyConfig.fallDetectionEnabled && fallSensorMonitor.isHardwareAvailable,
                onOpenReminders = {
                    reminders = reminderRepository.getAll()
                    showReminderDialog = true
                },
                onOpenSosSettings = {
                    emergencyConfig = emergencyRepository.load()
                    showSosSettingsDialog = true
                },
                onTriggerVoiceCommand = {
                    toggleOrStartVoiceReminderMode()
                },
                onLongPressAnywhere = {
                    toggleOrStartVoiceReminderMode()
                }
            )

            if (showSosSettingsDialog) {
                EmergencySettingsDialog(
                    initialConfig = emergencyConfig,
                    isAccelerometerAvailable = fallSensorMonitor.isHardwareAvailable,
                    onDismiss = { showSosSettingsDialog = false },
                    onSave = { updated ->
                        emergencyRepository.save(updated)
                        emergencyConfig = updated
                        updateFallMonitorState()
                        requestSosPermissionsIfNeeded()
                        showSosSettingsDialog = false
                        val statusMsg = if (updated.hasContact) {
                            "Acil durum kişisi kaydedildi."
                        } else {
                            "Acil durum ayarları kaydedildi."
                        }
                        speakThenListen(statusMsg, listenForActiveSession = false)
                    },
                    onTestFallAlert = {
                        showSosSettingsDialog = false
                        startSosCountdown(reason = "Test düşme alarmı")
                    }
                )
            }

            if (isSosCountdownActive) {
                val contactSummary = if (emergencyConfig.hasContact) {
                    listOf(emergencyConfig.contactName, emergencyConfig.contactPhone)
                        .filter { it.isNotBlank() }
                        .joinToString(" • ")
                } else {
                    "Kayıtlı kişi yok (112 açılır)"
                }
                SosCountdownDialog(
                    secondsRemaining = sosSecondsRemaining,
                    reasonText = sosReasonText,
                    contactSummary = contactSummary,
                    onCancelIamOkay = { cancelSosCountdown(speakConfirm = true) },
                    onSendNow = { dispatchSosNow() }
                )
            }

            if (showReminderDialog) {
                ReminderManagerDialog(
                    reminders = reminders,
                    onDismiss = { showReminderDialog = false },
                    onAddReminder = { item -> addAndScheduleReminder(item) },
                    onToggleReminder = { item, enabled -> toggleReminder(item, enabled) },
                    onDeleteReminder = { item -> deleteReminder(item) },
                    onNavigate = { item -> navigateToReminder(item) },
                    onReadAllAloud = { readRemindersAloud(keepVoiceModeOpen = false) },
                    onStartVoiceCommand = {
                        showReminderDialog = false
                        toggleOrStartVoiceReminderMode()
                    }
                )
            }

            activeAlertReminder?.let { alertItem ->
                ActiveReminderAlertDialog(
                    reminder = alertItem,
                    onMarkTaken = { markReminderTaken(alertItem) },
                    onSnooze = { snoozeReminder(alertItem, ReminderScheduleCalculator.DEFAULT_SNOOZE_MINUTES) },
                    onNavigate = {
                        activeAlertReminder = null
                        navigateToReminder(alertItem)
                    },
                    onDismiss = { activeAlertReminder = null }
                )
            }
        }
    }

    override fun onResume() {
        super.onResume()
        hasAudioPermission = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (hasAudioPermission) {
            voiceListener.setStandbyEnabled(true)
        }
        updateFallMonitorState()
    }

    override fun onPause() {
        super.onPause()
        voiceListener.setStandbyEnabled(false)
        voiceListener.pauseForTts()
        fallSensorMonitor.stop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleReminderIntent(intent)
    }

    /** Hardware Volume Down button opens/closes Voice Reminder Mode completely eyes-free. */
    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) {
            toggleOrStartVoiceReminderMode()
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    private fun requestMissingStartupPermissions() {
        val needed = mutableListOf<String>()
        if (!hasCameraPermission) needed += Manifest.permission.CAMERA
        if (!hasAudioPermission) needed += Manifest.permission.RECORD_AUDIO
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            needed += Manifest.permission.POST_NOTIFICATIONS
        }
        if (needed.isNotEmpty()) {
            requestInitialPermissionsLauncher.launch(needed.toTypedArray())
        } else {
            voiceListener.setStandbyEnabled(true)
        }
    }

    private fun handleReminderIntent(intent: Intent?) {
        val reminderId = intent?.getStringExtra(ReminderScheduler.EXTRA_REMINDER_ID) ?: return
        val item = reminderRepository.getById(reminderId) ?: return
        activeAlertReminder = item
        speakThenListen(
            message = item.alarmAnnouncement(),
            listenForActiveSession = hasAudioPermission
        )
    }

    private fun toggleOrStartVoiceReminderMode() {
        if (!hasAudioPermission) {
            requestAudioPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
            return
        }
        if (voiceSession.isActive) {
            val outcome = voiceSession.closeManually()
            applySessionOutcome(outcome)
        } else {
            openVoiceReminderMode()
        }
    }

    private fun openVoiceReminderMode() {
        val outcome = voiceSession.openManually()
        applySessionOutcome(outcome)
    }

    private fun handleSessionUtterance(spokenText: String) {
        if (isSosCountdownActive) {
            val norm = TurkishReminderVoiceParser.normalize(spokenText)
            if (TurkishReminderVoiceParser.isSosCancelCommand(norm) ||
                norm == "iptal" || norm.contains("iptal et")
            ) {
                cancelSosCountdown(speakConfirm = true)
                return
            }
            if (norm.contains("simdi") || norm.contains("gonder") || norm.contains("yardim")) {
                dispatchSosNow()
                return
            }
            // Keep listening while countdown is active
            if (hasAudioPermission) {
                voiceListener.resumeAfterTts(forActiveSession = true)
            }
            return
        }
        val outcome = voiceSession.onSpokenText(spokenText)
        applySessionOutcome(outcome)
    }

    private fun applySessionOutcome(outcome: ReminderSessionOutcome) {
        when (outcome) {
            ReminderSessionOutcome.Ignore -> {
                // Background chatter while in standby: silently stay in standby wake-word mode
                if (hasAudioPermission && !voiceSession.isActive) {
                    voiceListener.resumeAfterTts(forActiveSession = false)
                }
            }

            is ReminderSessionOutcome.SpeakAndListen -> {
                isReminderVoiceModeActive = true
                voiceModeSubtitle = outcome.prompt
                speakThenListen(outcome.prompt, listenForActiveSession = true)
            }

            is ReminderSessionOutcome.SaveAndAskContinue -> {
                reminders = reminderRepository.upsert(outcome.item)
                ReminderScheduler.schedule(this, outcome.item)
                isReminderVoiceModeActive = true
                voiceModeSubtitle = outcome.confirmationPrompt
                speakThenListen(outcome.confirmationPrompt, listenForActiveSession = true)
            }

            is ReminderSessionOutcome.ExecuteCommand -> {
                executeDirectCommand(outcome.command, keepModeOpen = outcome.keepModeOpen)
            }

            is ReminderSessionOutcome.ExitMode -> {
                isReminderVoiceModeActive = false
                voiceModeSubtitle = null
                voiceListener.exitActiveSession()
                speakThenListen(outcome.farewellMessage, listenForActiveSession = false)
            }
        }
    }

    private fun executeDirectCommand(cmd: ReminderVoiceCommand, keepModeOpen: Boolean) {
        when (cmd) {
            is ReminderVoiceCommand.AddReminder -> {
                addAndScheduleReminder(cmd.item, listenAfter = keepModeOpen)
            }

            is ReminderVoiceCommand.ListReminders -> {
                readRemindersAloud(keepVoiceModeOpen = keepModeOpen)
            }

            is ReminderVoiceCommand.MarkTaken -> {
                val target = activeAlertReminder ?: reminders.firstOrNull { it.enabled }
                if (target != null) {
                    markReminderTaken(target)
                } else {
                    speakThenListen("Tamamlanacak aktif hatırlatma yok.", listenForActiveSession = keepModeOpen)
                }
            }

            is ReminderVoiceCommand.Snooze -> {
                val target = activeAlertReminder ?: reminders.firstOrNull { it.enabled }
                if (target != null) {
                    snoozeReminder(target, cmd.minutes)
                } else {
                    speakThenListen("Ertelenecek aktif hatırlatma yok.", listenForActiveSession = keepModeOpen)
                }
            }

            is ReminderVoiceCommand.Navigate -> {
                val destination = cmd.destinationQuery
                    ?: activeAlertReminder?.location
                    ?: activeAlertReminder?.title
                    ?: reminders.firstOrNull { it.enabled && it.type == ReminderType.APPOINTMENT }?.let {
                        it.location ?: it.title
                    }
                isReminderVoiceModeActive = false
                voiceModeSubtitle = null
                if (!destination.isNullOrBlank()) {
                    ttsManager.speakSystemMessage(
                        "$destination için Google Haritalar yürüyüş rotası açılıyor.",
                        ignoreMute = true
                    )
                    GoogleMapsLauncher.openWalkingDirections(this, destination)
                } else {
                    speakThenListen("Gidilecek bir randevu veya konum bulunamadı.", listenForActiveSession = false)
                }
            }

            is ReminderVoiceCommand.DeleteReminder -> {
                val normalizedQuery = cmd.query
                val target = reminders.firstOrNull { item ->
                    val normTitle = TurkishReminderVoiceParser.normalize(item.title)
                    normalizedQuery.isNotBlank() && (normTitle.contains(normalizedQuery) || normalizedQuery.contains(normTitle))
                }
                if (target != null) {
                    deleteReminder(target, listenAfter = keepModeOpen)
                } else {
                    speakThenListen("Silinecek hatırlatma bulunamadı.", listenForActiveSession = keepModeOpen)
                }
            }

            is ReminderVoiceCommand.TriggerSos -> {
                startSosCountdown(reason = "Sesli acil yardım çağrısı")
            }

            is ReminderVoiceCommand.CancelSos -> {
                if (isSosCountdownActive) {
                    cancelSosCountdown(speakConfirm = true)
                } else {
                    speakThenListen("Aktif bir acil durum alarmı yok.", listenForActiveSession = false)
                }
            }

            is ReminderVoiceCommand.Help -> {
                speakThenListen(
                    "Hatırlatıcı modu diyerek sesle ilaç veya randevu ekleyebilirsiniz. " +
                        "Hatırlatmalarımı oku, aldım, 10 dakika ertele veya hastaneye götür de diyebilirsiniz.",
                    listenForActiveSession = keepModeOpen
                )
            }

            is ReminderVoiceCommand.Unknown -> {
                speakThenListen(
                    "Komut anlaşılamadı. Hatırlatıcı modu diyerek adım adım ekleyebilirsiniz.",
                    listenForActiveSession = keepModeOpen
                )
            }
        }
    }

    private fun speakThenListen(message: String, listenForActiveSession: Boolean) {
        voiceListener.pauseForTts()
        ttsManager.speakSystemMessage(
            message = message,
            ignoreMute = true,
            onFinished = {
                if (listenForActiveSession) {
                    voiceListener.resumeAfterTts(forActiveSession = true)
                } else if (hasAudioPermission) {
                    voiceListener.resumeAfterTts(forActiveSession = false)
                }
            }
        )
    }

    private fun addAndScheduleReminder(item: ReminderItem, listenAfter: Boolean = false) {
        reminders = reminderRepository.upsert(item)
        ReminderScheduler.schedule(this, item)
        speakThenListen("Kaydedildi. ${item.spokenDescription()}.", listenForActiveSession = listenAfter)
    }

    private fun toggleReminder(item: ReminderItem, enabled: Boolean) {
        val updated = reminderRepository.setEnabled(item.id, enabled) ?: return
        reminders = reminderRepository.getAll()
        if (enabled) {
            ReminderScheduler.schedule(this, updated)
            speakThenListen("${updated.title} hatırlatıcısı açıldı.", listenForActiveSession = false)
        } else {
            ReminderScheduler.cancel(this, updated)
            ReminderNotificationHelper.cancelNotification(this, updated)
            speakThenListen("${updated.title} hatırlatıcısı kapatıldı.", listenForActiveSession = false)
        }
    }

    private fun deleteReminder(item: ReminderItem, listenAfter: Boolean = false) {
        ReminderScheduler.cancel(this, item)
        ReminderNotificationHelper.cancelNotification(this, item)
        reminderRepository.delete(item.id)
        reminders = reminderRepository.getAll()
        if (activeAlertReminder?.id == item.id) {
            activeAlertReminder = null
        }
        speakThenListen("${item.title} hatırlatıcısı silindi.", listenForActiveSession = listenAfter)
    }

    private fun markReminderTaken(item: ReminderItem) {
        val updated = reminderRepository.markCompleted(item.id)
        ReminderNotificationHelper.cancelNotification(this, item)
        if (updated != null && updated.enabled && updated.repeat != ReminderRepeat.ONCE) {
            ReminderScheduler.schedule(this, updated)
        } else {
            ReminderScheduler.cancel(this, item)
        }
        reminders = reminderRepository.getAll()
        activeAlertReminder = null
        isReminderVoiceModeActive = false
        voiceModeSubtitle = null
        val msg = if (item.type == ReminderType.MEDICATION) {
            "${item.title} ilacı alındı olarak işaretlendi."
        } else {
            "${item.title} randevusu tamamlandı olarak işaretlendi."
        }
        speakThenListen(msg, listenForActiveSession = false)
    }

    private fun snoozeReminder(item: ReminderItem, minutes: Int) {
        ReminderNotificationHelper.cancelNotification(this, item)
        ReminderScheduler.scheduleSnooze(this, item, minutes)
        activeAlertReminder = null
        isReminderVoiceModeActive = false
        voiceModeSubtitle = null
        speakThenListen("${item.title} $minutes dakika ertelendi.", listenForActiveSession = false)
    }

    private fun navigateToReminder(item: ReminderItem) {
        val destination = item.location?.takeIf { it.isNotBlank() } ?: item.title
        ReminderNotificationHelper.cancelNotification(this, item)
        ttsManager.speakSystemMessage(
            "$destination için Google Haritalar yürüyüş rotası açılıyor.",
            ignoreMute = true
        )
        GoogleMapsLauncher.openWalkingDirections(this, destination)
    }

    private fun readRemindersAloud(keepVoiceModeOpen: Boolean) {
        val active = reminders.filter { it.enabled }
        val message = if (active.isEmpty()) {
            "Kayıtlı aktif hatırlatıcınız yok."
        } else {
            val sentence = active.joinToString(". ") { it.spokenDescription() }
            "${active.size} aktif hatırlatıcınız var. $sentence."
        }
        if (keepVoiceModeOpen) {
            isReminderVoiceModeActive = true
            voiceModeSubtitle = message
            speakThenListen("$message Yeni bir hatırlatıcı eklemek ister misiniz?", listenForActiveSession = true)
        } else {
            speakThenListen(message, listenForActiveSession = false)
        }
    }

    private fun updateFallMonitorState() {
        if (emergencyConfig.fallDetectionEnabled && fallSensorMonitor.isHardwareAvailable) {
            fallSensorMonitor.start()
        } else {
            fallSensorMonitor.stop()
        }
    }

    private fun requestSosPermissionsIfNeeded() {
        val needed = mutableListOf<String>()
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
            needed += Manifest.permission.ACCESS_FINE_LOCATION
            needed += Manifest.permission.ACCESS_COARSE_LOCATION
        }
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED) {
            needed += Manifest.permission.SEND_SMS
        }
        if (needed.isNotEmpty()) {
            requestSosPermissionsLauncher.launch(needed.toTypedArray())
        }
    }

    private fun startSosCountdown(reason: String) {
        sosCountDownTimer?.cancel()
        sosReasonText = reason
        sosSecondsRemaining = SOS_COUNTDOWN_SECONDS
        isSosCountdownActive = true
        EmergencySosDispatcher.vibrateSosPattern(this)

        speakThenListen(
            message = "Dikkat! $reason. İyi misiniz? İptal etmek için iyiyim deyin veya ekrana dokunun. " +
                "$SOS_COUNTDOWN_SECONDS saniye içinde yardım gönderilecek.",
            listenForActiveSession = hasAudioPermission
        )

        sosCountDownTimer = object : CountDownTimer(SOS_COUNTDOWN_SECONDS * 1_000L, 1_000L) {
            override fun onTick(millisUntilFinished: Long) {
                val secs = ((millisUntilFinished + 999L) / 1_000L).toInt().coerceAtLeast(1)
                sosSecondsRemaining = secs
                if (secs == 5) {
                    EmergencySosDispatcher.vibrateSosPattern(this@MainActivity)
                    ttsManager.speakSystemMessage(
                        "5 saniye kaldı. İptal etmek için iyiyim deyin.",
                        ignoreMute = true
                    )
                }
            }

            override fun onFinish() {
                dispatchSosNow()
            }
        }.start()
    }

    private fun cancelSosCountdown(speakConfirm: Boolean) {
        sosCountDownTimer?.cancel()
        sosCountDownTimer = null
        isSosCountdownActive = false
        sosSecondsRemaining = SOS_COUNTDOWN_SECONDS
        voiceListener.exitActiveSession()
        if (speakConfirm) {
            speakThenListen("Acil durum alarmı iptal edildi. İyi olmanıza sevindim.", listenForActiveSession = false)
        }
    }

    private fun dispatchSosNow() {
        sosCountDownTimer?.cancel()
        sosCountDownTimer = null
        isSosCountdownActive = false
        voiceListener.exitActiveSession()
        val result = EmergencySosDispatcher.dispatchEmergency(
            context = this,
            config = emergencyConfig,
            reason = sosReasonText
        )
        speakThenListen(result.spokenSummaryTr, listenForActiveSession = false)
    }

    override fun onDestroy() {
        super.onDestroy()
        sosCountDownTimer?.cancel()
        fallSensorMonitor.stop()
        voiceListener.destroy()
        objectDetectorHelper?.close()
        objectDetectorHelper = null
        crosswalkDetectorHelper?.close()
        crosswalkDetectorHelper = null
        distanceProvider.close()
    }

    companion object {
        private const val SOS_COUNTDOWN_SECONDS = 15
    }
}
