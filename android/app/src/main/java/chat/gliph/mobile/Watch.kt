//  A live connection to a team you are not looking at: web/src/watch.ts.
//
//  Every team tab keeps its own socket while the app is in front, so a DM, a
//  mention or a highlight in another team alerts as it happens, and its tab's
//  count is live. Each watcher is a second core: the same rules decide what
//  alerts and what counts as unread, and bodies are decrypted on this phone.
//
//  A watcher only listens. It writes nothing but its own team's cache; a
//  signing key it sets up goes to the Store, which keeps the device record.
//  Every callback runs on the main thread, one frame at a time, so a key one
//  team sets up reaches the other cores before another frame is handled.

package chat.gliph.mobile

import android.content.SharedPreferences
import android.os.Handler
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONArray
import uniffi.gliph_core.Core

class Watcher(
    val host: String,
    val token: String,
    private val http: OkHttpClient,
    private val prefs: SharedPreferences,
    private val main: Handler,
    private val onAlert: (Watcher, Effect.Alert) -> Unit,
    private val onUnread: (String, Long) -> Unit,
    /** The team ended the session (401): its tab needs signing in again. */
    private val onEnded: (String) -> Unit,
    private val onDevice: (Watcher, String) -> Unit,
) {
    private val core = Core()
    private val cacheKey = core.cacheKeyFor(host)
    private var socket: WebSocket? = null
    private var retry = 0
    private var stopped = false
    /** Started by a push wake: what was waiting IS the news, so alert on catch-up. */
    private var eager = false
    private val live = Runnable { if (!stopped) core.goLive() }
    var unread = 0L; private set

    fun start(device: String, group: List<String>, eager: Boolean) {
        this.eager = eager
        core.setKeyGroup(JSONArray(group).toString())
        core.restore(org.json.JSONObject().put("token", token).put("server", host).toString(),
            prefs.getString(cacheKey, "") ?: "", device)
        connect()
    }

    /** A signing key another connection set up: known here before this team
     *  sets up one of its own. Its effects are the other connection's to keep. */
    fun merge(blob: String) { if (!stopped) core.mergeDevice(blob) }

    /** A push woke the phone: catch up now, and announce what arrives. */
    fun wake() { if (!stopped) run(core.wake()) }

    fun stop() {
        stopped = true
        main.removeCallbacks(live)
        socket?.cancel(); socket = null
        core.close()
    }

    fun channelName(cid: String) =
        decode("snapshot", core.snapshot(), Snapshot(), Snapshot::of).channels.firstOrNull { it.id == cid }?.name ?: ""

    private fun connect() {
        if (stopped) return
        val url = Store.wsUrl(host, token) ?: return
        val req = runCatching { Request.Builder().url(url).build() }.getOrNull() ?: return
        var opened = false
        lateinit var ws: WebSocket
        ws = http.newWebSocket(req, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                main.post {
                    if (stopped || socket !== ws) return@post
                    opened = true; retry = 0
                    run(core.connected("Android", now()))
                    // Catch-up first, then live: what was waiting does not alert again.
                    main.removeCallbacks(live)
                    if (eager) { eager = false; core.goLive() } else main.postDelayed(live, 2500)
                }
            }
            override fun onMessage(webSocket: WebSocket, text: String) {
                main.post { if (!stopped && socket === ws) run(core.handleFrame(text, now())) }
            }
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                main.post { closed(ws, opened, response?.code ?: 0) }
            }
            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                main.post { closed(ws, opened, 0) }
            }
        })
        socket = ws
        // A dial that never answers is dead too (a network change): redial.
        main.postDelayed({ if (socket === ws && !opened) ws.cancel() }, 10_000)
    }

    private fun closed(ws: WebSocket, opened: Boolean, code: Int) {
        if (stopped || socket !== ws) return
        socket = null
        main.removeCallbacks(live)
        // Not live until the next connection's catch-up has landed.
        run(core.disconnected(now()))
        // The upgrade itself refused: the team ended this session.
        if (!opened && code == 401) { stop(); onEnded(host); return }
        retry = minOf(retry + 1, 6)
        main.postDelayed({ connect() }, 500L * (1 shl retry))
    }

    private fun run(json: String) {
        var changed = false
        for (e in Effect.list(json)) {
            when (e) {
                is Effect.Send -> socket?.send(e.json)
                is Effect.Persist ->
                    if (e.secret && e.key == "gliph.device") onDevice(this, e.value)
                    else if (!e.secret && e.key == cacheKey) prefs.edit().putString(e.key, e.value).apply()
                is Effect.Alert -> onAlert(this, e)
                Effect.Changed -> changed = true
                else -> {}
            }
        }
        if (changed && !stopped) {
            val n = decode("snapshot", core.snapshot(), Snapshot(), Snapshot::of).unreadTotal
            if (n != unread) { unread = n; onUnread(host, n) }
        }
    }
}
