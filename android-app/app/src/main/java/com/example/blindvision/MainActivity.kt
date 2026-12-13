package com.example.blindvision

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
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
import com.example.blindvision.reminder.ReminderType
import com.example.blindvision.reminder.ReminderVoiceCommand
import com.example.blindvision.reminder.ReminderVoiceListener
import com.example.blindvision.reminder.TurkishReminderVoiceParser
import com.example.blindvision.tts.AccessibleTtsManager
import com.example.blindvision.ui.MainScreen

class MainActivity : AppCompatActivity() {

    private var hasCameraPermission by mutableStateOf(false)
    private var objectDetectorHelper: ObjectDetectorHelper? = null
    private var detectorInitError: String? = null

    private var reminders by mutableStateOf<List<ReminderItem>>(emptyList())
    private var showReminderDialog by mutableStateOf(false)
    private var activeAlertReminder by mutableStateOf<ReminderItem?>(null)
    private var isListeningVoice by mutableStateOf(false)

    private lateinit var distanceProvider: DistanceProvider
    private lateinit var decisionEngine: NavigationDecisionEngine
    private lateinit var ttsManager: AccessibleTtsManager
    private lateinit var reminderRepository: ReminderRepository
    private lateinit var voiceListener: ReminderVoiceListener

    private val requestCameraPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        hasCameraPermission = granted
        if (!granted) {
            ttsManager.speakSystemMessage("Kamera izni verilmedi. Lütfen kamera izni verin.")
        }
    }

    private val requestAudioPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            startVoiceCommand()
        } else {
            ttsManager.speakSystemMessage("Sesli komut için mikrofon izni verilmedi.")
        }
    }

    private val requestNotificationPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { /* Notifications optional if denied */ }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        distanceProvider = CameraHeuristicDistanceProvider()
        decisionEngine = NavigationDecisionEngine(distanceProvider = distanceProvider)
        ttsManager = AccessibleTtsManager(context = this, lifecycle = lifecycle)
        reminderRepository = ReminderRepository(this)
        ReminderNotificationHelper.ensureChannel(this)
        reminders = reminderRepository.getAll()

        voiceListener = ReminderVoiceListener(
            context = this,
            onListeningChanged = { listening -> isListeningVoice = listening },
            onResult = { spoken -> handleSpokenCommand(spoken) },
            onError = { message -> ttsManager.speakSystemMessage(message) }
        )

        try {
            objectDetectorHelper = ObjectDetectorHelper(context = this)
        } catch (e: Exception) {
            detectorInitError = e.localizedMessage ?: e.javaClass.simpleName
        }

        hasCameraPermission = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.CAMERA
        ) == PackageManager.PERMISSION_GRANTED

        if (!hasCameraPermission) {
            requestCameraPermissionLauncher.launch(Manifest.permission.CAMERA)
        }

        ensureNotificationPermission()
        handleReminderIntent(intent)

        setContent {
            MainScreen(
                hasCameraPermission = hasCameraPermission,
                onRequestCameraPermission = {
                    requestCameraPermissionLauncher.launch(Manifest.permission.CAMERA)
                },
                detector = objectDetectorHelper,
                detectorError = detectorInitError,
                decisionEngine = decisionEngine,
                ttsManager = ttsManager,
                isVoiceListening = isListeningVoice,
                reminderCount = reminders.count { it.enabled },
                onOpenReminders = {
                    reminders = reminderRepository.getAll()
                    showReminderDialog = true
                },
                onTriggerVoiceCommand = {
                    requestAndStartVoiceCommand()
                }
            )

            if (showReminderDialog) {
                ReminderManagerDialog(
                    reminders = reminders,
                    onDismiss = { showReminderDialog = false },
                    onAddReminder = { item -> addAndScheduleReminder(item) },
                    onToggleReminder = { item, enabled -> toggleReminder(item, enabled) },
                    onDeleteReminder = { item -> deleteReminder(item) },
                    onNavigate = { item -> navigateToReminder(item) },
                    onReadAllAloud = { readRemindersAloud() },
                    onStartVoiceCommand = { requestAndStartVoiceCommand() }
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

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleReminderIntent(intent)
    }

    private fun handleReminderIntent(intent: Intent?) {
        val reminderId = intent?.getStringExtra(ReminderScheduler.EXTRA_REMINDER_ID) ?: return
        val item = reminderRepository.getById(reminderId) ?: return
        activeAlertReminder = item
        ttsManager.speakSystemMessage(item.alarmAnnouncement())
    }

    private fun ensureNotificationPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                requestNotificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
    }

    private fun requestAndStartVoiceCommand() {
        if (isListeningVoice) {
            voiceListener.stop()
            return
        }
        val granted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            startVoiceCommand()
        } else {
            requestAudioPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
        }
    }

    private fun startVoiceCommand() {
        ttsManager.stop()
        voiceListener.startListening()
    }

    private fun handleSpokenCommand(spokenText: String) {
        when (val cmd = TurkishReminderVoiceParser.parse(spokenText)) {
            is ReminderVoiceCommand.AddReminder -> {
                addAndScheduleReminder(cmd.item)
            }

            is ReminderVoiceCommand.ListReminders -> {
                readRemindersAloud()
            }

            is ReminderVoiceCommand.MarkTaken -> {
                val target = activeAlertReminder ?: reminders.firstOrNull { it.enabled }
                if (target != null) {
                    markReminderTaken(target)
                } else {
                    ttsManager.speakSystemMessage("Tamamlanacak aktif hatırlatma yok.")
                }
            }

            is ReminderVoiceCommand.Snooze -> {
                val target = activeAlertReminder ?: reminders.firstOrNull { it.enabled }
                if (target != null) {
                    snoozeReminder(target, cmd.minutes)
                } else {
                    ttsManager.speakSystemMessage("Ertelenecek aktif hatırlatma yok.")
                }
            }

            is ReminderVoiceCommand.Navigate -> {
                val destination = cmd.destinationQuery
                    ?: activeAlertReminder?.location
                    ?: activeAlertReminder?.title
                    ?: reminders.firstOrNull { it.enabled && it.type == ReminderType.APPOINTMENT }?.let {
                        it.location ?: it.title
                    }
                if (!destination.isNullOrBlank()) {
                    ttsManager.speakSystemMessage("$destination için Google Haritalar yürüyüş rotası açılıyor.")
                    GoogleMapsLauncher.openWalkingDirections(this, destination)
                } else {
                    ttsManager.speakSystemMessage("Gidilecek bir randevu veya konum bulunamadı.")
                }
            }

            is ReminderVoiceCommand.DeleteReminder -> {
                val normalizedQuery = cmd.query
                val target = reminders.firstOrNull { item ->
                    val normTitle = TurkishReminderVoiceParser.normalize(item.title)
                    normalizedQuery.isNotBlank() && (normTitle.contains(normalizedQuery) || normalizedQuery.contains(normTitle))
                }
                if (target != null) {
                    deleteReminder(target)
                } else {
                    ttsManager.speakSystemMessage("Silinecek hatırlatma bulunamadı.")
                }
            }

            is ReminderVoiceCommand.Help -> {
                ttsManager.speakSystemMessage(
                    "Şunları söyleyebilirsiniz: Her gün saat 9'da tansiyon ilacımı hatırlat. " +
                        "Her pazartesi saat 10:30'da şehir hastanesi randevusu. " +
                        "Hatırlatmalarımı oku, aldım, 10 dakika ertele veya hastaneye götür."
                )
            }

            is ReminderVoiceCommand.Unknown -> {
                ttsManager.speakSystemMessage(
                    "Komut anlaşılamadı. Saat ve ilaç ya da randevu adını birlikte söylemeyi deneyin."
                )
            }
        }
    }

    private fun addAndScheduleReminder(item: ReminderItem) {
        reminders = reminderRepository.upsert(item)
        ReminderScheduler.schedule(this, item)
        ttsManager.speakSystemMessage("Kaydedildi. ${item.spokenDescription()}.")
    }

    private fun toggleReminder(item: ReminderItem, enabled: Boolean) {
        val updated = reminderRepository.setEnabled(item.id, enabled) ?: return
        reminders = reminderRepository.getAll()
        if (enabled) {
            ReminderScheduler.schedule(this, updated)
            ttsManager.speakSystemMessage("${updated.title} hatırlatıcısı açıldı.")
        } else {
            ReminderScheduler.cancel(this, updated)
            ReminderNotificationHelper.cancelNotification(this, updated)
            ttsManager.speakSystemMessage("${updated.title} hatırlatıcısı kapatıldı.")
        }
    }

    private fun deleteReminder(item: ReminderItem) {
        ReminderScheduler.cancel(this, item)
        ReminderNotificationHelper.cancelNotification(this, item)
        reminderRepository.delete(item.id)
        reminders = reminderRepository.getAll()
        if (activeAlertReminder?.id == item.id) {
            activeAlertReminder = null
        }
        ttsManager.speakSystemMessage("${item.title} hatırlatıcısı silindi.")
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
        val msg = if (item.type == ReminderType.MEDICATION) {
            "${item.title} ilacı alındı olarak işaretlendi."
        } else {
            "${item.title} randevusu tamamlandı olarak işaretlendi."
        }
        ttsManager.speakSystemMessage(msg)
    }

    private fun snoozeReminder(item: ReminderItem, minutes: Int) {
        ReminderNotificationHelper.cancelNotification(this, item)
        ReminderScheduler.scheduleSnooze(this, item, minutes)
        activeAlertReminder = null
        ttsManager.speakSystemMessage("${item.title} $minutes dakika ertelendi.")
    }

    private fun navigateToReminder(item: ReminderItem) {
        val destination = item.location?.takeIf { it.isNotBlank() } ?: item.title
        ReminderNotificationHelper.cancelNotification(this, item)
        ttsManager.speakSystemMessage("$destination için Google Haritalar yürüyüş rotası açılıyor.")
        GoogleMapsLauncher.openWalkingDirections(this, destination)
    }

    private fun readRemindersAloud() {
        val active = reminders.filter { it.enabled }
        if (active.isEmpty()) {
            ttsManager.speakSystemMessage("Kayıtlı aktif hatırlatıcınız yok.")
            return
        }
        val sentence = active.joinToString(". ") { it.spokenDescription() }
        ttsManager.speakSystemMessage("${active.size} aktif hatırlatıcınız var. $sentence.")
    }

    override fun onDestroy() {
        super.onDestroy()
        voiceListener.stop()
        objectDetectorHelper?.close()
        objectDetectorHelper = null
        distanceProvider.close()
    }
}
