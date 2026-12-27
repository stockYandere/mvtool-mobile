package io.github.stockyandere.mvtool

import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import androidx.core.content.FileProvider
import java.io.File
import java.security.MessageDigest

class UpdateProvider : FileProvider()

/** Only a verified APK is placed in the directory shared with the installer. */
internal class UpdateInstaller(private val context: Context) {
    private val pm get() = context.packageManager
    private val staged = File(context.cacheDir, "mvtool-staged.apk")
    private val directory = File(context.cacheDir, "verified-updates")
    private val apk = File(directory, "MVTool.apk")

    @Suppress("DEPRECATION")
    private fun installed() = pm.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)

    fun version(): String = checkNotNull(installed().versionName)

    fun prepare(): String {
        check(!ExportService.isRunning()) { "영상 내보내기가 끝난 뒤 업데이트해 주세요." }
        return staged.path
    }

    private fun signers(info: PackageInfo) = info.signingInfo?.apkContentsSigners?.toSet().orEmpty()

    @Suppress("DEPRECATION")
    fun verify(version: String, sha256: String) {
        try {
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
            val current = installed()
            check(update.packageName == context.packageName && update.versionName == version &&
                update.longVersionCode > current.longVersionCode) { "현재 앱에 설치할 수 없는 버전이에요." }
            check(signers(update).isNotEmpty() && signers(update) == signers(current)) { "앱 서명이 일치하지 않아요." }
            directory.mkdirs()
            check(staged.renameTo(apk)) { "설치 파일을 준비하지 못했어요." }
        } finally {
            staged.delete()
        }
    }

    fun intent(): Intent {
        check(!ExportService.isRunning()) { "영상 내보내기가 끝난 뒤 업데이트해 주세요." }
        check(apk.isFile) { "설치 파일이 없어졌어요. 다시 받아 주세요." }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.updates", apk)
        return Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
}
