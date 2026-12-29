package io.github.stockyandere.mvtool

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executor

// Also used for handing direction JSON to Storyboard.
class UpdateProvider : FileProvider()

internal class UpdateInstaller(private val activity: Activity, private val worker: Executor) {
    private val pm get() = activity.packageManager
    private val targets = listOf("com.stockyandere.mvstoryboard", "com.example.novelaiaccount.r", activity.packageName)
    private val staged = File(activity.cacheDir, "mvtool-staged.apk")
    private val main = Handler(Looper.getMainLooper())
    private var current: Install? = null
    private var resumed = false

    @Suppress("DEPRECATION")
    private fun installed(pkg: String): PackageInfo {
        require(pkg in targets)
        return pm.getPackageInfo(pkg, PackageManager.GET_SIGNING_CERTIFICATES)
    }

    fun versions() = targets.mapNotNull { pkg ->
        try {
            val info = installed(pkg)
            pkg to mapOf("name" to info.versionName, "code" to info.longVersionCode)
        } catch (_: PackageManager.NameNotFoundException) {
            null // Never install a missing companion app.
        }
    }.toMap()

    fun prepare(): String {
        check(current == null) { "다른 업데이트가 진행 중이에요." }
        check(!ExportService.isRunning()) { "영상 내보내기가 끝난 뒤 업데이트해 주세요." }
        return staged.path
    }

    private fun signers(info: PackageInfo) = info.signingInfo?.apkContentsSigners?.toSet().orEmpty()

    @Suppress("DEPRECATION")
    private fun verify(pkg: String, version: String, code: Long?, sha256: String): Long {
        val digest = MessageDigest.getInstance("SHA-256")
        staged.inputStream().buffered().use { input ->
            val buffer = ByteArray(65536)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                digest.update(buffer, 0, n)
            }
        }
        val actual = digest.digest().joinToString("") { "%02x".format(it.toInt() and 255) }
        check(actual == sha256) { "설치 파일이 배포본과 일치하지 않아요." }
        val update = pm.getPackageArchiveInfo(staged.path, PackageManager.GET_SIGNING_CERTIFICATES)
            ?: error("설치 파일을 읽지 못했어요.")
        val old = installed(pkg)
        check(update.packageName == pkg && update.versionName == version &&
            (code == update.longVersionCode || (pkg == activity.packageName && code == null)) &&
            update.longVersionCode > old.longVersionCode) { "현재 앱에 설치할 수 없는 버전이에요." }
        check(signers(update).isNotEmpty() && signers(update) == signers(old)) { "앱 서명이 일치하지 않아요." }
        return update.longVersionCode
    }

    fun install(pkg: String, version: String, code: Long?, digest: String, result: MethodChannel.Result) {
        prepare()
        require(pkg in targets)
        check(pm.canRequestPackageInstalls()) { "MV Tool의 ‘이 출처 허용’을 켜 주세요." }
        val task = Install(pkg, version, result)
        current = task
        worker.execute {
            var id = -1
            try {
                val expected = verify(pkg, version, code, digest)
                val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                    setAppPackageName(pkg)
                    setSize(staged.length())
                }
                id = pm.packageInstaller.createSession(params)
                pm.packageInstaller.openSession(id).use { session ->
                    staged.inputStream().use { input ->
                        session.openWrite("base.apk", 0, staged.length()).use { output ->
                            input.copyTo(output, 65536)
                            session.fsync(output)
                        }
                    }
                }
                main.post { task.commit(id, expected) }
            } catch (e: Exception) {
                if (id >= 0) runCatching { pm.packageInstaller.abandonSession(id) }
                main.post { task.finish("failed", e.message ?: "설치 준비에 실패했어요.") }
            } finally {
                staged.delete()
            }
        }
    }

    fun setResumed(value: Boolean) {
        resumed = value
        if (value) current?.showConfirmation()
    }

    fun dispose() {
        current?.finish("cancelled", "업데이트를 중단했어요.")
    }

    // One private callback per session. Do not advance on activity resume:
    // the package manager may still be writing the previous update.
    private inner class Install(val pkg: String, val version: String, val result: MethodChannel.Result) : BroadcastReceiver() {
        private val action = activity.packageName + ".INSTALL." + UUID.randomUUID()
        private var callback: PendingIntent? = null
        private var registered = false
        private var sessionId = -1
        private var expectedCode = 0L
        private var confirmation: Intent? = null
        private val timeout = Runnable { finish("timeout", "설치 결과를 확인하지 못했어요. 다시 확인해 주세요.") }

        fun commit(id: Int, expected: Long) {
            if (current !== this) {
                runCatching { pm.packageInstaller.abandonSession(id) }
                return
            }
            sessionId = id
            expectedCode = expected
            try {
                check(!ExportService.isRunning()) { "영상 내보내기가 끝난 뒤 업데이트해 주세요." }
                ContextCompat.registerReceiver(activity, this, IntentFilter(action), ContextCompat.RECEIVER_NOT_EXPORTED)
                registered = true
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                val status = PendingIntent.getBroadcast(activity, id, Intent(action).setPackage(activity.packageName), flags)
                callback = status
                pm.packageInstaller.openSession(id).use { it.commit(status.intentSender) }
                main.postDelayed(timeout, 10 * 60_000L)
            } catch (e: Exception) {
                finish("failed", e.message ?: "설치를 시작할 수 없어요.")
            }
        }

        @Suppress("DEPRECATION")
        override fun onReceive(context: Context, intent: Intent) {
            if (current !== this || intent.action != action || intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, sessionId) != sessionId) return
            when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
                PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                    confirmation = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                    if (confirmation == null) finish("failed", "설치 화면을 열 수 없어요.") else showConfirmation()
                }
                PackageInstaller.STATUS_SUCCESS -> {
                    val info = runCatching { installed(pkg) }.getOrNull()
                    if (info != null && info.longVersionCode == expectedCode && info.versionName == version) finish()
                    else finish("failed", "설치된 버전을 확인할 수 없어요.")
                }
                PackageInstaller.STATUS_FAILURE_ABORTED -> finish("cancelled", "설치를 취소했어요.")
                PackageInstaller.STATUS_FAILURE_STORAGE -> finish("failed", "저장 공간이 부족해요.")
                PackageInstaller.STATUS_FAILURE_BLOCKED -> finish("blocked", "기기 설정에서 설치가 차단됐어요.")
                else -> finish("failed", "설치하지 못했어요. 다시 시도해 주세요.")
            }
        }

        fun showConfirmation() {
            val intent = confirmation ?: return
            if (!resumed) return
            confirmation = null
            try {
                activity.startActivity(intent)
            } catch (_: Exception) {
                finish("failed", "설치 화면을 열지 못했어요.")
            }
        }

        fun finish(error: String? = null, message: String? = null) {
            if (current !== this) return
            current = null
            main.removeCallbacks(timeout)
            if (registered) activity.unregisterReceiver(this)
            callback?.cancel()
            if (error != null && sessionId >= 0) runCatching { pm.packageInstaller.abandonSession(sessionId) }
            if (error == null) result.success(true) else result.error(error, message, null)
        }
    }
}
