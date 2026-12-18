package com.quickcoder.quickdesk_android.skills

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SkillCoreTest {
    private fun node(
        id: Int = 0,
        text: String? = null,
        desc: String? = null,
        resId: String? = null,
        clickable: Boolean = false,
        editable: Boolean = false,
        password: Boolean = false,
    ) = UiNodeData(
        id, -1, "android.widget.Button", text, desc, resId, 1, 2, 3, 4,
        clickable, editable, false, false, false, password,
    )

    @Test fun luhn() {
        assertTrue(Redactor.luhn("4111111111111111"))
        assertFalse(Redactor.luhn("4111111111111112"))
    }

    @Test fun cardNumbersAreMasked() {
        assertEquals("Card ••• approved", Redactor.redact("Card 4111 1111 1111 1111 approved"))
        assertEquals("•••", Redactor.redact("4111-1111-1111-1111"))
        assertEquals("•••", Redactor.redact("378282246310005")) // Amex, 15 digits
    }

    @Test fun otherNumbersStay() {
        // Order totals, phone numbers, non-Luhn runs and short numbers are not card numbers.
        assertEquals("Total $1,234.56", Redactor.redact("Total $1,234.56"))
        assertEquals("Call 7189098511", Redactor.redact("Call 7189098511"))
        assertEquals("Ref 4111111111111112", Redactor.redact("Ref 4111111111111112"))
        assertNull(Redactor.redact(null))
    }

    @Test fun paymentGuard() {
        val deny = PaymentGuard.DEFAULT_DENY + "com.codepay.app"
        assertEquals("com.codepay.app", PaymentGuard.deniedPackage(listOf("com.dialpos.tablet", "com.codepay.app"), deny))
        assertEquals("com.mxaitw.pay.saas", PaymentGuard.deniedPackage(listOf("com.mxaitw.pay.saas"), deny))
        assertNull(PaymentGuard.deniedPackage(listOf("com.dialpos.tablet"), deny))
        assertNull(PaymentGuard.deniedPackage(emptyList(), deny))
    }

    @Test fun nodeJson() {
        val j = UiTreeJson.node(node(id = 7, text = "Pay", resId = "com.dialpos.tablet:id/pay", clickable = true))
        assertEquals(7, j.getInt("id"))
        assertEquals("Button", j.getString("cls"))
        assertEquals("Pay", j.getString("text"))
        assertEquals("c", j.getString("flags"))
        assertEquals("[1,2,3,4]", j.getJSONArray("bounds").toString())
        assertFalse(j.has("desc"))
    }

    @Test fun passwordTextIsMasked() {
        val j = UiTreeJson.node(node(text = "1234", editable = true, password = true))
        assertEquals(Redactor.MASK, j.getString("text"))
        assertFalse(UiTreeJson.matches(node(text = "1234", password = true), "1234", "any", false))
    }

    @Test fun findMatching() {
        val n = node(text = "Send to Kitchen", desc = "send", resId = "id/send_btn")
        assertTrue(UiTreeJson.matches(n, "kitchen", "text", false))
        assertFalse(UiTreeJson.matches(n, "kitchen", "text", true))
        assertTrue(UiTreeJson.matches(n, "send_btn", "res_id", false))
        assertFalse(UiTreeJson.matches(n, "send_btn", "desc", false))
        assertTrue(UiTreeJson.matches(n, "SEND", "any", false))
    }

    @Test fun toolSchemas() {
        val names = (0 until SkillSchemas.TOOLS.length()).map { SkillSchemas.TOOLS.getJSONObject(it).getString("name") }
        assertEquals(
            listOf("get_ui_tree", "find_node", "tap_node", "tap_xy", "swipe", "input_text", "global_action", "launch_app", "screenshot", "device_info", "pos_diagnostics"),
            names,
        )
        for (i in 0 until SkillSchemas.TOOLS.length()) {
            assertEquals("object", SkillSchemas.TOOLS.getJSONObject(i).getJSONObject("inputSchema").getString("type"))
        }
    }

    @Test fun mcpResult() {
        val r = McpResult.text("hi")
        assertFalse(r.getBoolean("isError"))
        assertEquals("hi", r.getJSONArray("content").getJSONObject(0).getString("text"))
        val img = McpResult.image("AAA", "image/jpeg", "cap")
        assertEquals("image", img.getJSONArray("content").getJSONObject(0).getString("type"))
        assertEquals(2, img.getJSONArray("content").length())
    }

    private val dialpos = "3e41cfcef630ef14499c1253505ae46889e71cf52e7023a294ba0e1c7f0cc993"
    private val self = "com.quickcoder.quickdesk_android"

    @Test fun apkPolicy_allowsOurSignedApps_upgradeOrSameVersion() {
        assertNull(ApkPolicy.refusal("com.dialpos.tablet", self, listOf(dialpos), 6, 6))
        assertNull(ApkPolicy.refusal("com.dialpos.kds", self, listOf(dialpos.uppercase()), 3, null))
        assertNull(ApkPolicy.refusal(self, self, listOf(ApkPolicy.QUICKDESK_CERT), 2, 1))
    }

    @Test fun apkPolicy_refusesOtherApps_otherKeys_downgrades_unsigned() {
        assertTrue(ApkPolicy.refusal("com.android.vending", self, listOf(dialpos), 9, null)!!.contains("only DialPOS"))
        assertTrue(ApkPolicy.refusal("com.dialposx.evil", self, listOf(dialpos), 9, null)!!.contains("only DialPOS"))
        assertTrue(ApkPolicy.refusal("com.dialpos.tablet", self, listOf("ab".repeat(32)), 9, 6)!!.contains("not the one"))
        // Every signer must be ours, not just one of them.
        assertTrue(ApkPolicy.refusal("com.dialpos.tablet", self, listOf(dialpos, "cd".repeat(32)), 9, 6)!!.contains("not the one"))
        // Each key is tied to its app: the QuickDesk key never passes for DialPOS,
        // and the DialPOS key does not pass for QuickDesk.
        assertTrue(ApkPolicy.refusal("com.dialpos.tablet", self, listOf(ApkPolicy.QUICKDESK_CERT), 9, null)!!.contains("not the one"))
        assertTrue(ApkPolicy.refusal(self, self, listOf(dialpos), 9, 1)!!.contains("not the one"))
        // The build PC's debug key (old QuickDesk builds, DialPOS debug builds) passes for nothing.
        val debugKey = "875c07aae9a8441ca0f1971e9b025beec40ca1e075e92e265e61bbbf0aff9b09"
        assertTrue(ApkPolicy.refusal(self, self, listOf(debugKey), 9, 1)!!.contains("not the one"))
        assertTrue(ApkPolicy.refusal("com.dialpos.tablet", self, listOf(dialpos), 5, 6)!!.contains("older"))
        assertTrue(ApkPolicy.refusal("com.dialpos.tablet", self, emptyList(), 9, 6)!!.contains("not signed"))
    }

    @Test fun apkPolicy_urlsAndHashes() {
        assertTrue(ApkPolicy.urlAllowed("https://desk.dialpos.com/apk/dialpos.apk"))
        assertTrue(ApkPolicy.urlAllowed("http://127.0.0.1:8080/a.apk"))
        assertTrue(ApkPolicy.urlAllowed("http://localhost/a.apk"))
        assertFalse(ApkPolicy.urlAllowed("http://192.168.1.10/a.apk"))
        assertFalse(ApkPolicy.urlAllowed("file:///sdcard/a.apk"))
        assertFalse(ApkPolicy.urlAllowed("ftp://x/a.apk"))
        assertFalse(ApkPolicy.urlAllowed("not a url"))
        assertTrue(ApkPolicy.sha256Valid(dialpos))
        assertFalse(ApkPolicy.sha256Valid("xyz"))
        assertFalse(ApkPolicy.sha256Valid(dialpos.uppercase()))
    }

    @Test fun deviceToolSchemas() {
        val names = (0 until SkillSchemas.DEVICE_TOOLS.length()).map { SkillSchemas.DEVICE_TOOLS.getJSONObject(it).getString("name") }
        assertEquals(listOf("install_app", "restart_device"), names)
    }
}
