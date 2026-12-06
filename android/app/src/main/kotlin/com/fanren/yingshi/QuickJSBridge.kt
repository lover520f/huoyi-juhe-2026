package com.fanren.yingshi

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import org.jsoup.Jsoup
import org.jsoup.nodes.Element

class QuickJSBridge {
    // eval 并发上限 3：原来是无界的 newCachedThreadPool，市场自动
    // 更新、手点安装 probe、打开插件站三路能同时跑多个 eval，每个
    // QuickJS runtime 堆上限 32MB 再加 jsoup 解析，内存峰值没顶，
    // 鸿蒙容器内存更紧时会被系统杀掉（外观就是闪退）。改成固定
    // 3 线程池把同时执行的 eval 收住，多出来的排队；status 等轻
    // 调用不走这个池，不受影响。
    private val executor = Executors.newFixedThreadPool(3)
    private val mainHandler = Handler(Looper.getMainLooper())

    companion object {
        // 库缺失时不许炸启动：QuickJSBridge 在引擎装配时就实例化，
        // 这里抛 UnsatisfiedLinkError 会直接闪退。改为惰性加载：
        // 库在才能调 nativeEval，缺失时 eval 回 quickjs_unavailable、
        // status 如实报不可用，绝不在启动时抛。
        @Volatile
        private var nativeLoaded: Boolean? = null

        private fun ensureNativeLoaded(): Boolean {
            nativeLoaded?.let { return it }
            val loaded = try {
                System.loadLibrary("huoyi_quickjs")
                true
            } catch (error: Throwable) {
                false
            }
            nativeLoaded = loaded
            return loaded
        }

        // 真求值探针的通过标记（探针本体是实例方法，见下方
        // probeNativeEval：nativeEval 是实例 external fun，companion
        // 里调不到）。标记放 companion 是因为它记的是进程级事实。
        @Volatile
        var evalProbePassed: Boolean = false

        private val httpClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .connectTimeout(10, TimeUnit.SECONDS)
                .readTimeout(15, TimeUnit.SECONDS)
                .build()
        }

        private const val USER_AGENT =
            "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120.0 Mobile Safari/537.36"

        @JvmStatic
        fun fetch(url: String): String? {
            return try {
                val request = Request.Builder().url(url)
                    .header("User-Agent", USER_AGENT)
                    .build()
                httpClient.newCall(request).execute().use { response ->
                    if (!response.isSuccessful) return@use null
                    // 与 requestJson 同口径设体积上限：原来用
                    // body.string() 整页无上限读入，插件 init 里
                    // fetch 一个大页面就能把内存顶爆（鸿蒙容器
                    // 内存更紧，被系统杀掉外观就是闪退）。改读
                    // bytes、上限 8MB、按 UTF-8 解码；超限按失败
                    // 回 null（JS 侧 fetch failed），不截半页
                    // 假装成功。
                    val bytes = response.body?.bytes() ?: return@use null
                    if (bytes.size > 8 * 1024 * 1024) return@use null
                    String(bytes, Charsets.UTF_8)
                }
            } catch (error: Throwable) {
                null
            }
        }

        @JvmStatic
        fun requestJson(arg: String): String {
            return try {
                val json = JSONObject(arg)
                val url = json.optString("url")
                if (url.isEmpty()) return ""
                val method = json.optString("method", "GET").ifEmpty { "GET" }.uppercase()
                val headers = json.optJSONObject("headers")
                val bodyText = json.optString("body", "")
                val builder = Request.Builder().url(url)
                    .header("User-Agent", USER_AGENT)
                    .header("Accept", "*/*")
                if (headers != null) {
                    for (key in headers.keys()) {
                        builder.header(key, headers.optString(key))
                    }
                }
                val request = if (method == "GET" || method == "HEAD") {
                    builder.method(method, null).build()
                } else {
                    val body = bodyText.toRequestBody("application/x-www-form-urlencoded".toMediaTypeOrNull())
                    builder.method(method, body).build()
                }
                httpClient.newCall(request).execute().use { response ->
                    val bytes = response.body?.bytes() ?: return ""
                    val text = bytes.take(8 * 1024 * 1024).toByteArray().toString(Charsets.UTF_8)
                    text
                }
            } catch (error: Throwable) {
                ""
            }
        }

        private fun splitRule(rule: String): Pair<String, String> {
            val parts = rule.split("&&")
            if (parts.size == 1) return parts[0].trim() to "Text"
            val last = parts.last().trim()
            return parts.dropLast(1).joinToString("&&").trim() to last
        }

        private fun extract(element: Element, attr: String): String {
            return when (attr.lowercase()) {
                "", "text" -> element.text()
                "html", "outerhtml", "outer" -> element.outerHtml()
                "innerhtml", "inner" -> element.html()
                else -> element.attr(attr)
            }
        }

