package com.aivexus.omniqualification

import android.app.ActivityManager
import android.content.Context
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.aivexus.omniqualification/memory"
        ).setMethodCallHandler { call, result ->
            if (call.method != "inspect") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            try {
                val manager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                val info = ActivityManager.MemoryInfo()
                manager.getMemoryInfo(info)
                result.success(mapOf(
                    "availableBytes" to info.availMem,
                    "totalBytes" to info.totalMem,
                    "thresholdBytes" to info.threshold,
                    "lowMemory" to info.lowMemory
                ))
            } catch (error: Exception) {
                result.error("MEMORY_INSPECT", error.message, null)
            }
        }
    }
}
