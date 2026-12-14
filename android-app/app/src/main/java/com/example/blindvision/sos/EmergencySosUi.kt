package com.example.blindvision.sos

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties

@Composable
fun SosCountdownDialog(
    secondsRemaining: Int,
    reasonText: String,
    contactSummary: String,
    onCancelIamOkay: () -> Unit,
    onSendNow: () -> Unit
) {
    Dialog(
        onDismissRequest = onCancelIamOkay,
        properties = DialogProperties(
            usePlatformDefaultWidth = false,
            dismissOnBackPress = true,
            dismissOnClickOutside = false
        )
    ) {
        Surface(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            shape = RoundedCornerShape(26.dp),
            color = Color(0xFF1F0808),
            border = BorderStroke(4.dp, Color(0xFFFF1744))
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(22.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                Text(
                    text = "ACİL DURUM / DÜŞME ALGILANDI",
                    color = Color(0xFFFF5252),
                    fontSize = 19.sp,
                    fontWeight = FontWeight.ExtraBold,
                    textAlign = TextAlign.Center
                )

                Text(
                    text = "$secondsRemaining",
                    color = Color(0xFFFFD600),
                    fontSize = 64.sp,
                    fontWeight = FontWeight.Black,
                    textAlign = TextAlign.Center
                )

                Text(
                    text = "$reasonText\nİptal etmek için \"İyiyim\" deyin veya aşağıdaki yeşil butona dokunun.",
                    color = Color.White,
                    fontSize = 16.sp,
                    lineHeight = 22.sp,
                    textAlign = TextAlign.Center
                )

                Text(
                    text = "Acil kişi: $contactSummary",
                    color = Color(0xFFFFCCBC),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    textAlign = TextAlign.Center
                )

                // Giant accessible cancel button
                Button(
                    onClick = onCancelIamOkay,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(86.dp)
                        .semantics {
                            contentDescription = "İyiyim, acil durum alarmını iptal et"
                        },
                    shape = RoundedCornerShape(20.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = Color(0xFF00E676),
                        contentColor = Color.Black
                    ),
                    border = BorderStroke(3.dp, Color.White)
                ) {
                    Text(
                        text = "İYİYİM • İPTAL ET",
                        fontSize = 22.sp,
                        fontWeight = FontWeight.Black
                    )
                }

                Button(
                    onClick = onSendNow,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(56.dp)
                        .semantics {
                            contentDescription = "Beklemeden şimdi acil yardım mesajı gönder"
                        },
                    shape = RoundedCornerShape(16.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = Color(0xFFD50000),
                        contentColor = Color.White
                    ),
                    border = BorderStroke(2.dp, Color(0xFFFFD600))
                ) {
                    Text(
                        text = "ŞİMDİ YARDIM ÇAĞIR",
                        fontSize = 17.sp,
                        fontWeight = FontWeight.ExtraBold
                    )
                }
            }
        }
    }
}

@Composable
fun EmergencySettingsDialog(
    initialConfig: EmergencyConfig,
    isAccelerometerAvailable: Boolean,
    onDismiss: () -> Unit,
    onSave: (EmergencyConfig) -> Unit,
    onTestFallAlert: () -> Unit
) {
    var name by remember { mutableStateOf(initialConfig.contactName) }
    var phone by remember { mutableStateOf(initialConfig.contactPhone) }
    var fallEnabled by remember { mutableStateOf(initialConfig.fallDetectionEnabled) }

    val fieldColors = OutlinedTextFieldDefaults.colors(
        focusedTextColor = Color.White,
        unfocusedTextColor = Color.White,
        focusedBorderColor = Color(0xFFFF5252),
        unfocusedBorderColor = Color(0xFF546E7A),
        focusedLabelColor = Color(0xFFFF8A80),
        unfocusedLabelColor = Color(0xFFB0BEC5)
    )

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Surface(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            shape = RoundedCornerShape(24.dp),
            color = Color(0xFF12151C),
            border = BorderStroke(2.dp, Color(0xFFFF5252))
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(18.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = "Acil Durum (SOS) & Düşme",
                        color = Color(0xFFFF5252),
                        fontSize = 19.sp,
                        fontWeight = FontWeight.ExtraBold
                    )
                    TextButton(onClick = onDismiss) {
                        Text("Kapat", color = Color.White, fontWeight = FontWeight.Bold)
                    }
                }

                Text(
                    text = "Düşme algılandığında veya sesle \"Acil durum\" dendiğinde 15 sn geri sayım başlar; iptal edilmezse aşağıdaki kişiye GPS konumlu SMS gönderilir.",
                    color = Color(0xFFCFD8DC),
                    fontSize = 13.sp,
                    lineHeight = 18.sp
                )

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = "İvmeölçer Düşme Algılama",
                            color = Color.White,
                            fontSize = 15.sp,
                            fontWeight = FontWeight.Bold
                        )
                        Text(
                            text = if (isAccelerometerAvailable) {
                                "Serbest düşme + darbe + hareketsizlik (3 aşamalı)"
                            } else {
                                "Bu cihazda ivmeölçer bulunamadı"
                            },
                            color = Color(0xFF90A4AE),
                            fontSize = 12.sp
                        )
                    }
                    Switch(
                        checked = fallEnabled && isAccelerometerAvailable,
                        enabled = isAccelerometerAvailable,
                        onCheckedChange = { fallEnabled = it }
                    )
                }

                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    label = { Text("Acil Kişi Adı (örn. Annem / Ahmet)") },
                    singleLine = true,
                    colors = fieldColors,
                    modifier = Modifier.fillMaxWidth()
                )

                OutlinedTextField(
                    value = phone,
                    onValueChange = { phone = it },
                    label = { Text("Telefon Numarası (örn. 05XX XXX XX XX)") },
                    singleLine = true,
                    colors = fieldColors,
                    modifier = Modifier.fillMaxWidth()
                )

                Spacer(modifier = Modifier.height(2.dp))

                Button(
                    onClick = {
                        onSave(
                            EmergencyConfig(
                                contactName = name.trim(),
                                contactPhone = phone.trim(),
                                fallDetectionEnabled = fallEnabled
                            )
                        )
                    },
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(52.dp),
                    shape = RoundedCornerShape(14.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = Color(0xFF00E676),
                        contentColor = Color.Black
                    )
                ) {
                    Text("Acil Kişiyi Kaydet", fontSize = 16.sp, fontWeight = FontWeight.ExtraBold)
                }

                Button(
                    onClick = {
                        onSave(
                            EmergencyConfig(
                                contactName = name.trim(),
                                contactPhone = phone.trim(),
                                fallDetectionEnabled = fallEnabled
                            )
                        )
                        onTestFallAlert()
                    },
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(48.dp),
                    shape = RoundedCornerShape(14.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = Color(0xFFFFD600),
                        contentColor = Color.Black
                    )
                ) {
                    Text("Düşme Alarmını Test Et (15 sn)", fontSize = 14.sp, fontWeight = FontWeight.ExtraBold)
                }
            }
        }
    }
}
