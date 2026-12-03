package com.example.smart_bell_app

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val PERMISSION_CHANNEL = "smart_bell/ble_permissions"
        private const val BLE_PERMISSION_REQUEST = 4101
    }

    private var pendingPermissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PERMISSION_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "requestBlePermissions" -> requestBlePermissions(result)
                else -> result.notImplemented()
            }
        }
    }

    private fun requestBlePermissions(result: MethodChannel.Result) {
        if (pendingPermissionResult != null) {
            result.error(
                "permission_request_active",
                "A Bluetooth permission request is already active.",
                null,
            )
            return
        }

        val missingPermissions = requiredBlePermissions().filter {
            checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
        }

        if (missingPermissions.isEmpty()) {
            result.success(true)
            return
        }

        pendingPermissionResult = result
        requestPermissions(missingPermissions.toTypedArray(), BLE_PERMISSION_REQUEST)
    }

    private fun requiredBlePermissions(): Array<String> = when {
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> arrayOf(
            Manifest.permission.BLUETOOTH_SCAN,
            Manifest.permission.BLUETOOTH_CONNECT,
        )
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.M -> arrayOf(
            Manifest.permission.ACCESS_FINE_LOCATION,
        )
        else -> emptyArray()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != BLE_PERMISSION_REQUEST) return

        val granted = grantResults.isNotEmpty() &&
            grantResults.all { it == PackageManager.PERMISSION_GRANTED }
        pendingPermissionResult?.success(granted)
        pendingPermissionResult = null
    }

    override fun onDestroy() {
        pendingPermissionResult?.error(
            "activity_destroyed",
            "The permission request was interrupted.",
            null,
        )
        pendingPermissionResult = null
        super.onDestroy()
    }
}
