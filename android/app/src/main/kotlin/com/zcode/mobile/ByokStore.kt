package com.zcode.mobile

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import com.zcode.mobile.engine.EnginePaths
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

/**
 * 应用内 BYOK 配置的原生侧。
 *
 * - API Key：Android Keystore 里的 AES-256-GCM 密钥加密后存 SharedPreferences（只存 IV 与密文）；
 *   解密只发生在「保存时复用」这一条路径，不写日志、不回传 UI。
 * - provider_config.json：引擎启动时读取的正式文件，必须明文写到 serverRoot 下（README 已说明）。
 * - 记录「应用内保存过」标记：之后引擎启动跳过 /sdcard 导入，保证应用内配置优先。
 */
class ByokStore(private val context: Context) {
    fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "status" -> result.success(status())
                "saveKey" -> {
                    val key = call.argument<String>("apiKey").orEmpty()
                    if (key.isBlank()) {
                        result.error("invalid-key", "API Key 不能为空", null)
                        return
                    }
                    saveKey(key)
                    result.success(true)
                }
                "loadKey" -> result.success(loadKey())
                "clearKey" -> {
                    prefs().edit().remove(KEY_CIPHER).remove(KEY_IV).apply()
                    result.success(true)
                }
                "writeConfig" -> {
                    val json = call.argument<String>("json").orEmpty()
                    result.success(writeConfig(json))
                }
                else -> result.notImplemented()
            }
        } catch (error: Exception) {
            // 只记异常类型与消息，不涉及 Key 内容。
            Log.w(TAG, "byok ${call.method} 失败: ${error.javaClass.simpleName}: ${error.message}")
            result.error("byok-failed", error.message ?: error.javaClass.simpleName, null)
        }
    }

    fun hasInAppConfig(): Boolean = prefs().getBoolean(KEY_IN_APP, false)

    private fun status(): Map<String, Any?> {
        val file = configFile()
        var providerId: String? = null
        var providerName: String? = null
        var baseUrl: String? = null
        var apiType: String? = null
        var modelIds: List<String> = emptyList()
        var defaultModelId: String? = null
        if (file.isFile && file.length() > 0) {
            runCatching {
                val config = JSONObject(file.readText()).getJSONObject("config")
                val provider = config.getJSONObject("providerConfigRules")
                    .getJSONArray("providerRules")
                    .optJSONObject(0)
                providerId = provider?.optString("providerId")?.takeIf { it.isNotEmpty() }
                providerName = provider?.optString("providerName")?.takeIf { it.isNotEmpty() }
                val providerConfig = provider?.optJSONObject("config")
                baseUrl = providerConfig?.optJSONObject("api")
                    ?.optString("baseUrl")?.takeIf { it.isNotEmpty() }
                apiType = providerConfig?.optJSONObject("api")
                    ?.optString("type")?.takeIf { it.isNotEmpty() }
                val models = providerConfig?.optJSONArray("personalModelIds")
                if (models != null) {
                    modelIds = (0 until models.length()).map { models.optString(it) }
                }
                defaultModelId = config.optJSONObject("defaultModelSelection")
                    ?.optString("modelId")?.takeIf { it.isNotEmpty() }
            }.onFailure {
                Log.w(TAG, "provider_config.json 解析失败: ${it.javaClass.simpleName}")
            }
        }
        val external = externalSource()
        return mapOf(
            "configured" to (file.isFile && file.length() > 0),
            "hasKey" to prefs().contains(KEY_CIPHER),
            "externalImport" to (external?.isFile == true),
            "providerId" to providerId,
            "providerName" to providerName,
            "baseUrl" to baseUrl,
            "apiType" to apiType,
            "modelIds" to modelIds,
            "defaultModelId" to defaultModelId,
            "path" to file.absolutePath,
        )
    }

    /**
     * 写配置，并清理 `/sdcard` 兜底导入（文件 + 变空的目录）。
     *
     * 清理失败不影响已写入的配置，只把结果回给 UI 如实提示。
     */
    private fun writeConfig(json: String): Map<String, Any?> {
        if (json.isBlank()) throw IllegalArgumentException("配置内容为空")
        // 先解析一次，坏 JSON 不要落盘，否则引擎启动会直接失败。
        JSONObject(json)
        val file = configFile()
        val dir = file.parentFile ?: throw IllegalStateException("无法定位配置目录")
        if (!dir.isDirectory && !dir.mkdirs()) throw IllegalStateException("无法创建 ${dir.absolutePath}")
        val temporary = File(dir, "provider_config.json.tmp")
        temporary.writeText(json, Charsets.UTF_8)
        if (!temporary.renameTo(file)) {
            temporary.delete()
            throw IllegalStateException("写入配置失败（rename）")
        }
        prefs().edit().putBoolean(KEY_IN_APP, true).apply()
        Log.i(TAG, "已写入 provider_config.json：${json.toByteArray().size} 字节（应用内配置优先）")

        val external = externalSource()
        val externalExisted = external?.isFile == true
        var externalRemoved = false
        var externalNote = ""
        if (external != null && externalExisted) {
            externalRemoved = runCatching { external.delete() }.getOrDefault(false)
            if (externalRemoved) {
                val parent = external.parentFile
                if (parent != null && parent.listFiles()?.isEmpty() == true) {
                    parent.delete()
                }
                externalNote = "已清理 /sdcard 导入的旧配置"
                Log.i(TAG, "已删除外部导入的 provider_config.json")
            } else {
                externalNote = "外部导入文件删除失败（不影响生效，可忽略）"
                Log.w(TAG, "外部导入的 provider_config.json 删除失败")
            }
        }
        return mapOf(
            "path" to file.absolutePath,
            "externalExisted" to externalExisted,
            "externalRemoved" to externalRemoved,
            "externalNote" to externalNote,
        )
    }

    private fun saveKey(plain: String) {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        val cipherText = cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
        prefs().edit()
            .putString(KEY_IV, Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .putString(KEY_CIPHER, Base64.encodeToString(cipherText, Base64.NO_WRAP))
            .apply()
        Log.i(TAG, "已加密保存 API Key：${cipherText.size} 字节")
    }

    private fun loadKey(): String? {
        val iv = prefs().getString(KEY_IV, null) ?: return null
        val cipherText = prefs().getString(KEY_CIPHER, null) ?: return null
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(
            Cipher.DECRYPT_MODE,
            secretKey(),
            javax.crypto.spec.GCMParameterSpec(128, Base64.decode(iv, Base64.NO_WRAP)),
        )
        return String(cipher.doFinal(Base64.decode(cipherText, Base64.NO_WRAP)), Charsets.UTF_8)
    }

    private fun secretKey(): SecretKey {
        val store = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val existing = (store.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)?.secretKey
        if (existing != null) return existing
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return generator.generateKey()
    }

    private fun configFile(): File = File(File(EnginePaths.serverRoot(context), ".zcode"), "v2/provider_config.json")

    private fun externalSource(): File? =
        context.getExternalFilesDir(null)?.let { File(File(it, "zmo-provider"), "provider_config.json") }

    private fun prefs() = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    companion object {
        const val CHANNEL = "zmo/byok"
        private const val TAG = "ZmoByok"
        private const val PREFS = "zmo_byok"
        private const val KEY_ALIAS = "zmo_byok_key"
        private const val KEY_IV = "api_key_iv"
        private const val KEY_CIPHER = "api_key_cipher"
        private const val KEY_IN_APP = "in_app_config"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
    }
}
