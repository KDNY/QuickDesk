package com.quickcoder.quickdesk_android.skills

import org.json.JSONArray
import org.json.JSONObject

/*
 * Pure logic of the Android skills (no Android framework types), unit-tested on the JVM:
 * the UI-tree JSON, card-number redaction, the payment-app guard, tool schemas and MCP result shapes.
 */

/** One accessibility node, flattened (depth-first order; [id] is the index in that order). */
data class UiNodeData(
    val id: Int,
    val parent: Int,
    val cls: String,
    val text: String?,
    val desc: String?,
    val resId: String?,
    val left: Int,
    val top: Int,
    val right: Int,
    val bottom: Int,
    val clickable: Boolean,
    val editable: Boolean,
    val scrollable: Boolean,
    val checked: Boolean,
    val focused: Boolean,
    val password: Boolean,
)

object Redactor {
    const val MASK = "•••"

    // 13–19 digits, optionally grouped by spaces or dashes (card numbers as typed or printed).
    private val digitRun = Regex("""(?<!\d)(?:\d[ -]?){12,18}\d(?!\d)""")

    /** Replaces anything that looks like a card number (Luhn-valid 13–19 digit run) with [MASK]. */
    fun redact(text: String?): String? {
        if (text.isNullOrEmpty()) return text
        return digitRun.replace(text) { m ->
            val digits = m.value.filter { it.isDigit() }
            if (digits.length in 13..19 && luhn(digits)) MASK else m.value
        }
    }

    fun luhn(digits: String): Boolean {
        var sum = 0
        var double = false
        for (i in digits.length - 1 downTo 0) {
            var d = digits[i] - '0'
            if (d !in 0..9) return false
            if (double) {
                d *= 2
                if (d > 9) d -= 9
            }
            sum += d
            double = !double
        }
        return sum % 10 == 0
    }
}

object PaymentGuard {
    /**
     * Always refused, plus whatever answers the CodePay intent on the device (resolved at runtime).
     * com.mxaitw.pay.saas is installed on the Main POS (SM-X230); whether it is the card app is unconfirmed,
     * so it is denied to be safe.
     */
    val DEFAULT_DENY = setOf("com.mxaitw.pay.saas")
    const val CODEPAY_ACTION = "com.codepay.transaction.call"

    /** Returns the first denied package on screen, or null when every visible package is allowed. */
    fun deniedPackage(visiblePackages: Collection<String>, deny: Set<String>): String? =
        visiblePackages.firstOrNull { it in deny }
}

object UiTreeJson {
    const val MAX_NODES = 1500

    fun flags(n: UiNodeData): String = buildString {
        if (n.clickable) append('c')
        if (n.editable) append('e')
        if (n.scrollable) append('s')
        if (n.checked) append('k')
        if (n.focused) append('f')
    }

    fun node(n: UiNodeData): JSONObject = JSONObject().apply {
        put("id", n.id)
        put("parent", n.parent)
        put("cls", n.cls.substringAfterLast('.'))
        val text = if (n.password) Redactor.MASK else Redactor.redact(n.text)
        if (!text.isNullOrEmpty()) put("text", text)
        val desc = Redactor.redact(n.desc)
        if (!desc.isNullOrEmpty()) put("desc", desc)
        if (!n.resId.isNullOrEmpty()) put("res_id", n.resId)
        put("bounds", JSONArray(listOf(n.left, n.top, n.right, n.bottom)))
        val f = flags(n)
        if (f.isNotEmpty()) put("flags", f)
    }

    fun tree(
        snapshot: Int,
        pkg: String?,
        display: Triple<Int, Int, Int>,
        nodes: List<UiNodeData>,
        truncated: Boolean,
    ): JSONObject = JSONObject().apply {
        put("snapshot", snapshot)
        put("package", pkg ?: "")
        put(
            "display",
            JSONObject().put("w", display.first).put("h", display.second).put("rotation", display.third),
        )
        put("nodes", JSONArray(nodes.map { node(it) }))
        if (truncated) put("truncated", true)
    }

    /** find_node matching (case-insensitive contains unless [exact]). */
    fun matches(n: UiNodeData, query: String, match: String, exact: Boolean): Boolean {
        fun hit(v: String?) = v != null && if (exact) v.equals(query, true) else v.contains(query, true)
        return when (match) {
            "text" -> !n.password && hit(n.text)
            "desc" -> hit(n.desc)
            "res_id" -> hit(n.resId)
            else -> (!n.password && hit(n.text)) || hit(n.desc) || hit(n.resId)
        }
    }
}

