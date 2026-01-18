package com.tela.core.vpn

import android.app.Notification
import android.app.Service
import android.content.Intent
import android.os.IBinder

class VpnForegroundService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    fun startForegroundService(notificationId: Int, notification: Notification) {
        startForeground(notificationId, notification)
    }
}
