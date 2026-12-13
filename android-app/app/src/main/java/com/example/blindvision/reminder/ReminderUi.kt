package com.example.blindvision.reminder

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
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
import androidx.compose.runtime.mutableIntStateOf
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
import java.util.Calendar

@Composable
fun ReminderManagerDialog(
    reminders: List<ReminderItem>,
    onDismiss: () -> Unit,
    onAddReminder: (ReminderItem) -> Unit,
    onToggleReminder: (ReminderItem, Boolean) -> Unit,
    onDeleteReminder: (ReminderItem) -> Unit,
    onNavigate: (ReminderItem) -> Unit,
    onReadAllAloud: () -> Unit,
    onStartVoiceCommand: () -> Unit
) {
    var showAddForm by remember { mutableStateOf(false) }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Surface(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 24.dp),
            shape = RoundedCornerShape(24.dp),
            color = Color(0xFF10141A),
            border = BorderStroke(2.dp, Color(0xFFFFD600))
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
                        text = "İlaç & Randevu Hatırlatıcı",
                        color = Color(0xFFFFD600),
                        fontSize = 20.sp,
                        fontWeight = FontWeight.ExtraBold
                    )
                    TextButton(onClick = onDismiss) {
                        Text(
                            text = "Kapat",
                            color = Color.White,
                            fontSize = 15.sp,
                            fontWeight = FontWeight.Bold
                        )
                    }
                }

                // Quick actions row (Voice Add + Read All + Manual Form Toggle)
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Button(
                        onClick = onStartVoiceCommand,
                        modifier = Modifier
                            .weight(1f)
                            .height(50.dp)
                            .semantics {
                                contentDescription = "Sesle hatırlatıcı ekle veya yönet"
                            },
                        shape = RoundedCornerShape(14.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = Color(0xFF00E5FF),
                            contentColor = Color.Black
                        ),
                        contentPadding = PaddingValues(horizontal = 8.dp)
                    ) {
                        Text("Sesle Ekle", fontSize = 14.sp, fontWeight = FontWeight.ExtraBold)
                    }

                    Button(
                        onClick = onReadAllAloud,
                        modifier = Modifier
                            .weight(1f)
                            .height(50.dp),
                        shape = RoundedCornerShape(14.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = Color(0xFFFFD600),
                            contentColor = Color.Black
                        ),
                        contentPadding = PaddingValues(horizontal = 8.dp)
                    ) {
                        Text("Sesli Oku", fontSize = 14.sp, fontWeight = FontWeight.ExtraBold)
                    }

                    Button(
                        onClick = { showAddForm = !showAddForm },
                        modifier = Modifier
                            .weight(1f)
                            .height(50.dp),
                        shape = RoundedCornerShape(14.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = if (showAddForm) Color(0xFF455A64) else Color(0xFF00E676),
                            contentColor = if (showAddForm) Color.White else Color.Black
                        ),
                        contentPadding = PaddingValues(horizontal = 8.dp)
                    ) {
                        Text(
                            text = if (showAddForm) "Listeye Dön" else "+ Yeni",
                            fontSize = 14.sp,
                            fontWeight = FontWeight.ExtraBold
                        )
                    }
                }

                if (showAddForm) {
                    AddReminderForm(
                        onSave = { item ->
                            onAddReminder(item)
                            showAddForm = false
                        }
                    )
                } else {
                    if (reminders.isEmpty()) {
                        Surface(
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(16.dp),
                            color = Color(0xFF1A222D)
                        ) {
                            Text(
                                text = "Henüz hatırlatıcı yok.\n\"Sesle Ekle\"ye basıp \"Her gün saat 9'da tansiyon ilacımı hatırlat\" diyebilirsiniz veya \"+ Yeni\" ile ekleyebilirsiniz.",
                                color = Color(0xFFDDE3EC),
                                fontSize = 14.sp,
                                lineHeight = 20.sp,
                                modifier = Modifier.padding(16.dp),
                                textAlign = TextAlign.Center
                            )
                        }
                    } else {
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(max = 360.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            items(reminders, key = { it.id }) { item ->
                                ReminderRowCard(
                                    item = item,
                                    onToggle = { enabled -> onToggleReminder(item, enabled) },
                                    onDelete = { onDeleteReminder(item) },
                                    onNavigate = { onNavigate(item) }
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ReminderRowCard(
    item: ReminderItem,
    onToggle: (Boolean) -> Unit,
    onDelete: () -> Unit,
    onNavigate: () -> Unit
) {
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        color = Color(0xFF1A222D),
        border = BorderStroke(
            width = 1.dp,
            color = if (item.type == ReminderType.MEDICATION) Color(0xFF00E676) else Color(0xFF40C4FF)
        )
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "${item.type.labelTr} • ${item.title}",
                        color = Color.White,
                        fontSize = 16.sp,
                        fontWeight = FontWeight.Bold
                    )
                    Text(
                        text = item.shortScheduleLabel(),
                        color = Color(0xFFFFD600),
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                    if (!item.location.isNullOrBlank()) {
                        Text(
                            text = "Konum: ${item.location}",
                            color = Color(0xFFB0BEC5),
                            fontSize = 12.sp
                        )
                    }
                }
                Switch(
                    checked = item.enabled,
                    onCheckedChange = onToggle
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (item.type == ReminderType.APPOINTMENT || !item.location.isNullOrBlank()) {
                    Button(
                        onClick = onNavigate,
                        modifier = Modifier
                            .weight(1f)
                            .height(40.dp),
                        shape = RoundedCornerShape(10.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = Color(0xFF1565C0),
                            contentColor = Color.White
                        ),
                        contentPadding = PaddingValues(horizontal = 8.dp)
                    ) {
                        Text("Götür", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                    }
                }
                Button(
                    onClick = onDelete,
                    modifier = Modifier
                        .weight(1f)
                        .height(40.dp),
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = Color(0xFFB71C1C),
                        contentColor = Color.White
                    ),
                    contentPadding = PaddingValues(horizontal = 8.dp)
                ) {
                    Text("Sil", fontSize = 13.sp, fontWeight = FontWeight.Bold)
                }
            }
        }
    }
}

@Composable
private fun AddReminderForm(onSave: (ReminderItem) -> Unit) {
    var selectedType by remember { mutableStateOf(ReminderType.MEDICATION) }
    var selectedRepeat by remember { mutableStateOf(ReminderRepeat.DAILY) }
    var selectedDay by remember { mutableIntStateOf(Calendar.MONDAY) }
    var title by remember { mutableStateOf("") }
    var location by remember { mutableStateOf("") }
    var hourText by remember { mutableStateOf("09") }
    var minuteText by remember { mutableStateOf("00") }

    val textFieldColors = OutlinedTextFieldDefaults.colors(
        focusedTextColor = Color.White,
        unfocusedTextColor = Color.White,
        focusedBorderColor = Color(0xFFFFD600),
        unfocusedBorderColor = Color(0xFF546E7A),
        focusedLabelColor = Color(0xFFFFD600),
        unfocusedLabelColor = Color(0xFFB0BEC5)
    )

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(Color(0xFF151B24), RoundedCornerShape(16.dp))
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        // Type toggle
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            ReminderType.entries.forEach { type ->
                val selected = type == selectedType
                Button(
                    onClick = {
                        selectedType = type
                        selectedRepeat = if (type == ReminderType.MEDICATION) {
                            ReminderRepeat.DAILY
                        } else {
                            ReminderRepeat.WEEKLY
                        }
                    },
                    modifier = Modifier.weight(1f),
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = if (selected) Color(0xFFFFD600) else Color(0xFF263238),
                        contentColor = if (selected) Color.Black else Color.White
                    )
                ) {
                    Text(type.labelTr, fontWeight = FontWeight.Bold)
                }
            }
        }

        OutlinedTextField(
            value = title,
            onValueChange = { title = it },
            label = {
                Text(if (selectedType == ReminderType.MEDICATION) "İlaç adı (örn. Tansiyon ilacı)" else "Randevu adı (örn. Şehir Hastanesi)")
            },
            singleLine = true,
            colors = textFieldColors,
            modifier = Modifier.fillMaxWidth()
        )

        if (selectedType == ReminderType.APPOINTMENT) {
            OutlinedTextField(
                value = location,
                onValueChange = { location = it },
                label = { Text("Konum / Hastane adı (Google Haritalar için)") },
                singleLine = true,
                colors = textFieldColors,
                modifier = Modifier.fillMaxWidth()
            )
        }

        // Time row
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            OutlinedTextField(
                value = hourText,
                onValueChange = { if (it.length <= 2 && it.all(Char::isDigit)) hourText = it },
                label = { Text("Saat (0-23)") },
                singleLine = true,
                colors = textFieldColors,
                modifier = Modifier.weight(1f)
            )
            OutlinedTextField(
                value = minuteText,
                onValueChange = { if (it.length <= 2 && it.all(Char::isDigit)) minuteText = it },
                label = { Text("Dakika (0-59)") },
                singleLine = true,
                colors = textFieldColors,
                modifier = Modifier.weight(1f)
            )
        }

        // Repeat selector
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            ReminderRepeat.entries.forEach { repeat ->
                val selected = repeat == selectedRepeat
                Button(
                    onClick = { selectedRepeat = repeat },
                    modifier = Modifier.weight(1f),
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = if (selected) Color(0xFF00E5FF) else Color(0xFF263238),
                        contentColor = if (selected) Color.Black else Color.White
                    ),
                    contentPadding = PaddingValues(horizontal = 4.dp, vertical = 6.dp)
                ) {
                    Text(repeat.labelTr, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                }
            }
        }

        if (selectedRepeat == ReminderRepeat.WEEKLY) {
            val days = listOf(
                Calendar.MONDAY to "Pzt",
                Calendar.TUESDAY to "Sal",
                Calendar.WEDNESDAY to "Çar",
                Calendar.THURSDAY to "Per",
                Calendar.FRIDAY to "Cum",
                Calendar.SATURDAY to "Cmt",
                Calendar.SUNDAY to "Paz"
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                days.forEach { (dayConst, label) ->
                    val selected = dayConst == selectedDay
                    Button(
                        onClick = { selectedDay = dayConst },
                        modifier = Modifier
                            .weight(1f)
                            .height(36.dp),
                        shape = RoundedCornerShape(8.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = if (selected) Color(0xFFFFD600) else Color(0xFF263238),
                            contentColor = if (selected) Color.Black else Color.White
                        ),
                        contentPadding = PaddingValues(0.dp)
                    ) {
                        Text(label, fontSize = 11.sp, fontWeight = FontWeight.Bold)
                    }
                }
            }
        }

        Spacer(modifier = Modifier.height(2.dp))

        Button(
            onClick = {
                val hour = (hourText.toIntOrNull() ?: 9).coerceIn(0, 23)
                val minute = (minuteText.toIntOrNull() ?: 0).coerceIn(0, 59)
                val cleanTitle = title.trim().ifEmpty {
                    if (selectedType == ReminderType.MEDICATION) "İlaç" else "Hastane Randevusu"
                }
                val cleanLocation = location.trim().ifEmpty {
                    if (selectedType == ReminderType.APPOINTMENT) cleanTitle else null
                }
                onSave(
                    ReminderItem(
                        title = cleanTitle,
                        type = selectedType,
                        repeat = selectedRepeat,
                        hour = hour,
                        minute = minute,
                        dayOfWeek = if (selectedRepeat == ReminderRepeat.WEEKLY) selectedDay else null,
                        location = cleanLocation,
                        enabled = true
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
            Text("Hatırlatıcıyı Kaydet", fontSize = 16.sp, fontWeight = FontWeight.ExtraBold)
        }
    }
}

@Composable
fun ActiveReminderAlertDialog(
    reminder: ReminderItem,
    onMarkTaken: () -> Unit,
    onSnooze: () -> Unit,
    onNavigate: () -> Unit,
    onDismiss: () -> Unit
) {
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Surface(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp),
            shape = RoundedCornerShape(24.dp),
            color = Color(0xFF14181F),
            border = BorderStroke(3.dp, Color(0xFFFFD600))
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Text(
                    text = if (reminder.type == ReminderType.MEDICATION) "İLAÇ HATIRLATMASI" else "RANDEVU HATIRLATMASI",
                    color = Color(0xFFFFD600),
                    fontSize = 18.sp,
                    fontWeight = FontWeight.ExtraBold,
                    textAlign = TextAlign.Center
                )
                Text(
                    text = reminder.alarmAnnouncement(),
                    color = Color.White,
                    fontSize = 17.sp,
                    lineHeight = 24.sp,
                    textAlign = TextAlign.Center
                )

                Button(
                    onClick = onMarkTaken,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(60.dp),
                    shape = RoundedCornerShape(16.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = Color(0xFF00E676),
                        contentColor = Color.Black
                    )
                ) {
                    Text(
                        text = if (reminder.type == ReminderType.MEDICATION) "Aldım" else "Tamam",
                        fontSize = 18.sp,
                        fontWeight = FontWeight.ExtraBold
                    )
                }

                Button(
                    onClick = onSnooze,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(56.dp),
                    shape = RoundedCornerShape(16.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = Color(0xFFFFD600),
                        contentColor = Color.Black
                    )
                ) {
                    Text(
                        text = "10 Dakika Ertele",
                        fontSize = 17.sp,
                        fontWeight = FontWeight.ExtraBold
                    )
                }

                if (reminder.type == ReminderType.APPOINTMENT || !reminder.location.isNullOrBlank()) {
                    Button(
                        onClick = onNavigate,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(56.dp),
                        shape = RoundedCornerShape(16.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = Color(0xFF2979FF),
                            contentColor = Color.White
                        )
                    ) {
                        Text(
                            text = "Google Haritalar'da Götür",
                            fontSize = 17.sp,
                            fontWeight = FontWeight.ExtraBold
                        )
                    }
                }
            }
        }
    }
}
