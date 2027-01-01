// Android アプリの中心(#78)。前のアプリの見張り・核・記録・通知をつなぐ。Mac の AppModel にあたる。殻がするのは、出来事を
// 核へ渡すことと、核に頼まれたことを返すことだけ。決めるのは核。
//
// 核・SQLite・見張りは、専用の1本のスレッド(yomirin-core)で動かす。画面はメインスレッドから state を見る。

package yomirin.app

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.android.asCoroutineDispatcher
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import yomirin.shell.Book
import yomirin.shell.BookChoice
import yomirin.shell.CoreHost
import yomirin.shell.Front
import yomirin.shell.ReadingApp
import yomirin.shell.ReadingApps
import yomirin.shell.ServerFetch
import yomirin.shell.SessionDriver
import yomirin.shell.TouchClock
import yomirin.shell.UsageFeed

class Shell(private val context: Context) {
  /** 画面と通知に見せるもの。 */
  data class State(
    val failed: Boolean = false,
    val watching: Boolean = false,
    val measuring: String? = null, // 計測中の書名
    val front: String? = null, // 前にある読書アプリの名前
    val title: String? = null, // そこで読む本(選んでいなければ null)
    val canSee: Boolean = true,
  ) {
    override fun toString() = "State(watching=$watching, measuring=${measuring != null}, front=${front != null})"
  }

  private val dispatcher = Handler(HandlerThread("yomirin-core").apply { start() }.looper).asCoroutineDispatcher("yomirin-core")
  private val main = Handler(Looper.getMainLooper())
  val scope = CoroutineScope(
    SupervisorJob() + dispatcher + CoroutineExceptionHandler { _, e -> Log.e(TAG, "見張りの中のエラー: ${e.javaClass.simpleName}") },
  )

  val device = Device(context)
  val apps = ReadingApps(ReadingApps.REAL + TEST_TARGETS)
  private val clock = TouchClock(SystemClock::elapsedRealtime)
  private val touch = TouchWatch(context) { scope.launch { clock.touched() } }
  private val feed = UsageFeed(apps, device::events, device::state)
  private val screen = MutableStateFlow(true)
  private lateinit var db: SqliteDb
  private lateinit var books: BookChoice
  private lateinit var driver: SessionDriver
  private val core = CoreHost(dispatcher, { Log.w(TAG, it) }, ::coreAsks)
  private val ready = CompletableDeferred<Unit>()
  private var watchdog: Job? = null
  private var watch: Job? = null
  private var lastPoll = 0L
  private val polling = Mutex()
  private var asking = 0
  private var overlaySite: String? = null
  private var overlayWindow = 0

  private val _state = MutableStateFlow(State())
  val state: StateFlow<State> = _state

  val env: JSONObject = JSONObject()
    .put("version", BuildConfig.VERSION_NAME)
    .put("store", !BuildConfig.DEBUG) // 出す版では、開発用の機能を隠す
    .put("userAgent", "Yomirin/${BuildConfig.VERSION_NAME} Android/${Build.VERSION.RELEASE}")

  /** 本の上の絵(メインスレッドから使う)。 */
  internal val overlay = OverlayWindow(context, env) { method, args, session -> overlayAsks(method, args, session) }

  init {
    scope.launch {
      try {
        val t = SystemClock.elapsedRealtime()
        db = SqliteDb(context.getDatabasePath("yomirin.sqlite"))
        books = BookChoice(db, apps)
        driver = SessionDriver(apps, books, clock, { feed.front }) { fn, args -> core.invoke(fn, *args) }
        driver.onPrompt = { book -> prompt(book) }
        driver.onMeasuring = { publish() }
        core.start(asset("web/apps/shared/shell/jsc-prelude.js"), asset("web/core-bundle.js"), env)
        debug("核が動いた(${SystemClock.elapsedRealtime() - t} ms)")
        ready.complete(Unit)
      } catch (e: Exception) {
        Log.e(TAG, "起動できない", e)
        _state.value = State(failed = true)
        ready.completeExceptionally(e)
      }
    }
  }

  private fun asset(path: String) = context.assets.open(path).use { it.readBytes().decodeToString() }

  /** 核が動いてから、専用のスレッドで動かす。 */
  suspend fun <T> run(body: suspend (SessionDriver) -> T): T {
    ready.await()
    return withContext(dispatcher) { body(driver) }
  }

  // MARK: 見張り(WatchService が動いている間だけ)

  fun startWatching() {
    if (watch?.isActive == true) return
    watch = scope.launch {
      ready.await()
      lastPoll = SystemClock.elapsedRealtime()
      launch {
        while (isActive) {
          delay(core.tickMs)
          driver.tick()
        }
      }
      while (isActive) {
        poll()
        // 画面が消えたと分かったら、点くまで休む(電池)。分かる前に休むと、消えている間も前にあるままになる
        if (!device.screenOn && feed.front is Front.Unknown) {
          screen.value = false
          screen.first { it }
        } else {
          delay(POLL_MS)
        }
      }
    }
  }

  /** 見張りをやめる。計測中なら終える(離れたかどうかが、もう分からない)。 */
  fun stopWatching() {
    watch?.cancel()
    watch = null
    scope.launch {
      ready.await()
      if (driver.live != null) driver.end()
      prompt(null)
      publish()
    }
  }

