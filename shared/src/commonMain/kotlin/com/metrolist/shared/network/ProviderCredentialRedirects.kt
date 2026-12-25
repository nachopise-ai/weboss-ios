package com.metrolist.shared.network

import io.ktor.client.plugins.api.SendingRequest
import io.ktor.client.plugins.api.createClientPlugin
import io.ktor.http.Url
import io.ktor.util.AttributeKey

private val providerCredentialHeaders = listOf("x-goog-api-key", "x-api-key")
private val providerCredentialOrigin = AttributeKey<Url>("ProviderCredentialOrigin")

internal val ProviderCredentialRedirects = createClientPlugin("ProviderCredentialRedirects") {
    onRequest { request, _ ->
        if (providerCredentialHeaders.any { request.headers.contains(it) }) {
            request.attributes.put(providerCredentialOrigin, request.url.build())
        }
    }
    on(SendingRequest) { request, _ ->
        val origin = request.attributes.getOrNull(providerCredentialOrigin) ?: return@on
        val destination = request.url.build()
        if (destination.protocol != origin.protocol ||
            !destination.host.equals(origin.host, ignoreCase = true) ||
            destination.port != origin.port
        ) {
            providerCredentialHeaders.forEach(request.headers::remove)
        }
    }
}
