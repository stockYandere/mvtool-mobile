package io.github.stockyandere.mvtool

import android.Manifest
import java.io.File
import androidx.core.content.FileProvider
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/** Everything the Flutter UI needs from Android: pickers, music playback and export. */
class MainActivity : FlutterActivity() {
    private lateinit var channel: MethodChannel
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val updater by lazy { UpdateInstaller(this, worker) }
    private var pendingInstall: MethodChannel.Result? = null
    private val importer by lazy { Importer(this) }
    private val library by lazy { MediaLibrary(this) }
    private val thumbs = Executors.newFixedThreadPool(4)
    private var permissionResult: Pair<String, MethodChannel.Result>? = null
    private var preview: MediaPlayer? = null
    private var pending: Pair<String, MethodChannel.Result>? = null
    private var player: MediaPlayer? = null
    private var playerSeeking = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mvtool/platform")
        channel.setMethodCallHandler { call, result ->
            try {
                handle(call, result)
            } catch (e: Exception) {
                result.error("failed", e.message ?: e.toString(), null)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == "io.github.stockyandere.mvtool.IMPORT_FRAMES") {
            setIntent(intent)
            if (::channel.isInitialized) channel.invokeMethod("framesReady", null)
        }
    }

    private fun sendDirection(text: String) {
        val folder = File(cacheDir, "directions").apply { mkdirs() }
        folder.listFiles()?.filter { System.currentTimeMillis() - it.lastModified() > 86400000L }?.forEach { it.delete() }
        val file = File.createTempFile("direction", ".json", folder)
        file.writeText(text)
        val uri = FileProvider.getUriForFile(this, "$packageName.updates", file)
        try {
            startActivity(Intent("com.stockyandere.mvstoryboard.IMPORT_DIRECTION")
                .setPackage("com.stockyandere.mvstoryboard")
                .setDataAndType(uri, "application/json")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
        } catch (_: ActivityNotFoundException) {
            error("MV Storyboard를 1.5.5 이상으로 업데이트해 주세요.")
        }
    }

    private fun pendingFrames(): Intent? = intent?.takeIf {
        it.action == "io.github.stockyandere.mvtool.IMPORT_FRAMES" &&
            it.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0
    }

    private fun takeFrames(incoming: Intent): Map<String, Any> {
        val id = incoming.getStringExtra("plan_id").orEmpty()
        val standalone = id.matches(Regex("board-[a-f0-9]{32}"))
        if (!standalone) {
            require(id.matches(Regex("[0-9]{10,18}-[a-f0-9]{24}"))) { "잘못된 연출 번호" }
            val plan = File(filesDir, "projects/${id.substringBefore('-')}/direction.json")
            require(plan.isFile && org.json.JSONObject(plan.readText()).optString("id") == id) {
                "원본 음악 연출을 찾지 못했어요. 해당 연출을 다시 보내 주세요."
            }
        }
        val clip = requireNotNull(incoming.clipData)
        require(clip.itemCount in 1..(if (standalone) 200 else 1000))
        val pictures = mutableMapOf<String,String>()
        try {
            for (i in 0 until clip.itemCount) {
                val uri = requireNotNull(clip.getItemAt(i).uri)
                val parts = uri.pathSegments
                require(uri.scheme == "content" && uri.authority == "com.example.novelaiaccount.r.mvframes" &&
                    parts.size == 3 && parts[0] == id && parts[1].matches(Regex("[0-9A-Z]+-[0-9A-Z]+")) && parts[1] !in pictures)
                if (standalone) require(parts[1].matches(Regex("[1-9][0-9]{0,2}-A")))
                require(parts[2].matches(Regex("img_[a-fA-F0-9]{16,64}[.](png|webp|jpg)")))
                // Keep Pocket originals for both workflows. The chosen video
                // canvas is independent of each image's pixel dimensions.
                val path = importer.copy(uri).getValue("path") as String
                pictures[parts[1]] = path
                val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                android.graphics.BitmapFactory.decodeFile(path, bounds)
                require(bounds.outWidth > 0 && bounds.outHeight > 0) { "사진 해상도를 읽을 수 없어요." }
                main.post { channel.invokeMethod("importProgress", mapOf("done" to i+1, "total" to clip.itemCount)) }
            }
            return mapOf("plan_id" to id, "pictures" to pictures)
        } catch (e: Exception) {
            pictures.values.forEach { File(it).delete() }
            throw e
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "direction" -> {
                val text = call.argument<String>("text")!!
                if (call.argument<Boolean>("save") == true) {
                    val name = requireNotNull(call.argument<String>("name"))
                    background(result) { saveDirectionFile(name, text) }
                } else {
                    sendDirection(text)
                    result.success(null)
                }
            }
            "pendingFrames" -> {
                val incoming = pendingFrames()
                if (incoming == null) result.success(null)
                else {
                    val timeline = incoming.getByteArrayExtra("storyboard")
                    result.success(mapOf("id" to incoming.getStringExtra("plan_id"), "timeline" to timeline))
                }
            }
            "takeFrames", "cancelFrames" -> {
                val incoming = pendingFrames()
                if (incoming == null || incoming.getStringExtra("plan_id") != call.argument<String>("id")) {
                    result.success(null)
                } else {
                    setIntent(Intent())
                    if (call.method == "cancelFrames") result.success(null)
                    else background(result) { takeFrames(incoming) }
                }
            }
            "updateVersions" -> background(result) { updater.versions() }
            "updatePath" -> result.success(updater.prepare())
            "installUpdate" -> updater.install(
                call.argument<String>("package")!!,
                call.argument<String>("version")!!,
                call.argument<Number>("code")?.toLong(),
                call.argument<String>("digest")!!,
                result
            )
            "allowUpdates" -> {
                check(pendingInstall == null) { "설치 권한을 확인 중이에요." }
                if (packageManager.canRequestPackageInstalls()) {
                    result.success(true)
                } else {
                    val settings = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
                    @Suppress("DEPRECATION")
                    startActivityForResult(settings, INSTALL_PERMISSION)
                    pendingInstall = result
                }
            }
            "filesDir" -> result.success(filesDir.path)
            "pickImages" -> {
                val multiple = call.argument<Boolean>("multiple") ?: true
                val albumName = call.argument<String>("albumName")
                worker.execute {
                    // Album lookup is optional: permission denial must not prevent picking.
                    val bucket = try {
                        albumName?.let { library.albumId(it) }
                    } catch (_: Exception) {
                        null
                    }
                    main.post {
                        try {
                            pickGallery(multiple, bucket, result)
                        } catch (e: Exception) {
                            result.error("gallery", e.message ?: e.toString(), null)
                        }
                    }
                }
            }
            "mediaAccess" -> requestMedia(call.argument<String>("kind") ?: "images", result)
            "openSettings" -> {
                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                result.success(null)
            }
            "albums" -> background(result) { library.albums() }
            "photos" -> background(result) { library.photos(call.argument<String>("album") ?: "") }
            "music" -> background(result) { library.music() }
            "saveSubtitle" -> background(result) {
                saveSubtitle(call.argument<String>("name")!!, call.argument<String>("text")!!)
            }
            "subtitleDownloads" -> {
                // null: Android 10 uses the system picker. Empty: opt-in required.
                @Suppress("DEPRECATION")
                result.success(when {
                    Build.VERSION.SDK_INT < 30 -> null
                    !Environment.isExternalStorageManager() -> ""
                    else -> Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).absolutePath
                })
            }
            "requestSubtitleAccess" -> {
                if (Build.VERSION.SDK_INT < 30 || Environment.isExternalStorageManager()) {
                    result.success(null)
                } else {
                    try {
                        pick(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:$packageName")), "access", result)
                    } catch (_: ActivityNotFoundException) {
                        pick(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION), "access", result)
                    }
                }
            }
            "pickFolder" -> {
                // A folder to list subtitles from; access is kept across restarts.
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                    putExtra(
                        DocumentsContract.EXTRA_INITIAL_URI,
                        DocumentsContract.buildDocumentUri("com.android.externalstorage.documents", "primary:Download"),
                    )
                }
                pick(intent, "tree", result)
            }
            "subtitles" -> background(result) {
                val tree = Uri.parse(call.argument<String>("tree"))
                mapOf("name" to library.folderName(tree), "files" to library.subtitles(tree))
            }
            "thumbnail" -> {
                val uri = call.argument<String>("uri")!!
                val size = call.argument<Int>("size") ?: 256
                thumbs.execute {
                    val bytes = try {
                        library.thumbnail(uri, size)
                    } catch (e: Exception) {
                        null
                    }
                    main.post { result.success(bytes) }
                }
            }
            "importImages" -> {
                val uris = call.argument<List<String>>("uris")!!.map(Uri::parse)
                worker.execute { importImages(uris, result) }
            }
            "importFile" -> background(result) { importer.copy(Uri.parse(call.argument<String>("uri"))) }
            "previewPlay" -> {
                preview?.release()
                preview = MediaPlayer().apply {
                    setDataSource(this@MainActivity, Uri.parse(call.argument<String>("uri")))
                    prepare()
                    seekTo(call.argument<Int>("ms") ?: 0)
                    start()
                }
                result.success(null)
            }
            "previewStop" -> {
                preview?.release()
                preview = null
                result.success(null)
            }
            "pickFile" -> {
                val kind = call.argument<String>("kind") ?: "audio"
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    when (kind) {
                        "audio" -> type = "audio/*"
                        // Subtitles: .srt (application/x-subrip) and text files only,
                        // starting in Download where they usually are.
                        "text", "download" -> {
                            // Unfiltered fallback for providers that label .srt as binary.
                            type = "*/*"
                            if (kind == "text") putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/x-subrip", "text/plain", "text/*"))
                            putExtra(
                                DocumentsContract.EXTRA_INITIAL_URI,
                                DocumentsContract.buildDocumentUri("com.android.externalstorage.documents", "primary:Download"),
                            )
                        }
                        else -> type = "*/*"
                    }
                }
                pick(intent, "file", result)
            }
            "playerLoad" -> {
                player?.release()
                player = null
                playerSeeking = false
                val next = MediaPlayer()
                try {
                    next.setOnSeekCompleteListener { if (it === player) playerSeeking = false }
                    next.setDataSource(call.argument<String>("path"))
                    next.prepare()
                    player = next
                } catch (failure: Exception) {
                    next.release()
                    throw failure
                }
                result.success(next.duration)
            }
            "playerPlay" -> {
                player?.let { p ->
                    playerSeeking = true
                    p.seekTo(call.argument<Number>("ms")?.toLong() ?: 0L, MediaPlayer.SEEK_CLOSEST)
                    p.setVolume(volume(call), volume(call))
                    p.start()
                }
                result.success(null)
            }
            "playerPause" -> {
                player?.takeIf { it.isPlaying }?.pause()
                result.success(null)
            }
            "playerVolume" -> {
                player?.setVolume(volume(call), volume(call))
                result.success(null)
            }
            "playerPosition" -> result.success(player?.takeIf { !playerSeeking && it.isPlaying }?.currentPosition ?: -1)
            "playerRelease" -> {
                player?.release()
                player = null
                result.success(null)
            }
            "export" -> export(call, result)
            "cancelExport" -> {
                ExportService.cancel()
                result.success(null)
            }
            "openVideo" -> {
                val uri = Uri.parse(call.argument<String>("uri"))
                startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(uri, "video/mp4").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
                result.success(null)
            }
            "shareVideo" -> {
                val uri = Uri.parse(call.argument<String>("uri"))
                val send = Intent(Intent.ACTION_SEND).setType("video/mp4").putExtra(Intent.EXTRA_STREAM, uri)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                startActivity(Intent.createChooser(send, "공유"))
                result.success(null)
            }
            "keepScreenOn" -> {
                if (call.argument<Boolean>("on") == true) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun volume(call: MethodCall) = (call.argument<Number>("volume")?.toFloat() ?: 1f).coerceIn(0f, 1f)

    /** Samsung Gallery first, without an app chooser on Galaxy phones. */
    private fun pickGallery(multiple: Boolean, bucket: String?, result: MethodChannel.Result) {
        val collection = MediaStore.Images.Media.EXTERNAL_CONTENT_URI.buildUpon().apply {
            // AOSP Gallery's album hint. OEM galleries may ignore it.
            if (bucket != null) appendQueryParameter("bucketId", bucket)
        }.build()
        val samsung = Intent(Intent.ACTION_PICK).apply {
            setDataAndType(collection, "image/*")
            setPackage("com.sec.android.gallery3d")
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, multiple)
        }
        val get = Intent(Intent.ACTION_GET_CONTENT).apply {
            type = "image/*"
            addCategory(Intent.CATEGORY_OPENABLE)
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, multiple)
        }
        val candidates = listOf(samsung, Intent(get).setPackage("com.sec.android.gallery3d"))
        for (intent in candidates) {
            try {
                pick(intent, "images", result)
                return
            } catch (_: ActivityNotFoundException) {
                // Gallery is missing or does not implement this selection action.
            } catch (_: SecurityException) {
                // A non-exported OEM activity should not block the system fallback.
            }
        }
        pick(Intent.createChooser(get, "사진 고르기"), "images", result)
    }

