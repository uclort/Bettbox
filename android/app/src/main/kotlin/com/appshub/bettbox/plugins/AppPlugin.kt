package com.appshub.bettbox.plugins

import android.Manifest
import android.app.Activity
import android.app.ActivityManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.ApplicationInfo
import android.content.pm.ComponentInfo
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import android.provider.Settings
import android.util.Base64
import android.widget.Toast
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.content.getSystemService
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import com.appshub.bettbox.receivers.InstallResultReceiver
import com.appshub.bettbox.BettboxApplication
import com.appshub.bettbox.GlobalState
import com.appshub.bettbox.MainActivity
import com.appshub.bettbox.R
import com.appshub.bettbox.extensions.awaitResult
import com.appshub.bettbox.extensions.getActionIntent
import com.appshub.bettbox.models.Package
import com.appshub.bettbox.services.AppUpdateDownloadService
import com.appshub.bettbox.widget.HomeWidgets
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.Result
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.lang.ref.WeakReference
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import android.content.res.Configuration
import android.net.Uri
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable

class AppPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {

    private var activityRef: WeakReference<Activity>? = null
    private var cachedTaskId: Int? = null
    private lateinit var channel: MethodChannel
    private lateinit var scope: CoroutineScope
    private var vpnCallBack: (() -> Unit)? = null
    @Volatile
    private var packages: List<Package> = emptyList()
    private val packagesMutex = Mutex()
    private val chinaPackageCache = ConcurrentHashMap<String, Boolean>()

    private val iconCacheDir by lazy {
        File(BettboxApplication.getAppContext().noBackupFilesDir, "app_icons").apply {
            if (!exists()) mkdirs()
        }
    }

    companion object {
        private const val ICON_SIZE_DP = 48
        private const val VPN_PERMISSION_REQUEST_CODE = 1001
        private const val NOTIFICATION_PERMISSION_REQUEST_CODE = 1002
        // BETTBOX-CUSTOM: 权限页主动申请运行时权限，结果回传 Dart。
        private const val RUNTIME_PERMISSION_REQUEST_CODE = 1003
        // BETTBOX-CUSTOM: 一次性结果通知（「更新全部提供者」等）。
        private const val GENERAL_NOTIFICATION_CHANNEL_ID = "bettbox_general"
        private const val GENERAL_NOTIFICATION_ID = 0x4254
        // Android 17（API 37）新增本地网络权限，compileSdk 36 尚无常量，使用字面值。
        private const val LOCAL_NETWORK_PERMISSION = "android.permission.ACCESS_LOCAL_NETWORK"
        private const val LOCAL_NETWORK_MIN_SDK = 37
        // BETTBOX-CUSTOM: 1003 已用于权限页，上游通知后串行申请本地网络改用 1004。
        private const val LOCAL_NETWORK_PERMISSION_REQUEST_CODE = 1004
        private const val CACHE_MAX_FILES = 500
        private const val PNG_MAGIC_SIZE = 8
        private val activeChannels = CopyOnWriteArrayList<MethodChannel>()

        fun handleAppUpdateIntent(intent: Intent?) {
            if (intent?.getBooleanExtra(AppUpdateDownloadService.EXTRA_OPEN_UPDATE, false) != true) return
            AppUpdateDownloadService.markOpenRequested(BettboxApplication.getAppContext())
            activeChannels.forEach { channel ->
                channel.invokeMethod("appUpdateNotificationOpened", null)
            }
            intent.removeExtra(AppUpdateDownloadService.EXTRA_OPEN_UPDATE)
        }

        private val SKIP_PREFIX_LIST = listOf(
            "com.google", "com.android.chrome", "com.android.vending", "com.facebook",
            "com.instagram", "com.whatsapp", "com.twitter", "com.linkedin", "com.snapchat",
            "com.amazon", "com.microsoft", "com.apple", "com.dropbox", "com.mozilla",
            "com.brave", "com.duckduckgo", "com.vivaldi", "com.kiwibrowser",
            "org.torproject.torbrowser", "com.opera.browser", "com.lemon.browser",
            "net.waterfox", "ch.protonmail", "org.thoughtcrime.securesms", "org.telegram",
            "com.surfshark", "com.netflix", "com.spotify", "tv.twitch", "com.hulu",
            "com.disney", "com.hbo", "com.primevideo", "com.zhiliaoapp.musically",
            "com.nytimes", "bbc.mobile", "com.wsj", "com.bloomberg", "com.medium",
            "com.quora", "com.github", "io.github", "com.slack", "com.notion", "us.zoom",
            "com.discord", "com.reddit", "com.pinterest", "com.tumblr", "jp.naver.line",
            "com.skype", "com.box", "org.wikipedia", "com.gitlab", "com.openai",
            "com.valvesoftware", "com.roblox", "com.ea.gp", "com.ubisoft",
            "com.sogou.activity.src", "com.qihoo.browser", "com.qihoo.haosou",
            "com.liebao", "com.mx.browser", "com.browser2345", "com.ijinshan.browser",
            "com.quark.browser", "com.ylmf.androidclient", "mark.via", "com.xbrowser.play",
            "com.mycompany.app.soulbrowser", "com.hshentong.alook", "info.bmmk.mbrowser",
            "com.rainsee.browser", "com.liuzh.browser", "com.yuzhe.browser",
            "org.easyweb.browser", "any.browser", "us.spotco.fennec_dos",
            "app.grapheneos.vanadium", "org.ironfoxoss", "com.samsung.android.app.sbrowser",
            "com.mi.global.browser", "com.android.browser", "com.huawei.browser",
            "com.hihonor.browser", "com.heytap.browser", "com.coloros.browser",
            "com.oppo.browser", "com.vivo.browser", "com.bbk.browser", "com.meizu.browser",
            "com.meizu.mbrowser", "com.lenovo.browser", "com.zte.browser", "com.gionee.browser"
        )

        private val CHINA_APP_PREFIX_LIST = listOf(
            "com.tencent", "com.alibaba", "com.ali", "com.alipay", "com.taobao", "com.baidu",
            "com.iqiyi", "com.bytedance", "com.ss.android", "com.kuaishou", "com.smile.gifmaker",
            "com.xunmeng", "com.pinduoduo", "com.sankuai", "com.meituan", "com.jingdong",
            "com.jd", "tv.danmaku", "com.sina", "com.weibo", "com.sohu", "com.netease",
            "com.zhihu", "com.xingin", "com.huawei", "com.xiaomi", "com.miui", "com.oppo",
            "com.coloros", "com.oplus", "andes.oplus", "com.vivo", "com.bbk", "com.iqoo",
            "com.meizu", "com.flyme", "com.gionee", "cn.nubia", "com.zte", "com.lenovo",
            "com.oneplus", "com.qihoo", "com.360", "com.ijiami", "com.bangcle", "com.secneo",
            "com.kiwisec", "com.stub", "com.wrapper", "cn.securitystack", "com.mogosec",
            "com.secoen", "com.secshell", "com.umeng", "com.igexin", "cn.jpush", "cn.jiguang",
            "com.bugly", "com.mob", "cn.wps", "com.kingsoft", "com.xunlei", "com.unionpay",
            "com.cainiao", "com.sf", "com.sdu", "com.xiaojukeji", "com.autonavi", "com.amap",
            "com.chinamobile", "com.chinaunicom", "com.chinatelecom", "com.icbc", "com.ccb",
            "com.cmbchina", "com.mx", "com.qq", "app.eleven.com.fastfiletransfer",
            "org.localsend.localsend_app"
        )

        private val CHINA_APP_REGEX by lazy {
            ("(" + CHINA_APP_PREFIX_LIST.joinToString("|").replace(".", "\\.") + ").*").toRegex()
        }
    }

