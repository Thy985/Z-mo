package com.zcode.mobile

import android.app.Activity
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID

/**
 * 附件选择与私有副本存储。
 *
 * 系统选择器返回 content:// URI，立即复制到 `filesDir/attachments/<id>/<name>`；
 * Dart 侧只拿元数据与私有路径，随后按引擎 v4 附件事务分片上传。
 */
class AttachmentStore(
    private val activity: Activity,
    private val channel: MethodChannel,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "zmo/attachment"
        private const val REQUEST_PICK = 0x5A10
        private const val ID_PREFIX = "att_"
        private val SAFE_ID = Regex("^att_[A-Za-z0-9-]{8,64}$")
    }

    private var pending: MethodChannel.Result? = null

    private val attachmentsRoot: File
        get() = File(activity.filesDir, "attachments")

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pick" -> pick(result)
            "delete" -> delete(call, result)
            "prune" -> prune(call, result)
            else -> result.notImplemented()
        }
    }

    private fun pick(result: MethodChannel.Result) {
        if (pending != null) {
            result.error("busy", "文件选择器尚未返回", null)
            return
        }
        pending = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        try {
            activity.startActivityForResult(intent, REQUEST_PICK)
        } catch (error: Exception) {
            pending = null
            result.error("unavailable", error.message ?: "无法打开文件选择器", null)
        }
    }

    private fun delete(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id")?.trim().orEmpty()
        if (!SAFE_ID.matches(id)) {
            result.error("invalid_id", "附件 id 不合法", null)
            return
        }
        File(attachmentsRoot, id).deleteRecursively()
        result.success(null)
    }

    private fun prune(call: MethodCall, result: MethodChannel.Result) {
        val referenced = call.argument<List<String>>("referencedIds")?.toHashSet() ?: HashSet()
        val maxAgeDays = call.argument<Int>("maxAgeDays") ?: AttachmentPolicy.RETAIN_DAYS
        val now = System.currentTimeMillis()
        val dirs = attachmentsRoot.listFiles() ?: emptyArray()
        for (dir in dirs) {
            if (!dir.isDirectory) continue
            val age = now - dir.lastModified()
            if (AttachmentPolicy.shouldPrune(age, referenced.contains(dir.name), maxAgeDays)) {
                dir.deleteRecursively()
            }
        }
        result.success(null)
    }

    /** Activity 结果统一从 MainActivity 转发进来；只有本通道的请求码才消费。 */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_PICK) return false
        val result = pending ?: return true
        pending = null
        if (resultCode != Activity.RESULT_OK) {
            result.success(mapOf("items" to emptyList<Map<String, Any?>>(), "errors" to emptyList<String>()))
            return true
        }
        val uris = ArrayList<Uri>()
        val clip = data?.clipData
        if (clip != null) {
            for (index in 0 until clip.itemCount) {
                clip.getItemAt(index)?.uri?.let { uris.add(it) }
            }
        } else {
            data?.data?.let { uris.add(it) }
        }
        if (uris.isEmpty()) {
            result.success(mapOf("items" to emptyList<Map<String, Any?>>(), "errors" to emptyList<String>()))
            return true
        }
        Thread {
            val items = ArrayList<Map<String, Any?>>()
            val errors = ArrayList<String>()
            for (uri in uris.take(AttachmentPolicy.MAX_ATTACHMENTS)) {
                try {
                    items.add(copyToPrivate(uri))
                } catch (error: Exception) {
                    errors.add(error.message ?: "复制附件失败")
                }
            }
            activity.runOnUiThread {
                result.success(mapOf("items" to items, "errors" to errors))
            }
        }.start()
        return true
    }

    private fun copyToPrivate(uri: Uri): Map<String, Any?> {
        val resolver = activity.contentResolver
        var name = "attachment"
        var declaredSize = -1L
        val cursor: Cursor? = resolver.query(uri, null, null, null, null)
        cursor?.use {
            if (it.moveToFirst()) {
                val nameIndex = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (nameIndex >= 0) name = it.getString(nameIndex) ?: name
                val sizeIndex = it.getColumnIndex(OpenableColumns.SIZE)
                if (sizeIndex >= 0 && !it.isNull(sizeIndex)) declaredSize = it.getLong(sizeIndex)
            }
        }
        if (declaredSize > AttachmentPolicy.MAX_BYTES) {
            throw IllegalArgumentException("${AttachmentPolicy.sanitizeFileName(name)} 超过 20MB")
        }
        val id = ID_PREFIX + UUID.randomUUID().toString()
        val dir = File(attachmentsRoot, id)
        if (!dir.mkdirs()) throw IllegalStateException("无法创建附件目录")
        val target = File(dir, AttachmentPolicy.sanitizeFileName(name))
        try {
            var copied = 0L
            resolver.openInputStream(uri).use { input ->
                if (input == null) throw IllegalStateException("无法读取附件内容")
                target.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        copied += read
                        if (copied > AttachmentPolicy.MAX_BYTES) {
                            throw IllegalArgumentException(
                                "${AttachmentPolicy.sanitizeFileName(name)} 超过 20MB",
                            )
                        }
                        output.write(buffer, 0, read)
                    }
                }
            }
            val mime = resolver.getType(uri) ?: "application/octet-stream"
            return mapOf(
                "id" to id,
                "name" to AttachmentPolicy.sanitizeFileName(name),
                "mime" to mime,
                "size" to copied,
                "path" to target.absolutePath,
            )
        } catch (error: Exception) {
            dir.deleteRecursively()
            throw error
        }
    }
}
