package com.zcode.mobile.engine

import android.content.Context
import org.json.JSONObject

/** APK 内 `assets/zmo-assets.json` 的解析结果：三层校验的期望值全部来自这里。 */
internal data class AssetEntry(
    val asset: String,
    val sha256: String,
    val sizeBytes: Long,
    val treeSha256: String?,
    val treeBytes: Long?,
    val fileCount: Int?,
)

internal data class AssetsManifest(
    val version: String,
    val target: String,
    val nodeVersion: String,
    val releaseId: String,
    val runtime: AssetEntry,
    val rootfs: AssetEntry,
) {
    /** `版本-target-归档sha12`：releaseId 必须能从归档哈希推出来，不能只有清单自己说了算。 */
    val expectedReleaseId: String get() = "$version-$target-${runtime.sha256.take(12)}"

    companion object {
        const val ASSET = "zmo-assets.json"

        fun load(context: Context): AssetsManifest {
            val text = context.assets.open(ASSET).bufferedReader().use { it.readText() }
            val json = JSONObject(text)
            return AssetsManifest(
                version = json.getString("version"),
                target = json.getString("target"),
                nodeVersion = json.getString("nodeVersion"),
                releaseId = json.getString("releaseId"),
                runtime = json.getJSONObject("runtime").toEntry(),
                rootfs = json.getJSONObject("rootfs").toEntry(),
            )
        }

        private fun JSONObject.toEntry(): AssetEntry = AssetEntry(
            asset = getString("asset"),
            sha256 = getString("sha256"),
            sizeBytes = getLong("sizeBytes"),
            treeSha256 = optString("treeSha256").takeIf { it.isNotEmpty() },
            treeBytes = if (has("treeBytes")) getLong("treeBytes") else null,
            fileCount = if (has("fileCount")) getInt("fileCount") else null,
        )
    }
}
