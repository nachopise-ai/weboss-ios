package com.metrolist.shared.network

import io.ktor.client.HttpClient
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.client.request.get
import io.ktor.client.request.header
import io.ktor.client.statement.bodyAsText
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpStatusCode
import io.ktor.http.headersOf
import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals

class ProviderCredentialRedirectsTest {
    @Test
    fun sameOriginRedirectContinuesToAuthenticate() = runBlocking {
        assertRedirectCredentials(
            targets = listOf("/finish"),
            expectedCredentialPresence = listOf(true, true),
        )
    }

    @Test
    fun redirectToAnotherHostOrPortOmitsProviderCredentials() = runBlocking {
        for (target in listOf("https://other.example.test/finish", "https://provider.example.test:8443/finish")) {
            assertRedirectCredentials(
                targets = listOf(target),
                expectedCredentialPresence = listOf(true, false),
            )
        }
    }

    @Test
    fun aChainDoesNotRestoreCredentialsAfterLeavingTheOrigin() = runBlocking {
        assertRedirectCredentials(
            targets = listOf("https://other.example.test/step", "https://provider.example.test/finish"),
            expectedCredentialPresence = listOf(true, false, false),
        )
    }

    private suspend fun assertRedirectCredentials(targets: List<String>, expectedCredentialPresence: List<Boolean>) {
        val credentialPresence = mutableListOf<Boolean>()
        val engine = MockEngine { request ->
            val gemini = request.headers["x-goog-api-key"]
            val anthropic = request.headers["x-api-key"]
            assertEquals(if (expectedCredentialPresence[credentialPresence.size]) "fictional-gemini" else null, gemini)
            assertEquals(if (expectedCredentialPresence[credentialPresence.size]) "fictional-anthropic" else null, anthropic)
            assertEquals("keep", request.headers["x-test-request"])
            credentialPresence.add(gemini == "fictional-gemini" && anthropic == "fictional-anthropic")
            val target = targets.getOrNull(credentialPresence.lastIndex)
            if (target == null) {
                respond("finished")
            } else {
                respond("", HttpStatusCode.Found, headersOf(HttpHeaders.Location, target))
            }
        }
        HttpClient(engine) { install(ProviderCredentialRedirects) }.use { client ->
            val response = client.get("https://provider.example.test/start") {
                header("x-goog-api-key", "fictional-gemini")
                header("x-api-key", "fictional-anthropic")
                header("x-test-request", "keep")
            }
            assertEquals("finished", response.bodyAsText())
            assertEquals(expectedCredentialPresence, credentialPresence)
        }
    }
}