/** MCP CallToolResult shapes. */
object McpResult {
    fun text(text: String): JSONObject = JSONObject()
        .put("content", JSONArray().put(JSONObject().put("type", "text").put("text", text)))
        .put("isError", false)

    fun json(obj: Any): JSONObject = text(obj.toString())

    fun image(base64: String, mime: String, caption: String?): JSONObject {
        val content = JSONArray().put(JSONObject().put("type", "image").put("data", base64).put("mimeType", mime))
        if (caption != null) content.put(JSONObject().put("type", "text").put("text", caption))
        return JSONObject().put("content", content).put("isError", false)
    }
}

/** The tools as skill_list_tools reports them (MCP Tool objects). */
/**
 * What a silent install (M4, Device Owner only) may put on the device: DialPOS apps and QuickDesk itself,
 * signed only by certificates listed here, never an older version, fetched over HTTPS (or from this device).
 */
object ApkPolicy {
    /** SHA-256 of the DialPOS release signing certificate: the only key a com.dialpos.* APK may carry. */
    const val DIALPOS_CERT = "3e41cfcef630ef14499c1253505ae46889e71cf52e7023a294ba0e1c7f0cc993"

    /**
     * The only key a QuickDesk APK may carry: the QuickDesk release key ("CN=QuickDesk for DialPOS",
     * made 2026-12-17, kept outside the repo; see android/app/build.gradle.kts). Debug builds never pass.
     */
    const val QUICKDESK_CERT = "b77af7577c8caeb12535287aea5442d1ca500a522a78311a9e3aac3bd2864bf0"

    private val SHA256 = Regex("^[0-9a-f]{64}$")

    fun sha256Valid(hex: String): Boolean = SHA256.matches(hex)

    /** https to any host, or plain http to this device only (the network config allows no other cleartext). */
    fun urlAllowed(url: String): Boolean {
        val u = try {
            java.net.URI(url)
        } catch (_: Throwable) {
            return false
        }
        val host = u.host?.lowercase() ?: return false
        return when (u.scheme?.lowercase()) {
            "https" -> true
            "http" -> host == "127.0.0.1" || host == "localhost"
            else -> false
        }
    }

    /** Null when the APK may be installed, else why not. */
    fun refusal(
        packageName: String,
        selfPackage: String,
        signerSha256: List<String>,
        newVersion: Long,
        installedVersion: Long?,
    ): String? {
        val expected = when {
            packageName == selfPackage -> QUICKDESK_CERT
            packageName.startsWith("com.dialpos.") -> DIALPOS_CERT
            else -> return "refused: only DialPOS apps and DialPOS Support can be installed (APK is $packageName)"
        }
        return when {
            signerSha256.isEmpty() -> "refused: the APK is not signed"
            signerSha256.any { it.lowercase() != expected } ->
                "refused: signed by a certificate that is not the one for $packageName " +
                    "(${signerSha256.first().take(16)}…)"
            installedVersion != null && newVersion < installedVersion ->
                "refused: version $newVersion is older than the installed $installedVersion"
            else -> null
        }
    }
}

object SkillSchemas {
    private fun prop(type: String, description: String, extra: JSONObject.() -> Unit = {}) =
        JSONObject().put("type", type).put("description", description).apply(extra)

    private fun tool(name: String, description: String, props: Map<String, JSONObject>, required: List<String>) =
        JSONObject()
            .put("name", name)
            .put("description", description)
            .put(
                "inputSchema",
                JSONObject()
                    .put("type", "object")
                    .put("properties", JSONObject().apply { props.forEach { (k, v) -> put(k, v) } })
                    .put("required", JSONArray(required)),
            )

    private val nodeRef = mapOf(
        "node_id" to prop("integer", "id from get_ui_tree / find_node"),
        "snapshot" to prop("integer", "snapshot number the node_id came from; a stale one is refused"),
    )

    /** Listed only on a Device Owner with "Allow updates and restart" switched on. */
    val DEVICE_TOOLS: JSONArray by lazy {
        JSONArray(
            listOf(
                tool(
                    "install_app",
                    "Android (Device Owner): silently install or update a DialPOS app or DialPOS Support from an APK URL " +
                        "(https, or http://127.0.0.1 on the device). Only APKs signed with our certificates, never an " +
                        "older version. The app restarts: ask staff first, never during service or a payment. " +
                        "Updating DialPOS Support itself drops this session; it reconnects.",
                    mapOf(
                        "url" to prop("string", "APK download URL"),
                        "sha256" to prop("string", "expected SHA-256 of the APK file, 64 hex characters"),
                    ),
                    listOf("url", "sha256"),
                ),
                tool(
                    "restart_device",
                    "Android (Device Owner): restart the device. Ask staff first; never during service or a " +
                        "payment. This session drops and reconnects after boot (screen lock permitting).",
                    emptyMap(),
                    emptyList(),
                ),
            ),
        )
    }

