package com.tlparasayar.app

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.lifecycle.viewmodel.compose.viewModel
import com.tlparasayar.app.ui.MainScreen
import com.tlparasayar.app.ui.MoneyViewModel
import com.tlparasayar.app.ui.theme.TLParaSayarTheme

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            TLParaSayarTheme {
                val viewModel: MoneyViewModel = viewModel()
                MainScreen(viewModel = viewModel)
            }
        }
    }
}
