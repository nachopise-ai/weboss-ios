package com.metrolist.shared.api.lyrics

import io.ktor.client.HttpClient
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.http.HttpMethod
import io.ktor.http.encodedPath
import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNull

class GeminiCredentialTransportTest {
    private val gemini = checkNotNull(AiProviderPresets.find("Gemini"))

    @Test
    fun translationKeepsTheLegacyKeyOnlyInTheHeader() = runBlocking {
        val engine = MockEngine { request ->
            assertEquals(HttpMethod.Post, request.method)
            assertEquals("/v1beta/models/gemini-flash-lite-latest:generateContent", request.url.encodedPath)
            assertNull(request.url.parameters["key"])
            assertEquals("keep", request.url.parameters["test"])
            assertEquals("legacy fixture", request.headers["x-goog-api-key"])
            respond("""{"candidates":[{"content":{"parts":[{"text":"{\"lines\":[\"Hola\"]}"}]}}]}""")
        }
        HttpClient(engine).use { client ->
            val result = translate(client, "${gemini.endpoint}?key=legacy%20fixture&test=keep")
            assertEquals(listOf("Hola"), result.getOrThrow().translatedLines)
        }
    }

    @Test
    fun catalogUsesTheKeyHeaderAndPreservesModelListParameters() = runBlocking {
        val engine = MockEngine { request ->
            assertEquals(HttpMethod.Get, request.method)
            assertEquals("/v1beta/models", request.url.encodedPath)
            assertNull(request.url.parameters["key"])
            assertEquals("1000", request.url.parameters["pageSize"])
            assertEquals("keep", request.url.parameters["test"])
            assertEquals("legacy fixture", request.headers["x-goog-api-key"])
            respond("""{"models":[{"name":"models/gemini-fixture","supportedGenerationMethods":["generateContent"]}]}""")
        }
        HttpClient(engine).use { client ->
            val models = AiModelCatalog(client).models(gemini.copy(modelsDevId = null), "settings-fixture", "${gemini.endpoint}?key=legacy%20fixture&test=keep")
            assertEquals(listOf("gemini-fixture"), models.getOrThrow().map { it.id })
        }
    }

    @Test
    fun officialProviderDoesNotSendKeysToUntrustedEndpoints() = runBlocking {
        val engine = MockEngine { error("No request should leave the client") }
        HttpClient(engine).use { client ->
            val catalog = AiModelCatalog(client)
            for (endpoint in listOf(
                "http://generativelanguage.googleapis.com/v1beta/models/sample:generateContent",
                "https://generativelanguage.googleapis.com:8443/v1beta/models/sample:generateContent",
                "https://custom.example.test/v1beta/models/sample:generateContent",
                "https://user@generativelanguage.googleapis.com/v1beta/models/sample:generateContent",
            )) {
                assertIs<IllegalArgumentException>(translate(client, endpoint).exceptionOrNull())
                assertIs<IllegalArgumentException>(catalog.models(gemini.copy(modelsDevId = null), "settings-fixture", endpoint).exceptionOrNull())
            }
        }
    }

    @Test
    fun compatibleProviderStillSendsTheConfiguredHeader() = runBlocking {
        val engine = MockEngine { request ->
            assertEquals("custom.example.test", request.url.host)
            assertEquals("settings-fixture", request.headers["x-goog-api-key"])
            respond("""{"candidates":[{"content":{"parts":[{"text":"{\"lines\":[\"Hola\"]}"}]}}]}""")
        }
        HttpClient(engine).use { client ->
            val result = translate(client, "https://custom.example.test/v1beta/models/sample:generateContent", "Gemini-compatible")
            assertEquals(listOf("Hola"), result.getOrThrow().translatedLines)
        }
    }

    private suspend fun translate(client: HttpClient, endpoint: String, provider: String = "Gemini") =
        LyricsTranslationClient(client).translateLyricsLines(listOf("Hello"), provider, "es", "Literal", "settings-fixture", endpoint, "")
}
