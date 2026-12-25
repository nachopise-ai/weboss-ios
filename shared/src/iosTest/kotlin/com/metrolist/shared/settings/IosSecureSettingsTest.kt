package com.metrolist.shared.settings

import com.russhwolf.settings.ExperimentalSettingsImplementation
import com.russhwolf.settings.KeychainSettings
import com.russhwolf.settings.MapSettings
import platform.Foundation.NSUUID
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import com.russhwolf.settings.Settings as SettingsStore

@OptIn(ExperimentalSettingsImplementation::class)
class IosSecureSettingsTest {
    @Test
    fun geminiCredentialsMigrateToAnIsolatedKeychainAndReopen() {
        val service = "com.metrolist.tests.settings.${NSUUID().UUIDString}"
        val keychain = KeychainSettings(service)
        try {
            verifyMigration(keychain, reopen = { KeychainSettings(service) })
        } finally {
            keychain.remove(LYRICS_KEY)
            keychain.remove(DJ_KEY)
        }
    }

    @Test
    fun keychainFailurePreservesTheExistingCredentialForRetry() {
        val ordinary = MapSettings()
        ordinary.putString(LYRICS_KEY, LYRICS_CREDENTIAL)
        val secure = MapSettings()
        val unavailable = object : SettingsStore by secure {
            override fun putString(key: String, value: String) {
                error("Synthetic Keychain write failure")
            }
        }

        assertFailsWith<IllegalStateException> { IosSecureSettings(ordinary, unavailable) }
        assertEquals(LYRICS_CREDENTIAL, ordinary.getStringOrNull(LYRICS_KEY))
        assertFalse(secure.hasKey(LYRICS_KEY))
        assertEquals(LYRICS_CREDENTIAL, IosSecureSettings(ordinary, secure).getStringOrNull(LYRICS_KEY))
        assertFalse(ordinary.hasKey(LYRICS_KEY))
    }

    private fun verifyMigration(keychain: SettingsStore, reopen: () -> SettingsStore) {
        val ordinary = MapSettings()
        ordinary.putString(LYRICS_KEY, LYRICS_CREDENTIAL)
        ordinary.putString(DJ_KEY, "obsolete-fixture")
        ordinary.putString("test-preference", "normal")
        keychain.putString(DJ_KEY, DJ_CREDENTIAL)

        val initial = IosSecureSettings(ordinary, keychain)
        assertFalse(ordinary.hasKey(LYRICS_KEY))
        assertFalse(ordinary.hasKey(DJ_KEY))
        assertEquals(LYRICS_CREDENTIAL, keychain.getStringOrNull(LYRICS_KEY))
        assertEquals(DJ_CREDENTIAL, keychain.getStringOrNull(DJ_KEY))
        assertEquals("normal", initial.getStringOrNull("test-preference"))
        assertFalse(keychain.hasKey("test-preference"))

        val reopened = IosSecureSettings(ordinary, reopen())
        assertEquals(LYRICS_CREDENTIAL, reopened.getStringOrNull(LYRICS_KEY))
        assertEquals(DJ_CREDENTIAL, reopened.getStringOrNull(DJ_KEY))
        reopened.remove(LYRICS_KEY)
        assertNull(reopen().getStringOrNull(LYRICS_KEY))
        assertEquals(DJ_CREDENTIAL, reopen().getStringOrNull(DJ_KEY))
    }

    private companion object {
        const val LYRICS_KEY = "lyricsAiApiKeys"
        const val DJ_KEY = "djGeminiApiKeys"
        const val LYRICS_CREDENTIAL = """{"Gemini":"fixture-lyrics"}"""
        const val DJ_CREDENTIAL = """{"Gemini":"fixture-dj"}"""
    }
}
