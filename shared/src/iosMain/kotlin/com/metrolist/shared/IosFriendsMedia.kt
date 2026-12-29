package com.metrolist.shared

import com.metrolist.shared.db.MusicDatabase
import com.metrolist.shared.db.entities.PlaylistEntity
import com.metrolist.shared.db.entities.PlaylistSongMap
import com.metrolist.shared.db.entities.toSongItem
import com.metrolist.shared.db.localPlaylists
import com.metrolist.shared.db.upsertHistorySong
import com.metrolist.shared.db.withDatabaseTransaction
import com.metrolist.shared.model.ArtistTiny
import com.metrolist.shared.model.SongItem
import com.metrolist.shared.playlist.PlaylistChanges
import com.metrolist.shared.playback.IosPlaybackController
import com.metrolist.shared.db.wrappedStatisticsSnapshot
import com.metrolist.shared.listentogether.ListenTogetherManager
import com.metrolist.shared.listentogether.ListenTogetherRoomRole
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.*
import kotlin.time.Clock

object IosFriendsMedia {
    internal var host: FriendsMediaHost? = null

    fun request(action: String, payload: String, completion: (String) -> Unit) {
        val active = host ?: return completion("")
        active.scope.launch(start = CoroutineStart.UNDISPATCHED) {
            val result = runCatching {
                withTimeout(25_000) {
                    active.perform(action, Json.parseToJsonElement(payload).jsonObject)
                }
            }.getOrNull()
            completion(if (active === host) result?.toString().orEmpty() else "")
        }
    }
}

internal class FriendsMediaHost(
    private val database: MusicDatabase,
    private val rooms: ListenTogetherManager,
    val scope: CoroutineScope,
    private val playback: IosPlaybackController,
) {
    suspend fun perform(action: String, data: JsonObject): JsonObject {
        fun field(key: String) = data.getValue(key).jsonPrimitive.content
        when (action) {
            "lists", "list" -> {
                val dao = database.dao()
                val lists = dao.allPlaylists().first().localPlaylists()
                if (action == "lists") return buildJsonObject {
                    putJsonArray("lists") {
                        lists.forEach { list ->
                            addJsonObject { put("id", list.id); put("name", list.name) }
                        }
                    }
                }
                val list = lists.first { it.id == field("id") }
                val tracks = dao.playlistSongs(list.id).first().mapNotNull { row ->
                    val song = row.takeIf { it.songs.isNotEmpty() }?.toSongItem() ?: return@mapNotNull null
                    if (song.isLocal || song.isUploaded || song.isUnavailable || song.title.isBlank() ||
                        !Regex("[a-zA-Z0-9_-]{11}").matches(song.id)) return@mapNotNull null
                    buildJsonObject {
                        put("id", song.id)
                        put("title", song.title.trim().take(160))
                        put("artist", song.artists.joinToString(", ") { it.name }.take(160))
                    }
                }
                require(tracks.size in 1..1000)
                return buildJsonObject {
                    put("sourceId", list.id)
                    put("name", list.name.trim().take(160))
                    put("tracks", JsonArray(tracks))
                }
            }
            "copy" -> {
                val tracks = Json.parseToJsonElement(field("tracks")).jsonArray
                require(tracks.size in 1..1000)
                val songs = tracks.map { track ->
                    fun value(key: String) = track.jsonObject.getValue(key).jsonPrimitive.content.take(160)
                    val id = value("id")
                    require(Regex("[a-zA-Z0-9_-]{11}").matches(id))
                    val artist = value("artist")
                    SongItem(
                        id = id, title = value("title"), thumbnail = null, album = null,
                        artists = if (artist.isBlank()) emptyList() else listOf(ArtistTiny(id = null, name = artist)),
                    )
                }
                val entity = PlaylistEntity(name = field("name").take(160), isLocal = true)
                database.withDatabaseTransaction {
                    val dao = database.dao()
                    dao.insert(entity)
                    songs.distinctBy { it.id }.forEach { dao.upsertHistorySong(it) }
                    songs.forEachIndexed { position, song ->
                        dao.insert(PlaylistSongMap(playlistId = entity.id, songId = song.id, position = position))
                    }
                }
                PlaylistChanges.notifyChanged(entity.id)
            }
            "presence" -> {
                val state = playback.state.value
                val song = state.currentSong
                return buildJsonObject {
                    if (state.isPlaying && song != null && !song.isLocal) {
                        put("title", song.title.take(200))
                        put("artist", song.artists.joinToString(", ") { it.name }.take(200))
                    }
                }
            }
            "play" -> {
                val id = field("id")
                require(Regex("[a-zA-Z0-9_-]{11}").matches(id))
                handleOpenUrl("https://music.youtube.com/watch?v=$id")
            }
            "join" -> {
                val code = field("roomCode")
                require(field("serverUrl") == rooms.serverUrl.value)
                check(rooms.roomState.value?.roomCode == code || rooms.joinRoom(code, overrideUsername = field("name")))
            }
            "room" -> {
                val room = rooms.roomState.value ?: run {
                    check(rooms.createRoom(overrideUsername = field("name")))
                    rooms.roomState.filterNotNull().first()
                }
                check(rooms.role.value == ListenTogetherRoomRole.HOST)
                return buildJsonObject {
                    put("roomCode", room.roomCode)
                    put("serverUrl", rooms.serverUrl.value)
                }
            }
            "wrapped" -> {
                val stats = database.wrappedStatisticsSnapshot(field("start").toLong(), Clock.System.now().toEpochMilliseconds())
                check(stats.songs.isNotEmpty())
                return buildJsonObject {
                    put("year", field("year").toInt())
                    put("minutes", stats.totals.playTimeMs / 60_000)
                    putJsonArray("artists") { stats.artists.take(5).forEach { add(it.name.take(160)) } }
                    putJsonArray("tracks") { stats.songs.take(5).forEach { add(it.title.take(160)) } }
                }
            }
            else -> error("Unknown action")
        }
        return buildJsonObject {}
    }
}