    val TOOLS: JSONArray by lazy {
        JSONArray(
            listOf(
                tool(
                    "get_ui_tree",
                    "Android: the active window's accessibility tree as compact JSON (ids, class, text, " +
                        "content description, resource id, bounds [l,t,r,b], flags c=clickable e=editable " +
                        "s=scrollable k=checked f=focused). Card numbers and password fields are masked.",
                    mapOf(
                        "max_depth" to prop("integer", "default 25"),
                        "include_invisible" to prop("boolean", "default false"),
                    ),
                    emptyList(),
                ),
                tool(
                    "find_node",
                    "Android: find nodes in the active window by text, description or resource id.",
                    mapOf(
                        "query" to prop("string", "text to look for"),
                        "match" to prop("string", "text | desc | res_id | any (default any)") {
                            put("enum", JSONArray(listOf("text", "desc", "res_id", "any")))
                        },
                        "exact" to prop("boolean", "default false (contains, case-insensitive)"),
                        "limit" to prop("integer", "default 10"),
                    ),
                    listOf("query"),
                ),
                tool(
                    "tap_node",
                    "Android: tap a node from the latest get_ui_tree / find_node snapshot.",
                    nodeRef + mapOf("long" to prop("boolean", "long press, default false")),
                    listOf("node_id", "snapshot"),
                ),
                tool(
                    "tap_xy",
                    "Android: tap screen pixel coordinates.",
                    mapOf(
                        "x" to prop("integer", "x in screen pixels"),
                        "y" to prop("integer", "y in screen pixels"),
                        "long" to prop("boolean", "long press, default false"),
                    ),
                    listOf("x", "y"),
                ),
                tool(
                    "swipe",
                    "Android: swipe between two screen points.",
                    mapOf(
                        "x1" to prop("integer", "start x"),
                        "y1" to prop("integer", "start y"),
                        "x2" to prop("integer", "end x"),
                        "y2" to prop("integer", "end y"),
                        "duration_ms" to prop("integer", "default 300"),
                    ),
                    listOf("x1", "y1", "x2", "y2"),
                ),
                tool(
                    "input_text",
                    "Android: set the text of an editable node (refused on password fields).",
                    nodeRef + mapOf(
                        "text" to prop("string", "text to enter"),
                        "append" to prop("boolean", "append instead of replace, default false"),
                    ),
                    listOf("node_id", "snapshot", "text"),
                ),
                tool(
                    "global_action",
                    "Android: system action.",
                    mapOf(
                        "action" to prop("string", "BACK | HOME | RECENTS | NOTIFICATIONS | QUICK_SETTINGS") {
                            put("enum", JSONArray(listOf("BACK", "HOME", "RECENTS", "NOTIFICATIONS", "QUICK_SETTINGS")))
                        },
                    ),
                    listOf("action"),
                ),
                tool(
                    "launch_app",
                    "Android: open an app (DialPOS apps and Settings only).",
                    mapOf("package" to prop("string", "package name, e.g. com.dialpos.tablet")),
                    listOf("package"),
                ),
                tool(
                    "screenshot",
                    "Android: JPEG screenshot without a screen-sharing prompt (about 1 per second). " +
                        "overlay_nodes draws the clickable nodes of a fresh snapshot with their ids.",
                    mapOf(
                        "scale" to prop("number", "0.25–1, default 0.5"),
                        "overlay_nodes" to prop("boolean", "default false"),
                    ),
                    emptyList(),
                ),
                tool(
                    "device_info",
                    "Android: model, Android version and security patch, battery, network (Wi-Fi signal, " +
                        "link speed, IP), storage, memory, uptime, foreground app, accessibility/Shizuku " +
                        "status and installed DialPOS app versions.",
                    emptyMap(),
                    emptyList(),
                ),
                tool(
                    "pos_diagnostics",
                    "DialPOS Main POS: the store server's /health and /diagnostics on this device (role, " +
                        "versions, LAN devices, cloud sync, printers, payment provider). Status only: no " +
                        "orders, customers or card data.",
                    emptyMap(),
                    emptyList(),
                ),
            ),
        )
    }
}
