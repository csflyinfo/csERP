package com.erp.sales.sales_app

import android.Manifest
import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.hardware.fingerprint.FingerprintManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.MediaStore
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * 仅响应业务员主动点击的系统相机/相册采集、拨号、外部地图导航与单次定位，
 * 不进行后台拍照、后台定位、轨迹采集或位置缓存。
 */
class MainActivity : FlutterActivity() {
    private val channelName = "sales_app/receipt_proof"
    private val deviceChannelName = "sales_app/native_device"
    private val cameraRequest = 4101
    private val galleryRequest = 4102
    private val cameraPermissionRequest = 4103
    private val locationPermissionRequest = 4104

    private var pendingResult: MethodChannel.Result? = null
    private var pendingRawFile: File? = null
    private var pendingCameraUri: Uri? = null
    private var pendingMaxDimension = 1920
    private var pendingQuality = 85

    private val mainHandler = Handler(Looper.getMainLooper())

    /** 单次定位请求状态；同一时刻只允许一个请求，结果只回一次。 */
    private var pendingLocationResult: MethodChannel.Result? = null
    private var pendingLocationListener: LocationListener? = null
    private var pendingLocationTimeoutRunnable: Runnable? = null
    private var pendingLocationTimeoutMs = 15_000L
    private val maxLocationAgeMs = 120_000L
    private val maxLocationFutureSkewMs = 60_000L
    private var pendingBiometricResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                if (call.method != "pickImage") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (pendingResult != null) {
                    result.error("already_active", "上一次图片选择尚未结束", null)
                    return@setMethodCallHandler
                }
                pendingResult = result
                pendingMaxDimension = (call.argument<Number>("maxDimension")?.toInt() ?: 1920)
                    .coerceIn(320, 4096)
                pendingQuality = (call.argument<Number>("quality")?.toInt() ?: 85).coerceIn(40, 100)
                if (call.argument<Boolean>("fromCamera") == true) {
                    requestCamera()
                } else {
                    openGallery()
                }
            }
        // 原生设备能力：拨号 / 外部地图导航 / 单次定位。Kotlin 异常统一映射为
        // Dart 可读的 error code + 中文 message，绝不在不可用时报成功。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, deviceChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "dial" -> dial(call.argument<String>("phone"), result)
                    "openMapNavigation" -> openMapNavigation(
                        call.argument<Double>("latitude"),
                        call.argument<Double>("longitude"),
                        call.argument<String>("label"),
                        result,
                    )
                    "shareText" -> shareText(
                        call.argument<String>("text"),
                        call.argument<String>("subject"),
                        result,
                    )
                    "getBiometricStatus" -> result.success(biometricStatus())
                    "authenticateBiometric" -> authenticateBiometric(
                        call.argument<String>("reason"),
                        result,
                    )
                    "getCurrentLocation" -> getCurrentLocation(
                        call.argument<Double>("timeoutSeconds") ?: 15.0,
                        result,
                    )
                    else -> result.notImplemented()
                }
            }
    }

    // ---------- 1. 拨号：ACTION_DIAL 打开系统拨号盘，不直接外呼、不申请 CALL_PHONE ----------

    private fun dial(phone: String?, result: MethodChannel.Result) {
        val clean = phone?.replace(Regex("[^0-9+#*;,]"), "")?.take(30).orEmpty()
        if (clean.isEmpty() || !clean.any { it.isDigit() }) {
            result.error("invalid_phone", "号码无效，无法拨号", null)
            return
        }
        try {
            val telUri = Uri.parse("tel:$clean")
            val dialIntent = Intent(Intent.ACTION_DIAL, telUri)
            var intent = dialIntent
            if (intent.resolveActivity(packageManager) == null) {
                // 个别机型默认拨号器只响应 ACTION_VIEW + tel:，兜底再探测一次
                val viewIntent = Intent(Intent.ACTION_VIEW, telUri)
                if (viewIntent.resolveActivity(packageManager) == null) {
                    result.error("no_dial_handler", "设备没有可用的拨号应用", null)
                    return
                }
                intent = viewIntent
            }
            startActivity(intent)
            result.success(true)
        } catch (e: Exception) {
            result.error("dial_failed", e.message ?: "无法打开拨号盘", null)
        }
    }

    // ---------- 2. 外部导航：geo: 系统地图 Intent，带真实经纬度与标签 ----------

    private fun openMapNavigation(
        latArg: Double?,
        lngArg: Double?,
        label: String?,
        result: MethodChannel.Result,
    ) {
        if (latArg == null || lngArg == null ||
            !latArg.isFinite() || !lngArg.isFinite() ||
            latArg < -90.0 || latArg > 90.0 ||
            lngArg < -180.0 || lngArg > 180.0
        ) {
            result.error("invalid_coordinates", "经纬度超出合法范围，无法导航", null)
            return
        }
        try {
            val qLabel = label?.take(120)
            val uri = Uri.parse("geo:$latArg,$lngArg").buildUpon().apply {
                appendQueryParameter(
                    "q",
                    if (qLabel.isNullOrBlank()) "$latArg,$lngArg" else "$latArg,$lngArg($qLabel)",
                )
            }.build()
            val intent = Intent(Intent.ACTION_VIEW, uri)
            if (intent.resolveActivity(packageManager) == null) {
                result.error("no_map_handler", "设备没有可用的地图应用，无法导航", null)
                return
            }
            startActivity(intent)
            result.success(true)
        } catch (e: Exception) {
            result.error("map_launch_failed", e.message ?: "无法打开地图导航", null)
        }
    }

    // ---------- 3. 系统分享：只发送当前页面已展示的单据文本 ----------

    private fun shareText(text: String?, subject: String?, result: MethodChannel.Result) {
        val content = text?.trim().orEmpty()
        if (content.isEmpty()) {
            result.error("empty_share_text", "分享内容不能为空", null)
            return
        }
        try {
            val sendIntent = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, content)
                if (!subject.isNullOrBlank()) putExtra(Intent.EXTRA_SUBJECT, subject.take(120))
            }
            startActivity(Intent.createChooser(sendIntent, subject?.take(120) ?: "分享单据"))
            result.success(true)
        } catch (e: Exception) {
            result.error("no_share_handler", e.message ?: "设备没有可用的分享应用", null)
        }
    }

    // ---------- 4. 系统指纹：指纹模板始终由 Android 安全组件管理 ----------

    @Suppress("DEPRECATION")
    private fun biometricStatus(): Map<String, Any> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return mapOf("available" to false, "reason" to "指纹登录需要 Android 9 及以上系统")
        }
        val manager = getSystemService(FingerprintManager::class.java)
            ?: return mapOf("available" to false, "reason" to "设备没有可用的指纹服务")
        if (!manager.isHardwareDetected) {
            return mapOf("available" to false, "reason" to "设备没有指纹硬件")
        }
        if (!manager.hasEnrolledFingerprints()) {
            return mapOf("available" to false, "reason" to "尚未录入指纹，请先在系统设置中录入")
        }
        return mapOf("available" to true, "reason" to "")
    }

    @Suppress("DEPRECATION")
    private fun authenticateBiometric(reason: String?, result: MethodChannel.Result) {
        if (pendingBiometricResult != null) {
            result.error("already_active", "上一次指纹验证尚未结束", null)
            return
        }
        val status = biometricStatus()
        if (status["available"] != true) {
            result.error("unavailable", status["reason"] as String, null)
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return
        pendingBiometricResult = result
        val cancellation = android.os.CancellationSignal()
        try {
            val prompt = android.hardware.biometrics.BiometricPrompt.Builder(this)
                .setTitle("指纹登录")
                .setSubtitle(reason?.take(100) ?: "验证指纹以恢复本机登录会话")
                .setNegativeButton("取消", mainExecutor) { _, _ ->
                    finishBiometric(false)
                }
                .build()
            prompt.authenticate(
                cancellation,
                mainExecutor,
                object : android.hardware.biometrics.BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(
                        authenticationResult: android.hardware.biometrics.BiometricPrompt.AuthenticationResult,
                    ) {
                        finishBiometric(true)
                    }

                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                        val pending = pendingBiometricResult ?: return
                        pendingBiometricResult = null
                        if (errorCode == android.hardware.biometrics.BiometricPrompt.BIOMETRIC_ERROR_CANCELED) {
                            pending.success(false)
                        } else {
                            pending.error("biometric_error", errString.toString(), errorCode)
                        }
                    }
                },
            )
        } catch (e: Exception) {
            pendingBiometricResult = null
            result.error("biometric_error", e.message ?: "无法调起系统指纹验证", null)
        }
    }

    private fun finishBiometric(authenticated: Boolean) {
        val result = pendingBiometricResult ?: return
        pendingBiometricResult = null
        result.success(authenticated)
    }

    // ---------- 5. 单次定位：仅 Dart 显式调用时请求权限并采集一次，无后台定位 ----------

    private fun getCurrentLocation(timeoutSeconds: Double, result: MethodChannel.Result) {
        if (pendingLocationResult != null) {
            result.error("already_active", "上一次定位请求尚未结束", null)
            return
        }
        pendingLocationResult = result
        val timeoutMs = (timeoutSeconds.coerceIn(3.0, 60.0) * 1000).toLong()
        pendingLocationTimeoutMs = timeoutMs

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            // minSdk 24，实际不会走到这里；防御分支
            finishLocationWithError("permission_denied", "定位权限被拒绝")
            return
        }

        val fineGranted = ContextCompat.checkSelfPermission(
            this, Manifest.permission.ACCESS_FINE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED
        val coarseGranted = ContextCompat.checkSelfPermission(
            this, Manifest.permission.ACCESS_COARSE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED

        if (!fineGranted && !coarseGranted) {
            // 等待用户处理系统权限弹窗不计入定位采集超时；授权后才启动计时。
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.ACCESS_FINE_LOCATION),
                locationPermissionRequest,
            )
            return
        }
        startSingleLocationUpdate(fineGranted, timeoutMs)
    }

    private fun startSingleLocationUpdate(fineGranted: Boolean, timeoutMs: Long) {
        if (pendingLocationResult == null) return
        val locationManager = getSystemService(LOCATION_SERVICE) as LocationManager
        val gpsEnabled = locationManager.isProviderEnabled(LocationManager.GPS_PROVIDER)
        val networkEnabled = locationManager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        // Android 9 起先校验定位总开关，再按权限选择 provider。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && !locationManager.isLocationEnabled) {
            finishLocationWithError("location_disabled", "系统定位服务未开启，请打开定位后重试")
            return
        }

        // GPS_PROVIDER 需要精定位权限；只有粗定位时只能用网络定位
        val usable = buildList {
            if (gpsEnabled) add(LocationManager.GPS_PROVIDER)
            if (networkEnabled) add(LocationManager.NETWORK_PROVIDER)
        }.filter { fineGranted || it == LocationManager.NETWORK_PROVIDER }
        if (usable.isEmpty()) {
            finishLocationWithError("location_disabled", "系统定位服务未开启，请打开定位后重试")
            return
        }
        val provider = usable.first()

        val listener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                handleLocationFix(location)
            }

            @Deprecated("Deprecated in Java")
            override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}

            override fun onProviderEnabled(provider: String) {}

            override fun onProviderDisabled(provider: String) {}
        }
        pendingLocationListener = listener
        scheduleLocationTimeout(timeoutMs)
        try {
            locationManager.requestSingleUpdate(provider, listener, Looper.getMainLooper())
        } catch (e: SecurityException) {
            finishLocationWithError("permission_denied", "定位权限被拒绝")
        } catch (e: Exception) {
            finishLocationWithError("no_provider", "设备当前没有可用的定位方式")
        }
    }

    private fun handleLocationFix(location: Location) {
        if (pendingLocationResult == null) return
        val lat = location.latitude
        val lng = location.longitude
        // 0,0 不是真实定位，继续等待真实 fix；缺失精度如实透传，由 Dart 判空
        if (!lat.isFinite() || !lng.isFinite() || (lat == 0.0 && lng == 0.0)) return
        val timestamp = freshLocationTimestamp(location) ?: return
        finishLocationWithSuccess(
            mapOf<String, Any>(
                "latitude" to lat,
                "longitude" to lng,
                "accuracy" to location.accuracy,
                "provider" to (location.provider ?: LocationManager.PASSIVE_PROVIDER),
                "timestamp" to timestamp,
            ),
        )
    }

    /**
     * 只接受新鲜的单次定位回调。优先用 elapsedRealtime 判断缓存年龄，
     * 再把采集时刻换算成 wall-clock；雷电 HAL 可能在新回调里保留旧 location.time，
     * 不能直接拿旧 wall-clock 当采集时间，也不能无条件用当前时间掩盖缓存。
     */
    private fun freshLocationTimestamp(location: Location): Long? {
        val wallNow = System.currentTimeMillis()
        val fixElapsedNanos = location.elapsedRealtimeNanos
        if (fixElapsedNanos > 0L) {
            val ageMs = (SystemClock.elapsedRealtimeNanos() - fixElapsedNanos) / 1_000_000L
            if (ageMs > maxLocationAgeMs || ageMs < -maxLocationFutureSkewMs) return null
            return wallNow - ageMs
        }
        if (location.time <= 0L) return null
        val ageMs = wallNow - location.time
        if (ageMs > maxLocationAgeMs || ageMs < -maxLocationFutureSkewMs) return null
        return location.time
    }

    private fun scheduleLocationTimeout(timeoutMs: Long) {
        pendingLocationTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        val runnable = Runnable {
            if (pendingLocationResult != null) {
                finishLocationWithError("timeout", "定位超时，请到开阔地带或检查定位开关后重试")
            }
        }
        pendingLocationTimeoutRunnable = runnable
        mainHandler.postDelayed(runnable, timeoutMs)
    }

    private fun finishLocationWithSuccess(data: Map<String, Any>) {
        val result = pendingLocationResult ?: return
        cancelLocationPending()
        pendingLocationResult = null
        result.success(data)
    }

    private fun finishLocationWithError(code: String, message: String) {
        val result = pendingLocationResult ?: return
        cancelLocationPending()
        pendingLocationResult = null
        result.error(code, message, null)
    }

    private fun cancelLocationPending() {
        pendingLocationTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        pendingLocationTimeoutRunnable = null
        pendingLocationListener?.let { listener ->
            (getSystemService(LOCATION_SERVICE) as? LocationManager)?.removeUpdates(listener)
        }
        pendingLocationListener = null
    }

    override fun onDestroy() {
        // Flutter 引擎销毁后 Dart 侧已不可达，丢弃未完成的定位请求，避免泄漏监听器
        cancelLocationPending()
        pendingLocationResult = null
        pendingBiometricResult = null
        super.onDestroy()
    }

    private fun requestCamera() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.CAMERA), cameraPermissionRequest)
            return
        }
        openCamera()
    }

    private fun openCamera() {
        try {
            val raw = File(proofDirectory(), "${UUID.randomUUID()}_raw.jpg")
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", raw)
            val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE)
                .putExtra(MediaStore.EXTRA_OUTPUT, uri)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            intent.clipData = ClipData.newRawUri("receipt_proof", uri)
            if (intent.resolveActivity(packageManager) == null) {
                finishWithError("no_available_camera", "设备没有可用相机")
                return
            }
            pendingRawFile = raw
            pendingCameraUri = uri
            startActivityForResult(intent, cameraRequest)
        } catch (e: Exception) {
            finishWithError("no_available_camera", e.message ?: "无法调起系统相机")
        }
    }

    private fun openGallery() {
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType("image/*")
            startActivityForResult(intent, galleryRequest)
        } catch (e: Exception) {
            finishWithError("photo_access_denied", e.message ?: "无法打开系统相册")
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        when (requestCode) {
            cameraPermissionRequest -> {
                if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                    openCamera()
                } else {
                    finishWithError("camera_access_denied", "相机权限被拒绝")
                }
            }
            locationPermissionRequest -> {
                if (pendingLocationResult == null) return // 超时已结束本次请求
                if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                    startSingleLocationUpdate(fineGranted = true, timeoutMs = pendingLocationTimeoutMs)
                } else {
                    // 拒绝且不再弹「再次询问」= 永久拒绝；首次拒绝仍可再次请求
                    val permanentlyDenied = !ActivityCompat.shouldShowRequestPermissionRationale(
                        this,
                        Manifest.permission.ACCESS_FINE_LOCATION,
                    )
                    if (permanentlyDenied) {
                        finishLocationWithError(
                            "permission_denied_forever",
                            "定位权限已被永久拒绝，请到系统设置中开启定位权限",
                        )
                    } else {
                        finishLocationWithError("permission_denied", "定位权限被拒绝")
                    }
                }
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != cameraRequest && requestCode != galleryRequest) return
        if (resultCode != Activity.RESULT_OK) {
            finishWithSuccess(null)
            return
        }
        if (requestCode == cameraRequest) {
            val raw = pendingRawFile
            if (raw == null || !raw.isFile || raw.length() == 0L) {
                finishWithError("picker_error", "相机未返回有效图片")
            } else {
                processAsync(raw)
            }
            return
        }
        val uri = data?.data
        if (uri == null) {
            finishWithError("photo_access_denied", "相册未返回可访问的图片")
            return
        }
        try {
            val raw = File(proofDirectory(), "${UUID.randomUUID()}_gallery")
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(raw).use { output -> input.copyTo(output) }
            } ?: throw IllegalArgumentException("无法读取所选图片")
            if (raw.length() == 0L) throw IllegalArgumentException("所选图片为空")
            pendingRawFile = raw
            processAsync(raw)
        } catch (e: Exception) {
            finishWithError("photo_access_denied", e.message ?: "无法读取所选图片")
        }
    }

    private fun processAsync(raw: File) {
        val maxDimension = pendingMaxDimension
        val quality = pendingQuality
        Thread {
            try {
                val output = compressImage(raw, maxDimension, quality)
                runOnUiThread { finishWithSuccess(output.absolutePath) }
            } catch (e: OutOfMemoryError) {
                runOnUiThread { finishWithError("picker_error", "图片过大，请换一张图片") }
            } catch (e: Exception) {
                runOnUiThread {
                    finishWithError("picker_error", e.message ?: "图片处理失败，请重新选择")
                }
            }
        }.start()
    }

    private fun compressImage(raw: File, maxDimension: Int, quality: Int): File {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(raw.absolutePath, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            throw IllegalArgumentException("所选文件不是有效图片")
        }
        val options = BitmapFactory.Options().apply {
            inSampleSize = 1
            while (max(bounds.outWidth / inSampleSize, bounds.outHeight / inSampleSize) >
                maxDimension * 2
            ) {
                inSampleSize *= 2
            }
        }
        var bitmap = BitmapFactory.decodeFile(raw.absolutePath, options)
            ?: throw IllegalArgumentException("图片解码失败，请更换图片")
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                val orientation = ExifInterface(raw.absolutePath).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL,
                )
                val degrees = when (orientation) {
                    ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                    ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                    ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                    else -> 0f
                }
                if (degrees != 0f) {
                    val rotated = Bitmap.createBitmap(
                        bitmap,
                        0,
                        0,
                        bitmap.width,
                        bitmap.height,
                        Matrix().apply { postRotate(degrees) },
                        true,
                    )
                    if (rotated != bitmap) {
                        bitmap.recycle()
                        bitmap = rotated
                    }
                }
            }
            val scale = minOf(1f, maxDimension.toFloat() / max(bitmap.width, bitmap.height))
            if (scale < 1f) {
                val scaled = Bitmap.createScaledBitmap(
                    bitmap,
                    (bitmap.width * scale).roundToInt().coerceAtLeast(1),
                    (bitmap.height * scale).roundToInt().coerceAtLeast(1),
                    true,
                )
                if (scaled != bitmap) {
                    bitmap.recycle()
                    bitmap = scaled
                }
            }
            val output = File(proofDirectory(), "${UUID.randomUUID()}.jpg")
            FileOutputStream(output).use { stream ->
                if (!bitmap.compress(Bitmap.CompressFormat.JPEG, quality, stream)) {
                    throw IllegalArgumentException("图片压缩失败")
                }
            }
            return output
        } finally {
            bitmap.recycle()
        }
    }

    private fun proofDirectory(): File = File(cacheDir, "receipt_proofs").apply { mkdirs() }

    private fun finishWithSuccess(path: String?) {
        val result = pendingResult ?: return
        clearPending()
        result.success(path)
    }

    private fun finishWithError(code: String, message: String) {
        val result = pendingResult ?: return
        clearPending()
        result.error(code, message, null)
    }

    private fun clearPending() {
        pendingResult = null
        pendingRawFile?.delete()
        pendingRawFile = null
        pendingCameraUri = null
    }
}
