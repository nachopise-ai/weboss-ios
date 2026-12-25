package com.metrolist.shared.backup

import kotlin.concurrent.Volatile
import kotlin.io.encoding.Base64

/** Performs authenticated encryption in the iOS host using CryptoKit and Keychain. */
interface IosBackupSettingsCipher {
    fun seal(plaintextBase64: String, purpose: String): String?

    fun open(ciphertextBase64: String, purpose: String): String?
}

object IosAutomaticBackupSettings {
    @Volatile
    private var provider: IosBackupSettingsCipher? = null

    private const val ARCHIVE = "WBOSIA1!"
    private const val RECOVERY = "WBOSIR1!"
    private val archiveHeader = ARCHIVE.encodeToByteArray()
    private val recoveryHeader = RECOVERY.encodeToByteArray()
    private const val DIGEST_BYTES = 64
    private const val CIPHER_OVERHEAD = 28 // CryptoKit's combined AES-GCM nonce and tag.
    internal const val STORED_LIMIT = BackupArchiveLimits.SETTINGS_BYTES + 8 + DIGEST_BYTES + CIPHER_OVERHEAD

    fun register(cipher: IosBackupSettingsCipher) {
        provider = cipher
    }

    internal fun replaceCipherForTest(cipher: IosBackupSettingsCipher?): IosBackupSettingsCipher? {
        val previous = provider
        provider = cipher
        return previous
    }

    internal fun isProtected(stored: ByteArray): Boolean =
        hasHeader(stored, archiveHeader)

    internal fun seal(settings: ByteArray, databaseHash: String): ByteArray {
        requireBackupSize(settings.size.toLong(), BackupArchiveLimits.SETTINGS_BYTES)
        val digest = databaseHash.encodeToByteArray()
        check(digest.size == DIGEST_BYTES) { "Invalid database digest" }
        return archiveHeader + encrypt(digest + settings, ARCHIVE)
    }

    internal fun open(stored: ByteArray, databaseHash: () -> String): ByteArray {
        if (!isProtected(stored)) {
            requireBackupSize(stored.size.toLong(), BackupArchiveLimits.SETTINGS_BYTES)
            return stored
        }
        requireBackupSize(stored.size.toLong(), STORED_LIMIT)
        val plaintext = decrypt(stored, archiveHeader, ARCHIVE)
        check(plaintext.size >= DIGEST_BYTES) { "Invalid decrypted backup settings" }
        check(plaintext.copyOfRange(0, DIGEST_BYTES).decodeToString() == databaseHash()) {
            "The database does not match the automatic backup settings"
        }
        return plaintext.copyOfRange(DIGEST_BYTES, plaintext.size)
    }

    internal fun sealRecovery(state: ByteArray): ByteArray {
        requireBackupSize(state.size.toLong(), BackupArchiveLimits.SETTINGS_BYTES)
        return recoveryHeader + encrypt(state, RECOVERY)
    }

    internal fun openRecovery(stored: ByteArray): ByteArray {
        val state =
            if (hasHeader(stored, recoveryHeader)) {
                requireBackupSize(stored.size.toLong(), STORED_LIMIT)
                decrypt(stored, recoveryHeader, RECOVERY)
            } else {
                check(!isProtected(stored)) { "An automatic backup cannot be used as restore recovery state" }
                stored
            }
        requireBackupSize(state.size.toLong(), BackupArchiveLimits.SETTINGS_BYTES)
        return state
    }

    private fun hasHeader(stored: ByteArray, header: ByteArray): Boolean =
        stored.size >= header.size && header.indices.all { stored[it] == header[it] }

    private fun encrypt(plaintext: ByteArray, purpose: String): ByteArray {
        val cipher = checkNotNull(provider) { "Backup settings encryption is unavailable" }
        val sealed = checkNotNull(cipher.seal(Base64.encode(plaintext), purpose)) { "Could not encrypt backup settings" }
        val encrypted = Base64.decode(sealed)
        check(encrypted.size == plaintext.size + CIPHER_OVERHEAD) { "Invalid encrypted backup settings" }
        return encrypted
    }

    private fun decrypt(stored: ByteArray, header: ByteArray, purpose: String): ByteArray {
        check(stored.size >= header.size + CIPHER_OVERHEAD) { "Invalid encrypted backup settings" }
        val cipher = checkNotNull(provider) { "Backup settings encryption is unavailable" }
        val ciphertext = stored.copyOfRange(header.size, stored.size)
        val opened = checkNotNull(cipher.open(Base64.encode(ciphertext), purpose)) { "Could not decrypt backup settings" }
        val plaintext = Base64.decode(opened)
        check(plaintext.size == ciphertext.size - CIPHER_OVERHEAD) { "Invalid decrypted backup settings" }
        return plaintext
    }
}
