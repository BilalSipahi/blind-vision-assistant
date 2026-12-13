package com.example.blindvision

import android.Manifest
import android.content.pm.PackageManager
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
import com.example.blindvision.tts.AccessibleTtsManager
import com.example.blindvision.ui.MainScreen

class MainActivity : AppCompatActivity() {

    private var hasCameraPermission by mutableStateOf(false)
    private var objectDetectorHelper: ObjectDetectorHelper? = null
    private var detectorInitError: String? = null

    private lateinit var distanceProvider: DistanceProvider
    private lateinit var decisionEngine: NavigationDecisionEngine
    private lateinit var ttsManager: AccessibleTtsManager

    private val requestCameraPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        hasCameraPermission = granted
        if (!granted) {
            ttsManager.speakSystemMessage("Kamera izni verilmedi. Lütfen kamera izni verin.")
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        distanceProvider = CameraHeuristicDistanceProvider()
        decisionEngine = NavigationDecisionEngine(distanceProvider = distanceProvider)
        ttsManager = AccessibleTtsManager(context = this, lifecycle = lifecycle)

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

        setContent {
            MainScreen(
                hasCameraPermission = hasCameraPermission,
                onRequestCameraPermission = {
                    requestCameraPermissionLauncher.launch(Manifest.permission.CAMERA)
                },
                detector = objectDetectorHelper,
                detectorError = detectorInitError,
                decisionEngine = decisionEngine,
                ttsManager = ttsManager
            )
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        objectDetectorHelper?.close()
        objectDetectorHelper = null
        distanceProvider.close()
    }
}