  fun screenChanged() {
    screen.value = device.screenOn
  }

  /** 前のアプリの出来事を読み、核へ渡す。通知の「はい」「読む」の前にも呼ぶ。 */
  suspend fun poll() = polling.withLock { // 重なると、知らせの順番が入れ替わる
    val now = SystemClock.elapsedRealtime()
    if (now - lastPoll > SLEPT_MS) driver.woke()
    lastPoll = now
    for (signal in feed.poll(System.currentTimeMillis(), now)) {
      debug("前: $signal")
      driver.frontChanged(signal)
    }
    publish()
  }

  private fun publish() {
    val app = (feed.front as? Front.Reading)?.app
    val next = State(
      watching = watch?.isActive == true,
      measuring = driver.live?.takeIf { driver.measuring }?.title,
      front = app?.name,
      title = app?.let { books.current(it)?.title },
      canSee = device.canSeeUsage(),
    )
    val reading = driver.reading
    val overBook = app != null && app.site == overlaySite // 終わりのお祝いの間も見せるので、計測中かは見ない
    main.post {
      touch.show(reading)
      overlay.follow(overBook)
    }
    _state.value = next
  }

  private fun prompt(book: Book?) {
    val n = ++asking
    if (book == null) return Notices.prompt(context, null, onboarded = false)
    scope.launch {
      val onboarded = driver.onboarded()
      if (n == asking) Notices.prompt(context, book, onboarded) // 待つ間に離れていたら出さない
    }
  }

  /** 確かに見た最後の操作からの秒(テスト用)。 */
  internal suspend fun secondsSinceTouch(): Double? = run { clock.seconds() }

  // MARK: 画面から

  suspend fun chosen(app: ReadingApp): String? = run { books.current(app)?.title }

  suspend fun choose(app: ReadingApp, title: String) = run {
    it.chose(app, title)
    publish()
  }

  /** その読書アプリで、前に読んだ本の書名(選ぶときの候補)。 */
  suspend fun known(app: ReadingApp): List<String> = run {
    val reply = core.invoke("fromPage", JSONObject().put("type", "get_library")) as? JSONObject
    val list = reply?.optJSONArray("library") ?: JSONArray()
    (0 until list.length()).map(list::getJSONObject)
      .filter { it.optString("url").startsWith("${app.site}:") && !it.isNull("title") }
      .map { it.getString("title") }.distinct()
  }

  /** 画面(ダッシュボード・はじめに)の WebView から頼まれること。サーバへの通信と計測の口は受けない。 */
  suspend fun pageAsks(method: String, args: JSONArray): Any? = run {
    when (method) {
      "sql" -> sql(args)
      "ui.send" -> core.invoke("fromPage", args.opt(0)).also { publish() }
      else -> throw IllegalArgumentException("その頼みは受けない: $method")
    }
  }

  /** 本の上の絵から。核は、前のセッションの絵から遅れて届いたものを受けない。 */
  private suspend fun overlayAsks(method: String, args: JSONArray, session: String): Any? = run {
    when (method) {
      "ui.send" -> core.invoke("fromOverlay", args.opt(0), overlayWindow, session)
      "settings" -> core.invoke("overlaySettings")
      else -> throw IllegalArgumentException("その頼みは受けない: $method")
    }
  }

  // MARK: 核から頼まれること

  private suspend fun coreAsks(method: String, args: JSONArray): Any? = when (method) {
    "sql" -> sql(args)
    "fetch" -> ServerFetch.perform(args.getJSONObject(0))
    "idleSeconds" -> clock.seconds()
    // 読書アプリが落ちても、Android は窓が無くなったとは教えない。前にないことは前のアプリの知らせで分かる
    "windowAlive" -> true
    "watchdog" -> setWatchdog(args.optBoolean(0))
    "indicator" -> driver.indicator(args.optBoolean(0))
    "overlay.attach" -> {
      driver.attach(args.getInt(0))
      overlaySite = driver.live?.site
      overlayWindow = args.getInt(0)
      val session = args.getString(1)
      main.post { overlay.attach(session) }
      null
    }
    "overlay.send" -> {
      if (args.getInt(0) == overlayWindow) args.optJSONObject(1)?.let { msg -> main.post { overlay.send(msg) } }
      null
    }
    else -> throw IllegalArgumentException("その頼みは受けない: $method")
  }

  private fun sql(args: JSONArray): Any = db.execute(args.getString(0), args.optJSONArray(1) ?: JSONArray(), args.optString(2, "all") == "all")

  private fun setWatchdog(on: Boolean) {
    watchdog?.cancel()
    watchdog = if (!on) null else scope.launch {
      while (isActive) {
        delay(WATCHDOG_MS)
        core.invoke("onWatchdog")
      }
    }
  }

  companion object {
    private const val TAG = "yomirin"
    private const val POLL_MS = 1_000L
    private const val WATCHDOG_MS = 30_000L
    private const val SLEPT_MS = 30_000L

    /** 開発版だけの記録(呼んだものの名前だけ。書名と本文は書かない)。 */
    fun debug(message: String) {
      if (BuildConfig.DEBUG) Log.i(TAG, message)
    }
  }
}