    private var isBlockNotification = false
    private var pendingPermissionResult: Result? = null
    private var isBlockLocalNetwork = false
    private var localNetworkResult: MethodChannel.Result? = null
    private var isActivityAttached = false

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        channel = MethodChannel(flutterPluginBinding.binaryMessenger, "app")
        channel.setMethodCallHandler(this)
        activeChannels.add(channel)
        scope.launch(Dispatchers.IO) { cleanIconCache() }
    }

    private fun createBitmapIcon(context: Context, resId: Int): IconCompat {
        val drawable = androidx.core.content.ContextCompat.getDrawable(context, resId)
            ?: return IconCompat.createWithResource(context, resId)
        val bitmap = android.graphics.Bitmap.createBitmap(
            if (drawable.intrinsicWidth <= 0) 108 else drawable.intrinsicWidth,
            if (drawable.intrinsicHeight <= 0) 108 else drawable.intrinsicHeight,
            android.graphics.Bitmap.Config.ARGB_8888
        )
        val canvas = android.graphics.Canvas(bitmap)
        drawable.setBounds(0, 0, canvas.width, canvas.height)
        drawable.draw(canvas)
        return IconCompat.createWithBitmap(bitmap)
    }

    private fun initShortcuts(labels: Map<*, *>) {
        val toggleShortcut = ShortcutInfoCompat.Builder(BettboxApplication.getAppContext(), "toggle")
            .setShortLabel(labels["toggle"]?.toString() ?: "Toggle")
            .setIcon(createBitmapIcon(BettboxApplication.getAppContext(), R.drawable.ic_shortcut_toggle))
            .setIntent(BettboxApplication.getAppContext().getActionIntent("CHANGE"))
            .build()

        val startShortcut = ShortcutInfoCompat.Builder(BettboxApplication.getAppContext(), "start")
            .setShortLabel(labels["start"]?.toString() ?: "Start")
            .setIcon(createBitmapIcon(BettboxApplication.getAppContext(), R.drawable.ic_shortcut_start))
            .setIntent(BettboxApplication.getAppContext().getActionIntent("START"))
            .build()

        val stopShortcut = ShortcutInfoCompat.Builder(BettboxApplication.getAppContext(), "stop")
            .setShortLabel(labels["stop"]?.toString() ?: "Stop")
            .setIcon(createBitmapIcon(BettboxApplication.getAppContext(), R.drawable.ic_shortcut_stop))
            .setIntent(BettboxApplication.getAppContext().getActionIntent("STOP"))
            .build()

        ShortcutManagerCompat.setDynamicShortcuts(
            BettboxApplication.getAppContext(), 
            listOf(startShortcut, stopShortcut, toggleShortcut)
        )
    }

    private fun isSystemInDarkMode(): Boolean {
        val nightModeFlags = BettboxApplication.getAppContext().resources.configuration.uiMode and
            Configuration.UI_MODE_NIGHT_MASK
        return nightModeFlags == Configuration.UI_MODE_NIGHT_YES
    }

    private fun isAndroidTV(): Boolean {
        val uiMode = BettboxApplication.getAppContext().resources.configuration.uiMode
        return (uiMode and Configuration.UI_MODE_TYPE_MASK) == Configuration.UI_MODE_TYPE_TELEVISION
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        activeChannels.remove(channel)
        channel.setMethodCallHandler(null)
        scope.cancel()
    }

    // BETTBOX-CUSTOM: 一次性结果通知（如「更新全部提供者」），单独的「提醒」渠道，点击回到应用。
    private fun showSystemNotification(title: String, body: String): Boolean {
        val context = BettboxApplication.getAppContext()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            context.getSystemService<NotificationManager>()?.createNotificationChannel(
                NotificationChannel(
                    GENERAL_NOTIFICATION_CHANNEL_ID,
                    "提醒",
                    NotificationManager.IMPORTANCE_DEFAULT,
                ).apply { description = "提供者更新结果等提醒" }
            )
        }
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingIntent = PendingIntent.getActivity(
            context,
            GENERAL_NOTIFICATION_ID,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(context, GENERAL_NOTIFICATION_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification_light)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .build()
        return runCatching {
            NotificationManagerCompat.from(context).notify(GENERAL_NOTIFICATION_ID, notification)
        }.isSuccess
    }

    private fun tip(message: String?) {
        if (GlobalState.flutterEngine == null) {
            Toast.makeText(BettboxApplication.getAppContext(), message, Toast.LENGTH_LONG).show()
        }
    }

    fun notifyInstallFailed() {
        if (!::channel.isInitialized) return
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            runCatching { channel.invokeMethod("installFailed", null) }
        }
    }

    fun invokeHomeWidget(method: String, argument: Any): Boolean {
        if (!::channel.isInitialized) return false
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            runCatching { channel.invokeMethod(method, argument) }
        }
        return true
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "updateHomeWidget" -> {
                val data = call.arguments as? String
                if (data != null) HomeWidgets.save(BettboxApplication.getAppContext(), data)
                result.success(null)
            }

            "hasHomeWidgets" -> {
                result.success(HomeWidgets.hasWidgets(BettboxApplication.getAppContext()))
            }

            "consumeHomeWidgetAction" -> {
                result.success(HomeWidgets.consumePendingAction())
            }

            "moveTaskToBack" -> {
                activityRef?.get()?.moveTaskToBack(true)
                result.success(true)
            }
            "exitApp" -> {
                result.success(true)
                android.os.Handler(android.os.Looper.getMainLooper()).post {
                    FlutterEngineCache.getInstance().remove(MainActivity.MAIN_ENGINE_ID)
                    GlobalState.flutterEngine = null
                    activityRef?.get()?.finishAndRemoveTask()
                    kotlin.system.exitProcess(0)
                }
            }
            "notifyLowMemory" -> {
                GlobalState.notifyLowMemory()
                result.success(true)
            }
            "updateExcludeFromRecents" -> {
                updateExcludeFromRecents(call.argument<Boolean>("value"))
                result.success(true)
            }
            "initShortcuts" -> {
                val labels = call.arguments as? Map<String, String> ?: emptyMap()
                initShortcuts(labels)
                result.success(true)
            }
            "getPackages" -> scope.launch {
                val forceRefresh = call.argument<Boolean>("forceRefresh") ?: false
                runCatching { result.success(getPackagesToList(forceRefresh)) }
                    .onFailure { result.error("GET_PACKAGES_FAILED", it.message, null) }
            }
            "getChinaPackageNames" -> scope.launch {
                runCatching { result.success(getChinaPackageNamesList()) }
                    .onFailure { result.error("GET_CHINA_PACKAGES_FAILED", it.message, null) }
            }
            "getPackageIcon" -> scope.launch {
                val packageName = call.argument<String>("packageName")
                val forceRefresh = call.argument<Boolean>("forceRefresh") ?: false
                val icon = runCatching {
                    packageName?.let { 
                        getPackageIconBytes(it, forceRefresh) 
                    } ?: getDefaultIconBytes()
                }.getOrNull() ?: getDefaultIconBytes()
                result.success(icon)
            }
            "getPackageIconPath" -> scope.launch {
                val packageName = call.argument<String>("packageName")
                val forceRefresh = call.argument<Boolean>("forceRefresh") ?: false
                val path = runCatching {
                    packageName?.let {
                        getPackageIconPath(it, forceRefresh)
                    }
                }.getOrNull()
                result.success(path)
            }
            "tip" -> {
                tip(call.argument<String>("message"))
                result.success(true)
            }
            "showSystemNotification" -> {
                result.success(
                    showSystemNotification(
                        call.argument<String>("title").orEmpty(),
                        call.argument<String>("body").orEmpty(),
                    )
                )
            }
            "getSelfLastUpdateTime" -> {
                result.success(getSelfLastUpdateTime())
            }
            "isIgnoringBatteryOptimizations" -> {
                result.success(isIgnoringBatteryOptimizations())
            }
            "requestIgnoreBatteryOptimizations" -> {
                requestIgnoreBatteryOptimizations()
                result.success(true)
            }
            "hasPackageListPermission" -> {
                result.success(hasPackageListPermission())
            }
            "requestPackageListPermission" -> {
                requestPackageListPermission()
                result.success(true)
            }
            "hasCameraPermission" -> {
                result.success(hasCameraPermission())
            }
            "requestLocalNetworkPermission" -> {
                requestLocalNetworkPermission(result)
            }
            "openAppSettings" -> {
                openAppSettings()
                result.success(true)
            }
            "openAppDetails" -> {
                val packageName = call.arguments as? String
                result.success(!packageName.isNullOrEmpty() && openAppDetails(packageName))
            }
            "installApk" -> scope.launch {
                val path = call.arguments as? String
                val installed = withContext(Dispatchers.IO) {
                    runCatching { path?.let(::installApk) ?: false }.getOrDefault(false)
                }
                result.success(installed)
            }
            "isAndroidTV" -> {
                result.success(isAndroidTV())
            }
            "requestNotificationPermission" -> {
                requestNotificationsPermission()
                result.success(true)
            }
            "startAppUpdateDownload" -> {
                result.success(
                    AppUpdateDownloadService.start(
                        context = BettboxApplication.getAppContext(),
                        url = call.argument<String>("url").orEmpty(),
                        fileName = call.argument<String>("fileName").orEmpty(),
                        releaseTag = call.argument<String>("releaseTag").orEmpty(),
                        checksum = call.argument<String>("checksum"),
                    )
                )
            }
            "getAppUpdateState" -> {
                result.success(AppUpdateDownloadService.getState(BettboxApplication.getAppContext()))
            }
            "retryAppUpdateDownload" -> {
                result.success(AppUpdateDownloadService.retry(BettboxApplication.getAppContext()))
            }
            "installDownloadedAppUpdate" -> {
                result.success(
                    AppUpdateDownloadService.install(
                        BettboxApplication.getAppContext(),
                        call.argument<String>("releaseTag").orEmpty(),
                    )
                )
            }
            "showAppUpdateNotification" -> {
                AppUpdateDownloadService.restoreNotification(BettboxApplication.getAppContext())
                result.success(true)
            }
            "consumeAppUpdateOpenRequest" -> {
                result.success(
                    AppUpdateDownloadService.consumeOpenRequested(
                        BettboxApplication.getAppContext(),
                    )
                )
            }
            "getAndroidId" -> {
                result.success(
                    Settings.Secure.getString(
                        BettboxApplication.getAppContext().contentResolver,
                        Settings.Secure.ANDROID_ID,
                    )
                )
            }
            "openFcmDiagnostics" -> {
                result.success(openFcmDiagnostics())
            }
            "getAppPermissionStates" -> {
                result.success(getAppPermissionStates())
            }
            "requestAppPermission" -> {
                requestAppPermission(call.argument<String>("id").orEmpty(), result)
            }
            else -> result.notImplemented()
        }
    }

    private fun installApk(path: String): Boolean {
        val file = File(path)
        if (!file.isFile) return false
        val context = BettboxApplication.getAppContext()
        val viewed = runCatching {
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.update", file)
            val intent = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
            context.startActivity(intent)
        }.isSuccess
        if (viewed) return true
        val installer = context.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(context.packageName)
        val sessionId = installer.createSession(params)
        installer.openSession(sessionId).use { session ->
            session.openWrite("base.apk", 0, file.length()).use { output ->
                file.inputStream().use { it.copyTo(output) }
                session.fsync(output)
            }
            val intent = Intent(context, InstallResultReceiver::class.java)
            val pendingIntent = PendingIntent.getBroadcast(
                context,
                sessionId,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
            )
            session.commit(pendingIntent.intentSender)
        }
        return true
    }

    private fun openFcmDiagnostics(): Boolean {
        val context = BettboxApplication.getAppContext()
        val intent = Intent().apply {
            component = ComponentName("com.google.android.gms", "com.google.android.gms.gcm.GcmDiagnostics")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return runCatching {
            context.startActivity(intent)
            true
        }.getOrElse { false }
    }

    private fun updateExcludeFromRecents(value: Boolean?) {
        val am = BettboxApplication.getAppContext().getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val task = am?.appTasks?.firstOrNull { task ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                task.taskInfo.taskId == activityRef?.get()?.taskId
            } else {
                @Suppress("DEPRECATION")
                task.taskInfo.id == activityRef?.get()?.taskId
            }
        }

        when (value) {
            true -> task?.setExcludeFromRecents(value)
            false -> task?.setExcludeFromRecents(value)
            null -> task?.setExcludeFromRecents(false)
        }
    }

    private fun getIconSizePx(): Int {
        val density = BettboxApplication.getAppContext().resources.displayMetrics.density
        return (ICON_SIZE_DP * density).toInt().coerceAtLeast(1)
    }

    private fun drawableToPngBytes(drawable: Drawable, sizePx: Int): ByteArray {
        val bitmap = Bitmap.createBitmap(sizePx, sizePx, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, sizePx, sizePx)
        drawable.draw(canvas)
        return java.io.ByteArrayOutputStream().use { outputStream ->
            bitmap.compress(Bitmap.CompressFormat.PNG, 80, outputStream)
            bitmap.recycle()
            outputStream.toByteArray()
        }
    }

    private fun getDefaultIconBytes(): ByteArray? = runCatching {
        drawableToPngBytes(BettboxApplication.getAppContext().packageManager.defaultActivityIcon, getIconSizePx())
    }.getOrNull()

    private fun isPngBytes(bytes: ByteArray): Boolean {
        if (bytes.size < PNG_MAGIC_SIZE) return false
        val magic = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
        return bytes.take(PNG_MAGIC_SIZE).toByteArray().contentEquals(magic)
    }

    private suspend fun ensurePackageIconFile(packageName: String, forceRefresh: Boolean = false): File? =
        withContext(Dispatchers.IO) {
            val pm = BettboxApplication.getAppContext().packageManager ?: return@withContext null
            runCatching {
                val packageInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    pm.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0))
                } else {
                    pm.getPackageInfo(packageName, 0)
                }
                val lastUpdateTime = packageInfo?.lastUpdateTime ?: 0L
                val cacheKey = "${packageName}_${lastUpdateTime}"
                val cacheFile = File(iconCacheDir, cacheKey)

                if (forceRefresh && cacheFile.exists() && (System.currentTimeMillis() - lastUpdateTime) < 24 * 60 * 60 * 1000) {
                    cacheFile.delete()
                }

                if (cacheFile.exists() && cacheFile.length() > 0) {
                    if (isPngBytes(cacheFile.readBytes())) return@withContext cacheFile
                    cacheFile.delete()
                }

                iconCacheDir.listFiles()?.forEach { if (it.name.startsWith("${packageName}_") && it.name != cacheKey) it.delete() }

                pm.getApplicationIcon(packageName)?.let { drawable ->
                    val bytes = drawableToPngBytes(drawable, getIconSizePx())
                    val tempFile = File(iconCacheDir, ".tmp_${cacheKey}_${System.nanoTime()}")
                    if (runCatching { tempFile.writeBytes(bytes) }.isFailure) {
                        tempFile.delete()
                        return@withContext null
                    }
                    if (!tempFile.renameTo(cacheFile)) {
                        tempFile.delete()
                        return@withContext cacheFile.takeIf { it.exists() && it.length() > 0 }
                    }
                    return@withContext cacheFile
                }
            }
            null
        }

    private suspend fun getPackageIconPath(packageName: String, forceRefresh: Boolean = false): String? =
        ensurePackageIconFile(packageName, forceRefresh)?.absolutePath

    private suspend fun getPackageIconBytes(packageName: String, forceRefresh: Boolean = false): ByteArray? =
        ensurePackageIconFile(packageName, forceRefresh)?.let { file ->
            withContext(Dispatchers.IO) {
                runCatching {
                    val bytes = file.readBytes()
                    if (isPngBytes(bytes)) bytes else null
                }.getOrNull()
            }
        }

    private suspend fun getPackages(forceRefresh: Boolean = false): List<Package> = packagesMutex.withLock {
        if (!forceRefresh && packages.isNotEmpty()) return@withLock packages
        packages = withContext(Dispatchers.IO) { loadPackages() }
        packages
    }

    private suspend fun loadPackages(): List<Package> = coroutineScope {
        val pm = BettboxApplication.getAppContext().packageManager ?: return@coroutineScope emptyList()
        val selfPackageName = BettboxApplication.getAppContext().packageName
        val packageInfos = pm.getInstalledPackages(0)
        val chunkSize = packageInfos.size / Runtime.getRuntime().availableProcessors() + 1

        packageInfos.chunked(chunkSize).map { chunk ->
            async {
                chunk.mapNotNull { packageInfo ->
                    val packageName = packageInfo.packageName ?: return@mapNotNull null
                    if (packageName == selfPackageName) return@mapNotNull null
                    val appInfo = packageInfo.applicationInfo ?: return@mapNotNull null

                    val label = runCatching { appInfo.loadLabel(pm).toString() }.getOrDefault(packageName)
                    val system = (appInfo.flags and ApplicationInfo.FLAG_SYSTEM) != 0
                    val internet = runCatching {
                        pm.checkPermission(Manifest.permission.INTERNET, packageName) == PackageManager.PERMISSION_GRANTED
                    }.getOrDefault(false)
                    val firstInstallTime = packageInfo.firstInstallTime
                    val lastUpdateTime = packageInfo.lastUpdateTime.takeIf { it > 0 } ?: firstInstallTime

                    Package(packageName, label, system, internet, firstInstallTime, lastUpdateTime)
                }
            }
        }.awaitAll().flatten()
    }

    private suspend fun getPackagesToList(forceRefresh: Boolean = false): List<Map<String, Any>> =
        getPackages(forceRefresh).map {
            mapOf(
                "packageName" to it.packageName,
                "label" to it.label,
                "system" to it.system,
                "internet" to it.internet,
                "firstInstallTime" to it.firstInstallTime,
                "lastUpdateTime" to it.lastUpdateTime
            )
        }

    private suspend fun getChinaPackageNamesList(): List<String> =
        getPackages().map { it.packageName }.filter { isChinaPackage(it) }

    private fun cleanIconCache() {
        runCatching {
            iconCacheDir.listFiles()?.takeIf { it.size > CACHE_MAX_FILES }?.let { files ->
                files.sortedBy { it.lastModified() }.take(files.size - CACHE_MAX_FILES).forEach { it.delete() }
            }
        }
    }

    fun requestVpnPermission(callBack: () -> Unit) {
        vpnCallBack = callBack
        val intent = runCatching { VpnService.prepare(BettboxApplication.getAppContext()) }.getOrNull()
        if (intent != null) {
            val activity = activityRef?.get()
            if (activity != null) {
                runCatching {
                    activity.startActivityForResult(intent, VPN_PERMISSION_REQUEST_CODE)
                }.onFailure { e ->
                    android.util.Log.e("AppPlugin", "startActivityForResult for VPN permission failed: ${e.message}")
                    vpnCallBack?.invoke()
                }
                return
            }
        }
        vpnCallBack?.invoke()
    }

    // BETTBOX-CUSTOM: 启动时把通知与 Android 17 本地网络权限合并为一次系统申请。
    // 以 checkSelfPermission 实际结果为准：实测 Android 17 上 targetSdk 36 仍可能未授予。
    fun requestStartupPermissions() {
        if (isBlockNotification) return
        val activity = activityRef?.get() ?: return
        val permissions = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                !isPermissionGranted(Manifest.permission.POST_NOTIFICATIONS)
            ) {
                add(Manifest.permission.POST_NOTIFICATIONS)
            }
            if (isLocalNetworkPermissionApplicable() && !isPermissionGranted(LOCAL_NETWORK_PERMISSION)) {
                add(LOCAL_NETWORK_PERMISSION)
            }
        }
        if (permissions.isEmpty()) return
        ActivityCompat.requestPermissions(
            activity,
            permissions.toTypedArray(),
            NOTIFICATION_PERMISSION_REQUEST_CODE,
        )
    }

    private fun isPermissionGranted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(BettboxApplication.getAppContext(), permission) ==
            PackageManager.PERMISSION_GRANTED

    private fun isPermissionDeclared(permission: String): Boolean = runCatching {
        val context = BettboxApplication.getAppContext()
        val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.packageManager.getPackageInfo(
                context.packageName,
                PackageManager.PackageInfoFlags.of(PackageManager.GET_PERMISSIONS.toLong()),
            )
        } else {
            context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS)
        }
        info.requestedPermissions?.contains(permission) == true
    }.getOrDefault(false)

    private fun isLocalNetworkPermissionApplicable(): Boolean =
        Build.VERSION.SDK_INT >= LOCAL_NETWORK_MIN_SDK && isPermissionDeclared(LOCAL_NETWORK_PERMISSION)

    private fun canRequestPackageInstalls(): Boolean =
        BettboxApplication.getAppContext().packageManager.canRequestPackageInstalls()

    // kind: runtime 运行时弹窗；special 需跳转系统设置；install 安装即授予。
    // applicable 为 false 表示当前系统版本不需要该权限。
    private fun getAppPermissionStates(): List<Map<String, Any>> {
        fun entry(id: String, kind: String, applicable: Boolean, granted: Boolean) = mapOf(
            "id" to id,
            "kind" to kind,
            "applicable" to applicable,
            "granted" to (granted || !applicable),
        )
        val sdk = Build.VERSION.SDK_INT
        return buildList {
            add(entry(
                "vpn", "special", true,
                runCatching { VpnService.prepare(BettboxApplication.getAppContext()) == null }.getOrDefault(false),
            ))
            add(entry(
                "localNetwork", "runtime", isLocalNetworkPermissionApplicable(),
                isPermissionGranted(LOCAL_NETWORK_PERMISSION),
            ))
            add(entry(
                "notification", "runtime", sdk >= Build.VERSION_CODES.TIRAMISU,
                isPermissionGranted(Manifest.permission.POST_NOTIFICATIONS),
            ))
            add(entry("batteryOptimization", "special", true, isIgnoringBatteryOptimizations()))
            add(entry("packageList", "special", sdk >= Build.VERSION_CODES.R, hasPackageListPermission()))
            // BETTBOX-CUSTOM: 上游 v1.19.9 起 minSdk 降到 24；按应用授予的「安装未知应用」从 Android 8 开始，
            // 之前只有系统全局开关（canRequestPackageInstalls 为 API 26，低版本调用会崩溃）。
            val installApplicable = sdk >= Build.VERSION_CODES.O
            add(entry(
                "installPackages", "special", installApplicable,
                installApplicable && canRequestPackageInstalls(),
            ))
            if (isPermissionDeclared(Manifest.permission.CAMERA)) {
                add(entry("camera", "runtime", true, hasCameraPermission()))
            }
            add(entry("internet", "install", true, isPermissionGranted(Manifest.permission.INTERNET)))
            add(entry(
                "networkState", "install", true,
                isPermissionGranted(Manifest.permission.ACCESS_NETWORK_STATE),
            ))
            add(entry(
                "foregroundService", "install", true,
                isPermissionGranted(Manifest.permission.FOREGROUND_SERVICE),
            ))
            add(entry(
                "bootCompleted", "install", true,
                isPermissionGranted(Manifest.permission.RECEIVE_BOOT_COMPLETED),
            ))
        }
    }

    private fun requestAppPermission(id: String, result: Result) {
        when (id) {
            "vpn" -> {
                requestVpnPermission {}
                result.success(true)
            }
            "localNetwork" -> requestRuntimePermission(LOCAL_NETWORK_PERMISSION, result)
            "notification" -> requestRuntimePermission(Manifest.permission.POST_NOTIFICATIONS, result)
            "camera" -> requestRuntimePermission(Manifest.permission.CAMERA, result)
            "batteryOptimization" -> {
                requestIgnoreBatteryOptimizations()
                result.success(true)
            }
            "packageList" -> {
                requestPackageListPermission()
                result.success(true)
            }
            "installPackages" -> {
                val context = BettboxApplication.getAppContext()
                val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).apply {
                    data = Uri.parse("package:${context.packageName}")
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                runCatching { context.startActivity(intent) }.onFailure { openAppSettings() }
                result.success(true)
            }
            else -> {
                openAppSettings()
                result.success(true)
            }
        }
    }

    // 返回值：true 已授权；false 被拒绝（含“不再询问”时系统不弹窗直接拒绝）。
    private fun requestRuntimePermission(permission: String, result: Result) {
        if (isPermissionGranted(permission)) {
            result.success(true)
            return
        }
        val activity = activityRef?.get()
        if (activity == null) {
            result.success(false)
            return
        }
        pendingPermissionResult?.success(false)
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(activity, arrayOf(permission), RUNTIME_PERMISSION_REQUEST_CODE)
    }

    fun requestNotificationsPermission() {
        val activity = activityRef?.get() ?: return
        val needsNotification = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            !isBlockNotification &&
            ContextCompat.checkSelfPermission(BettboxApplication.getAppContext(), Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        if (needsNotification) {
            ActivityCompat.requestPermissions(activity, arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFICATION_PERMISSION_REQUEST_CODE)
            return
        }
        requestLocalNetworkPermission()
    }

    private fun requestLocalNetworkPermission() {
        if (!isLocalNetworkPermissionApplicable() || isBlockLocalNetwork) return
        val activity = activityRef?.get() ?: return
        if (ContextCompat.checkSelfPermission(activity, LOCAL_NETWORK_PERMISSION) == PackageManager.PERMISSION_GRANTED) return
        ActivityCompat.requestPermissions(activity, arrayOf(LOCAL_NETWORK_PERMISSION), LOCAL_NETWORK_PERMISSION_REQUEST_CODE)
    }

    private fun requestLocalNetworkPermission(result: MethodChannel.Result) {
        val activity = activityRef?.get()
        if (Build.VERSION.SDK_INT < 37 || activity == null ||
            ContextCompat.checkSelfPermission(activity, LOCAL_NETWORK_PERMISSION) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        localNetworkResult?.success(false)
        localNetworkResult = result
        ActivityCompat.requestPermissions(activity, arrayOf(LOCAL_NETWORK_PERMISSION), LOCAL_NETWORK_PERMISSION_REQUEST_CODE)
    }

    suspend fun getText(text: String): String? = withContext(Dispatchers.Default) {
        channel.awaitResult<String>("getText", text)
    }

    private fun isChinaPackage(packageName: String): Boolean =
        chinaPackageCache.getOrPut(packageName) { isChinaPackageInternal(packageName) }

    private fun isChinaPackageInternal(packageName: String): Boolean {
        val context = BettboxApplication.getAppContext()
        val pm = context.packageManager ?: return false
        if (SKIP_PREFIX_LIST.any { packageName == it || packageName.startsWith("$it.") }) return false
        if (packageName.matches(CHINA_APP_REGEX)) return true
        if (isChinaCertificate(packageName, pm)) return true

        val flags = PackageManager.GET_ACTIVITIES or PackageManager.GET_SERVICES or PackageManager.GET_RECEIVERS or PackageManager.GET_PROVIDERS
        runCatching {
            val packageInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(flags.toLong()))
            } else {
                pm.getPackageInfo(packageName, flags)
            }
            val components = mutableListOf<ComponentInfo>().apply {
                packageInfo.services?.let { addAll(it) }
                packageInfo.activities?.let { addAll(it) }
                packageInfo.receivers?.let { addAll(it) }
                packageInfo.providers?.let { addAll(it) }
            }
            if (components.any { it.name.matches(CHINA_APP_REGEX) }) return true
        }
        return false
    }

    private fun isChinaCertificate(packageName: String, pm: PackageManager): Boolean = runCatching {
        val packageInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            pm.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(packageName, PackageManager.GET_SIGNATURES)
        }
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            packageInfo.signingInfo?.apkContentsSigners
        } else {
            @Suppress("DEPRECATION")
            packageInfo.signatures
        }
        signatures?.any { signature ->
            val cert = CertificateFactory.getInstance("X.509")
                .generateCertificate(java.io.ByteArrayInputStream(signature.toByteArray()))
            cert is X509Certificate && (cert.subjectDN.name.contains("C=CN", ignoreCase = true) ||
                cert.subjectDN.name.contains("C=86", ignoreCase = true))
        } == true
    }.getOrDefault(false)

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityRef = WeakReference(binding.activity)
        handleAppUpdateIntent(binding.activity.intent)
        if (!isActivityAttached) {
            isActivityAttached = true
            binding.addActivityResultListener(::onActivityResult)
            binding.addRequestPermissionsResultListener(::onRequestPermissionsResultListener)
        }
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activityRef = null
    }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activityRef = WeakReference(binding.activity)
    }
    override fun onDetachedFromActivity() {
        pendingPermissionResult?.success(false)
        pendingPermissionResult = null
        channel.invokeMethod("exit", null)
        activityRef = null
        cachedTaskId = null
        isActivityAttached = false
        localNetworkResult?.success(false)
        localNetworkResult = null
    }

    private fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (!isActivityAttached) return false
        if (requestCode == VPN_PERMISSION_REQUEST_CODE && resultCode == FlutterActivity.RESULT_OK) {
            vpnCallBack?.invoke()
        } else if (requestCode == VPN_PERMISSION_REQUEST_CODE) {
            ServicePlugin.notifyVpnStartFailed()
        }
        return true
    }

    private fun onRequestPermissionsResultListener(requestCode: Int, permissions: Array<String>, grantResults: IntArray): Boolean {
        if (!isActivityAttached) return false
        when (requestCode) {
            NOTIFICATION_PERMISSION_REQUEST_CODE -> {
                isBlockNotification = true
                // BETTBOX-CUSTOM: 启动时的合并申请已包含本地网络权限时不再追问。
                if (permissions.contains(LOCAL_NETWORK_PERMISSION)) {
                    isBlockLocalNetwork = true
                } else {
                    requestLocalNetworkPermission()
                }
            }
            LOCAL_NETWORK_PERMISSION_REQUEST_CODE -> {
                isBlockLocalNetwork = true
                localNetworkResult?.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
                localNetworkResult = null
            }
            // BETTBOX-CUSTOM: 应用权限页的运行时权限（请求码 1003，不与上游通知后的串行申请冲突）。
            RUNTIME_PERMISSION_REQUEST_CODE -> {
                val granted = grantResults.isNotEmpty() &&
                    grantResults.all { it == PackageManager.PERMISSION_GRANTED }
                pendingPermissionResult?.success(granted)
                pendingPermissionResult = null
            }
        }
        return true
    }

    private fun isIgnoringBatteryOptimizations(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val powerManager = BettboxApplication.getAppContext().getSystemService(android.content.Context.POWER_SERVICE) as? android.os.PowerManager
            powerManager?.isIgnoringBatteryOptimizations(BettboxApplication.getAppContext().packageName) ?: false
        } else true

    private fun requestIgnoreBatteryOptimizations() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
            data = Uri.parse("package:${BettboxApplication.getAppContext().packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        runCatching { BettboxApplication.getAppContext().startActivity(intent) }
            .onFailure {
                runCatching {
                    BettboxApplication.getAppContext().startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    })
                }
            }
    }

    private fun hasPackageListPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return true
        val context = BettboxApplication.getAppContext()
        val pm = context.packageManager
        return arrayOf("com.android.settings", "com.android.systemui").any { pkg ->
            runCatching {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    pm.getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(0))
                } else {
                    pm.getPackageInfo(pkg, 0)
                }
                true
            }.getOrDefault(false)
        }
    }

    private fun requestPackageListPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) openAppSettings()
    }

    private fun hasCameraPermission(): Boolean =
        ContextCompat.checkSelfPermission(BettboxApplication.getAppContext(), Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    private fun openAppSettings() {
        openAppDetails(BettboxApplication.getAppContext().packageName)
    }

    private fun openAppDetails(packageName: String): Boolean {
        val context = BettboxApplication.getAppContext()
        val pm = context.packageManager
        val installed = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0))
            } else {
                pm.getPackageInfo(packageName, 0)
            }
            true
        }.getOrDefault(false)
        if (!installed && hasPackageListPermission()) return false
        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.parse("package:$packageName")
        }
        return runCatching {
            activityRef?.get()?.startActivity(intent) ?: run {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(intent)
            }
        }.isSuccess
    }

    private fun getSelfLastUpdateTime(): Long {
        val context = BettboxApplication.getAppContext()
        val pm = context.packageManager
        return runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm?.getPackageInfo(context.packageName, PackageManager.PackageInfoFlags.of(0))
            } else {
                pm?.getPackageInfo(context.packageName, 0)
            }?.lastUpdateTime
        }.getOrDefault(0L) ?: 0L
    }
}