    private fun pick(intent: Intent, kind: String, result: MethodChannel.Result) {
        pending?.second?.success(null)
        pending = kind to result
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, PICK)
        } catch (e: Exception) {
            pending = null
            throw e
        }
    }

    override fun onResume() {
        super.onResume()
        updater.setResumed(true)
    }

    override fun onPause() {
        updater.setResumed(false)
        super.onPause()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == INSTALL_PERMISSION) {
            val install = pendingInstall ?: return
            pendingInstall = null
            install.success(packageManager.canRequestPackageInstalls())
            return
        }
        if (requestCode != PICK) return
        val (kind, result) = pending ?: return
        pending = null
        if (kind == "access") {
            // Settings has no reliable result code. Dart rechecks the grant on return.
            result.success(null)
            return
        }
        val uris = mutableListOf<Uri>()
        data?.clipData?.let { clip -> for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri) }
        if (uris.isEmpty()) data?.data?.let { uris.add(it) }
        if (resultCode != RESULT_OK || uris.isEmpty()) {
            result.success(null)
            return
        }
        if (kind == "tree") {
            contentResolver.takePersistableUriPermission(uris[0], Intent.FLAG_GRANT_READ_URI_PERMISSION)
            result.success(uris[0].toString())
            return
        }
        worker.execute {
            try {
                if (kind == "images") {
                    importImages(uris, result)
                } else {
                    val file = importer.copy(uris[0])
                    main.post { result.success(file) }
                }
            } catch (e: Exception) {
                main.post { result.error("import", e.message ?: e.toString(), null) }
            }
        }
    }

    private fun <T> background(result: MethodChannel.Result, work: () -> T) {
        worker.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: Exception) {
                main.post { result.error("failed", e.message ?: e.toString(), null) }
            }
        }
    }

    /** Copies picked photos into the app (runs on the worker thread). */
    private fun importImages(uris: List<Uri>, result: MethodChannel.Result) {
        val out = ArrayList<Map<String, Any>>()
        for ((i, uri) in uris.withIndex()) {
            try {
                out.add(importer.image(uri))
            } catch (e: Exception) {
                // One unreadable picture shouldn't drop the others.
            }
            val done = i + 1
            main.post { channel.invokeMethod("importProgress", mapOf("done" to done, "total" to uris.size)) }
        }
        main.post { result.success(out) }
    }

    // Remember only the MediaStore URI we created. Never replace an unrelated file.
    private fun saveDirectionFile(name: String, text: String): String {
        val plan = org.json.JSONObject(text).getString("plan_id")
        val prefs = getSharedPreferences("direction_exports", MODE_PRIVATE)
        prefs.getString(plan, null)?.let { stored ->
            val uri = Uri.parse(stored)
            val existing = runCatching {
                val same = contentResolver.openInputStream(uri)?.bufferedReader()?.use {
                    it.readText() == text
                } == true
                if (!same) null else contentResolver.query(uri, arrayOf(
                    MediaStore.Downloads.RELATIVE_PATH, MediaStore.Downloads.DISPLAY_NAME
                ), null, null, null)?.use { c ->
                    if (c.moveToFirst()) c.getString(0).trimEnd('/') + "/" + c.getString(1) else null
                }
            }.getOrNull()
            if (existing != null) return existing
        }
        return saveSubtitle(name, text, true) { uri -> prefs.edit().putString(plan, uri.toString()).apply() }
    }

    /** Saves an .srt into Download/srt (no permission needed); returns where it went. */
    private fun saveSubtitle(name: String, text: String, direction: Boolean = false, published: (Uri) -> Unit = {}): String {
        val folder = if (direction) "MVTool" else "srt"
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.MIME_TYPE, if (direction) "application/json" else "application/x-subrip")
            put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/$folder")
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("파일을 만들 수 없습니다")
        try {
            val bytes = text.toByteArray(Charsets.UTF_8)
            requireNotNull(contentResolver.openOutputStream(uri)).use { it.write(bytes) }
            if (direction) {
                check(contentResolver.openInputStream(uri)?.use { it.readBytes().contentEquals(bytes) } == true) {
                    "연출 파일을 확인하지 못했어요"
                }
            }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            check(contentResolver.update(uri, values, null, null) == 1) { "파일 저장을 마치지 못했어요" }
        } catch (error: Exception) {
            runCatching { contentResolver.delete(uri, null, null) }
            throw error
        }
        published(uri)
        // The provider may have renamed it ("이름 (1).srt") if the name was taken.
        val saved = contentResolver.query(uri, arrayOf(MediaStore.Downloads.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        } ?: name
        return "Download/$folder/$saved"
    }

    private fun mediaPermissions(kind: String): Array<String> = when {
        Build.VERSION.SDK_INT < 33 -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        kind == "audio" -> arrayOf(Manifest.permission.READ_MEDIA_AUDIO)
        Build.VERSION.SDK_INT >= 34 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
        else -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES)
    }

    /** "full", "partial" (Android 14 "selected photos only") or "denied". */
    private fun mediaAccess(kind: String): String {
        val granted = { p: String -> checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED }
        val perms = mediaPermissions(kind)
        return when {
            granted(perms[0]) -> "full"
            perms.size > 1 && granted(perms[1]) -> "partial"
            else -> "denied"
        }
    }

    private fun requestMedia(kind: String, result: MethodChannel.Result) {
        if (mediaAccess(kind) == "full") {
            result.success("full")
            return
        }
        permissionResult?.second?.success(mediaAccess(permissionResult!!.first))
        permissionResult = kind to result
        requestPermissions(mediaPermissions(kind), PERMISSION)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != PERMISSION) return
        val (kind, result) = permissionResult ?: return
        permissionResult = null
        result.success(mediaAccess(kind))
    }

    private fun export(call: MethodCall, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFICATIONS)
        }
        ExportService.start(
            this, flutterEngine ?: error("편집기를 시작할 수 없습니다"),
            call.argument<Number>("engine")!!.toLong(),
            call.argument<Int>("width")!!,
            call.argument<Int>("height")!!,
            call.argument<Int>("fps") ?: 30,
            call.argument<Int>("bitrate") ?: 12_000_000,
            progress = { p -> channel.invokeMethod("exportProgress", p.toDouble()) },
            complete = { uri, error ->
                if (error == null) result.success(uri?.toString())
                else result.error("export", error.message ?: error.toString(), null)
            },
        )
    }

    // Keep Dart and its native engine alive if the Activity is destroyed mid-export.
    override fun shouldDestroyEngineWithHost(): Boolean = !ExportService.owns(flutterEngine)

    override fun onDestroy() {
        updater.dispose()
        ExportService.hostDestroyed(flutterEngine)
        preview?.release()
        player?.release()
        player = null
        super.onDestroy()
    }

    companion object {
        private const val INSTALL_PERMISSION = 4204
        private const val PICK = 4201
        private const val PERMISSION = 4202
        private const val NOTIFICATIONS = 4203
    }
}
