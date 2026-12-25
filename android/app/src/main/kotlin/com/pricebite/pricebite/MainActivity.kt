package com.pricebite.pricebite

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.webkit.CookieManager
import android.webkit.WebStorage
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest

class MainActivity : FlutterActivity() {
    private val shareChannelName = "com.pricebite/share_receiver"
    private val updateChannelName = "com.pricebite/app_updater"
    private var sharedText: String? = null
    private var initialDeepLink: String? = null
    private var shareChannel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
        sharedText?.let { text ->
            shareChannel?.invokeMethod("onSharedTextReceived", text)
        }
        initialDeepLink?.let { url ->
            shareChannel?.invokeMethod("onDeepLinkReceived", url)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        shareChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, shareChannelName)
        shareChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialSharedText" -> {
                    result.success(sharedText)
                    sharedText = null
                }
                "getInitialDeepLink" -> {
                    result.success(initialDeepLink)
                    initialDeepLink = null
                }
                "shareText" -> {
                    val text = call.argument<String>("text") ?: ""
                    val subject = call.argument<String>("subject") ?: "PriceBite"
                    if (text.isBlank()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    try {
                        val sendIntent = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, text)
                            putExtra(Intent.EXTRA_SUBJECT, subject)
                        }
                        val chooser = Intent.createChooser(sendIntent, "Share via")
                        startActivity(chooser)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SHARE_ERROR", e.message, null)
                    }
                }
                "launchExternalUri" -> {
                    val rawUrl = (call.argument<String>("url") ?: "").trim()
                    if (rawUrl.isEmpty()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    try {
                        val targetIntent = if (rawUrl.startsWith("intent://")) {
                            Intent.parseUri(rawUrl, Intent.URI_INTENT_SCHEME).apply {
                                addCategory(Intent.CATEGORY_BROWSABLE)
                                component = null
                                selector = null
                            }
                        } else {
                            Intent(Intent.ACTION_VIEW, Uri.parse(rawUrl)).apply {
                                addCategory(Intent.CATEGORY_BROWSABLE)
                            }
                        }
                        if (rawUrl.startsWith("magicpin://")) {
                            targetIntent.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
                        } else {
                            targetIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        val targetPkg = targetIntent.`package`
                        if (targetPkg == "com.android.vending" || targetPkg == packageName) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        if (targetIntent.resolveActivity(packageManager) != null) {
                            startActivity(targetIntent)
                            result.success(true)
                        } else {
                            targetIntent.setPackage(null)
                            if (targetIntent.resolveActivity(packageManager) != null) {
                                startActivity(targetIntent)
                                result.success(true)
                            } else {
                                result.success(false)
                            }
                        }
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "clearDomainCookies" -> {
                    val domains = call.argument<List<String>>("domains") ?: emptyList()
                    val clearAllIfEmpty = call.argument<Boolean>("clearAllIfEmpty") ?: false
                    try {
                        val cm = CookieManager.getInstance()
                        val storage = WebStorage.getInstance()
                        if (clearAllIfEmpty) {
                            cm.removeAllCookies(null)
                            cm.flush()
                            storage.deleteAllData()
                            result.success(true)
                            return@setMethodCallHandler
                        }
                        var clearedCount = 0
                        for (rawDomain in domains) {
                            val d = rawDomain.trim().lowercase()
                            if (d.isEmpty()) continue
                            val origins = listOf("https://$d", "https://www.$d", "http://$d", "http://www.$d")
                            val cookieNames = mutableSetOf<String>()
                            for (origin in origins) {
                                storage.deleteOrigin(origin)
                                val cookieStr = cm.getCookie(origin) ?: continue
                                for (part in cookieStr.split(";")) {
                                    val name = part.substringBefore("=").trim()
                                    if (name.isNotEmpty()) cookieNames.add(name)
                                }
                            }
                            for (name in cookieNames) {
                                val expiry = "Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT"
                                for (origin in origins) {
                                    cm.setCookie(origin, "$name=; $expiry; Path=/")
                                    cm.setCookie(origin, "$name=; $expiry; Path=/; Secure")
                                    cm.setCookie(origin, "$name=; $expiry; Path=/; Domain=$d")
                                    cm.setCookie(origin, "$name=; $expiry; Path=/; Domain=.$d")
                                    cm.setCookie(origin, "$name=; $expiry; Path=/; Domain=.$d; Secure")
                                }
                                clearedCount++
                            }
                        }
                        cm.flush()
                        result.success(clearedCount)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, updateChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getAppVersion" -> {
                        try {
                            val pInfo = packageManager.getPackageInfo(packageName, 0)
                            val versionCode = PackageInfoCompat.getLongVersionCode(pInfo)
                            result.success(
                                mapOf(
                                    "versionName" to (pInfo.versionName ?: "1.0.0"),
                                    "versionCode" to versionCode.toInt(),
                                    "abis" to Build.SUPPORTED_ABIS.toList(),
                                )
                            )
                        } catch (e: Exception) {
                            result.error("VERSION_ERROR", e.message, null)
                        }
                    }
                    "getUpdatesDir" -> {
                        try {
                            val dir = File(cacheDir, "updates")
                            if (!dir.exists()) dir.mkdirs()
                            result.success(dir.absolutePath)
                        } catch (e: Exception) {
                            result.error("DIR_ERROR", e.message, null)
                        }
                    }
                    "verifyApk" -> {
                        val path = call.argument<String>("path")
                        val expectedSha256 = call.argument<String>("expectedSha256")?.trim()?.lowercase()
                        val requireSha256 = call.argument<Boolean>("requireSha256") ?: false
                        if (path.isNullOrBlank()) {
                            result.success(mapOf("ok" to false, "reason" to "APK path is empty"))
                            return@setMethodCallHandler
                        }
                        val file = File(path)
                        if (!file.exists()) {
                            result.success(mapOf("ok" to false, "reason" to "Downloaded APK not found"))
                            return@setMethodCallHandler
                        }
                        if (requireSha256 && expectedSha256.isNullOrEmpty()) {
                            result.success(mapOf("ok" to false, "reason" to "Expected SHA-256 checksum is missing"))
                            return@setMethodCallHandler
                        }
                        try {
                            if (!expectedSha256.isNullOrEmpty()) {
                                val md = MessageDigest.getInstance("SHA-256")
                                FileInputStream(file).use { fis ->
                                    val buf = ByteArray(8192)
                                    while (true) {
                                        val read = fis.read(buf)
                                        if (read <= 0) break
                                        md.update(buf, 0, read)
                                    }
                                }
                                val actual = md.digest().joinToString("") { "%02x".format(it) }
                                if (actual != expectedSha256) {
                                    result.success(mapOf("ok" to false, "reason" to "SHA-256 checksum mismatch"))
                                    return@setMethodCallHandler
                                }
                            }
                            @Suppress("DEPRECATION")
                            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                PackageManager.GET_SIGNING_CERTIFICATES
                            } else {
                                PackageManager.GET_SIGNATURES
                            }
                            val archiveInfo = packageManager.getPackageArchiveInfo(path, flags)
                            if (archiveInfo == null) {
                                result.success(mapOf("ok" to false, "reason" to "Invalid APK package metadata"))
                                return@setMethodCallHandler
                            }
                            if (archiveInfo.packageName != packageName) {
                                result.success(mapOf("ok" to false, "reason" to "Package ID mismatch (${archiveInfo.packageName})"))
                                return@setMethodCallHandler
                            }
                            val installedInfo = packageManager.getPackageInfo(packageName, flags)
                            val installedSigs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                installedInfo.signingInfo?.apkContentsSigners?.map { it.toCharsString() }?.toSet() ?: emptySet()
                            } else {
                                @Suppress("DEPRECATION")
                                installedInfo.signatures?.map { it.toCharsString() }?.toSet() ?: emptySet()
                            }
                            val archiveSigs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                archiveInfo.signingInfo?.apkContentsSigners?.map { it.toCharsString() }?.toSet() ?: emptySet()
                            } else {
                                @Suppress("DEPRECATION")
                                archiveInfo.signatures?.map { it.toCharsString() }?.toSet() ?: emptySet()
                            }
                            if (archiveSigs.isEmpty() ||
                                installedSigs.isEmpty() ||
                                installedSigs.intersect(archiveSigs).isEmpty()
                            ) {
                                result.success(mapOf("ok" to false, "reason" to "APK signing certificate does not match installed app"))
                                return@setMethodCallHandler
                            }
                            result.success(mapOf("ok" to true))
                        } catch (e: Exception) {
                            result.success(mapOf("ok" to false, "reason" to (e.message ?: "Verification error")))
                        }
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.error("INVALID_PATH", "APK path is empty", null)
                            return@setMethodCallHandler
                        }
                        val file = File(path)
                        if (!file.exists()) {
                            result.error("FILE_NOT_FOUND", "Downloaded APK not found", null)
                            return@setMethodCallHandler
                        }
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                                !packageManager.canRequestPackageInstalls()
                            ) {
                                val settingsIntent = Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")
                                ).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(settingsIntent)
                                result.success("PERMISSION_REQUIRED")
                                return@setMethodCallHandler
                            }

                            val apkUri = FileProvider.getUriForFile(
                                this,
                                "${applicationContext.packageName}.fileprovider",
                                file
                            )
                            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(apkUri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(installIntent)
                            result.success("STARTED")
                        } catch (e: Exception) {
                            result.error("INSTALL_ERROR", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun handleIntent(intent: Intent?) {
        if (intent?.action == Intent.ACTION_SEND && intent.type?.startsWith("text/") == true) {
            sharedText = intent.getStringExtra(Intent.EXTRA_TEXT)
        } else if (intent?.action == Intent.ACTION_VIEW) {
            val dataUri = intent.dataString
            if (!dataUri.isNullOrBlank()) {
                initialDeepLink = dataUri
            }
        }
    }
}