        private fun parseHtmlArgs(arg: String): Triple<String, String, String> {
            val json = JSONObject(arg)
            val html = json.optString("html")
            val selector = json.optString("selector")
            val attr = json.optString("attr")
            return Triple(html, selector, attr)
        }

        @JvmStatic
        fun pdfaJson(arg: String): String {
            return try {
                val (html, selector, _) = parseHtmlArgs(arg)
                val (css, _) = splitRule(selector)
                val elements = Jsoup.parse(html).select(css)
                val array = JSONArray()
                for (element in elements) array.put(element.outerHtml())
                array.toString()
            } catch (error: Throwable) {
                "[]"
            }
        }

        @JvmStatic
        fun pdfhJson(arg: String): String {
            return try {
                val (html, selector, _) = parseHtmlArgs(arg)
                val (css, attr) = splitRule(selector)
                val first = Jsoup.parse(html).select(css).firstOrNull() ?: return ""
                extract(first, attr)
            } catch (error: Throwable) {
                ""
            }
        }

        @JvmStatic
        fun pdJson(arg: String): String {
            return try {
                val (html, selector, attrArg) = parseHtmlArgs(arg)
                val (css, attr) = if (attrArg.isNotEmpty()) {
                    selector to attrArg
                } else {
                    splitRule(selector)
                }
                val first = Jsoup.parse(html).select(css).firstOrNull() ?: return ""
                extract(first, attr)
            } catch (error: Throwable) {
                ""
            }
        }
    }

    // 真求值探针：.so 能加载不等于引擎能用——JNI 符号/FindClass 的
    // 包名对不上时 loadLibrary 照样成功、第一次 eval 才抛
    // UnsatisfiedLinkError，旧 status 只验加载就报可用，是假绿，
    // 把整条 JS 链（蜘蛛/idj 插件/Legado/海阔垫片）的全灭掩盖成
    // 「引擎正常、站点内容失败」。status 改为真跑一段最廉价的
    // 脚本，拿到 ok 信封才报可用；探针通过才缓存，失败不缓存
    // （下次 status 再探，给重启/重装留恢复机会）。
    private fun probeNativeEval(): Boolean {
        if (evalProbePassed) return true
        if (!ensureNativeLoaded()) return false
        val passed = try {
            val envelope = nativeEval("1+1", 3000)
            JSONObject(envelope).optBoolean("ok", false)
        } catch (error: Throwable) {
            android.util.Log.e("QuickJSBridge", "QuickJS eval probe failed", error)
            false
        }
        evalProbePassed = passed
        return passed
    }

    fun register(messenger: io.flutter.plugin.common.BinaryMessenger): MethodChannel {
        val channel = MethodChannel(messenger, "juhe/quickjs")
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "eval" -> {
                    val script = call.argument<String>("script")
                    if (script == null) {
                        result.error("invalid_argument", "缺少 JS 脚本", null)
                    } else {
                        val timeout = call.argument<Int>("timeoutMs") ?: 10000
                        executor.execute {
                            try {
                                if (!ensureNativeLoaded()) {
                                    mainHandler.post {
                                        result.error("quickjs_unavailable", "JS 引擎不可用", null)
                                    }
                                } else {
                                    val value = nativeEval(script, timeout)
                                    mainHandler.post { result.success(value) }
                                }
                            } catch (error: Throwable) {
                                // 原文（UnsatisfiedLinkError 的英文长句等）
                                // 只进日志；过桥只回固定中文，界面不许
                                // 再出现 JNI 英文原文。
                                android.util.Log.e("QuickJSBridge", "nativeEval failed", error)
                                mainHandler.post {
                                    result.error("quickjs_error", "JS 引擎调用失败", null)
                                }
                            }
                        }
                    }
                }
                "status" -> {
                    if (!ensureNativeLoaded()) {
                        result.success("{\"available\":false,\"engine\":\"\"}")
                    } else if (evalProbePassed) {
                        result.success(
                            "{\"available\":true,\"engine\":\"QuickJS 2024-01-13\"}"
                        )
                    } else {
                        // 探针要真跑一次 eval，放执行池里跑、回主线程
                        // 再应答，不在通道线程上同步等原生求值。
                        executor.execute {
                            val passed = probeNativeEval()
                            mainHandler.post {
                                result.success(
                                    if (passed) {
                                        "{\"available\":true,\"engine\":\"QuickJS 2024-01-13\"}"
                                    } else {
                                        "{\"available\":false,\"engine\":\"\"}"
                                    }
                                )
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        return channel
    }

    fun shutdown() {
        executor.shutdownNow()
    }

    private external fun nativeEval(script: String, timeoutMs: Int): String
}
