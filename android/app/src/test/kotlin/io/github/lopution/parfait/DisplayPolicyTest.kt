package io.github.lopution.parfait

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DisplayPolicyTest {
    @Test
    fun `detects ColorOS Realme and OnePlus on Android 11+`() {
        assertTrue(DisplayPolicyChannel.isOplusDisplayPolicyDevice(30, "realme", "realme"))
        assertTrue(DisplayPolicyChannel.isOplusDisplayPolicyDevice(37, "OPPO", "OPPO"))
        assertTrue(DisplayPolicyChannel.isOplusDisplayPolicyDevice(35, "OnePlus", "OnePlus"))
        assertTrue(DisplayPolicyChannel.isOplusDisplayPolicyDevice(34, "Qualcomm", "Realme"))
    }

    @Test
    fun `leaves non-Oplus OEMs and Android 10 untouched`() {
        assertFalse(DisplayPolicyChannel.isOplusDisplayPolicyDevice(29, "realme", "realme"))
        assertFalse(DisplayPolicyChannel.isOplusDisplayPolicyDevice(35, "Google", "google"))
        assertFalse(DisplayPolicyChannel.isOplusDisplayPolicyDevice(35, "samsung", "samsung"))
        assertFalse(DisplayPolicyChannel.isOplusDisplayPolicyDevice(35, "Xiaomi", "Redmi"))
    }
}
