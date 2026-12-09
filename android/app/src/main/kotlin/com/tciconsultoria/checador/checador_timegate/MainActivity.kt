package com.tciconsultoria.checador.checador_timegate

import android.content.Intent
import android.os.SystemClock
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "timegate/device_time"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getTimeSecurityState" -> {
                        val autoTime = Settings.Global.getInt(
                            contentResolver,
                            Settings.Global.AUTO_TIME,
                            0
                        ) == 1

                        val autoTimeZone = Settings.Global.getInt(
                            contentResolver,
                            Settings.Global.AUTO_TIME_ZONE,
                            0
                        ) == 1

                        val uptimeMs = SystemClock.elapsedRealtime()

                        result.success(
                            mapOf(
                                "platform" to "android",
                                "autoTimeEnabled" to autoTime,
                                "autoTimeZoneEnabled" to autoTimeZone,
                                "uptimeMs" to uptimeMs
                            )
                        )
                    }

                    "openDateSettings" -> {
                        val intent = Intent(Settings.ACTION_DATE_SETTINGS)
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }
    }
}