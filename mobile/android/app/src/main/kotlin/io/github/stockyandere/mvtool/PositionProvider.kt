package io.github.stockyandere.mvtool

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import java.io.File
import org.json.JSONObject

/**
 * Storyboard forwards stable plan and frame IDs. Resolve them locally so a
 * position change does not require recreating the board or rewriting prompts.
 * Return only coordinates, never paths, lyrics or the source project.
 */
class PositionProvider : ContentProvider() {
    override fun onCreate() = true

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?,
                       selectionArgs: Array<out String>?, sortOrder: String?): Cursor? {
        if (callingPackage != "com.example.novelaiaccount.r") throw SecurityException()
        val id = uri.pathSegments.singleOrNull() ?: return null
        if (!Regex("[0-9]{10,18}-[a-f0-9]{24}").matches(id)) return null
        val dir = File(requireNotNull(context).filesDir, "projects/${id.substringBefore('-')}")
        return runCatching {
            val link = JSONObject(File(dir, "direction.json").readText())
            if (link.optString("id") != id) return null
            val meta = JSONObject(File(dir, "meta.json").readText()).getJSONObject("music_plan")
            val map = meta.optJSONObject("character_positions")
            val groups = link.getJSONObject("source").getJSONArray("groups")
            val cursor = MatrixCursor(arrayOf("frame_id", "positions"))
            for (i in 0 until groups.length()) {
                val frames = groups.getJSONObject(i).getJSONArray("frames")
                for (j in 0 until frames.length()) {
                    val frame = frames.getJSONObject(j)
                    val slots = map?.optJSONObject(frame.getLong("at_ms").toString()) ?: continue
                    cursor.newRow().add(frame.getString("id")).add(slots.toString())
                }
            }
            cursor
        }.getOrNull()
    }

    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException()
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException()
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException()
}
