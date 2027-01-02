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
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.android.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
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
import yomirin.shell.FrontRelay
import yomirin.shell.GrayFrame
import yomirin.shell.PageFlow
import yomirin.shell.PageTracker
import yomirin.shell.ReadPage
import yomirin.shell.ReadingApp
import yomirin.shell.ReadingApps
import yomirin.shell.ServerFetch
import yomirin.shell.ShareProbe
import yomirin.shell.SessionDriver
import yomirin.shell.SharedSql
import yomirin.shell.TextRect
import yomirin.shell.TouchClock
import yomirin.shell.UsageFeed

class Shell(private val context: Context) {
  /** 画面と通知に見せるもの。 */
  data class State(
    val failed: Failure? = null, // 起動できない・記録を読めない。やり直すまで続く
    val watching: Boolean = false,
    val measuring: String? = null, // 計測中の書名
    val front: String? = null, // 前にある読書アプリの名前
    val title: String? = null, // そこで読む本(選んでいなければ null)
    val canSee: Boolean = true,
    val trouble: Boolean = false, // 直前の周で、記録への書き込みなどに失敗した(次の周でやり直す)
    val canTouch: Boolean = true, // 触れたことを見られるか(重ねて表示の許可)
  ) {
    override fun toString() = "State(watching=$watching, measuring=${measuring != null}, front=${front != null})"
  }

  /** BROKEN は、記録のファイルが壊れている(起動のときに開けない・動いている間に一部が読めない)。 */
  enum class Failure { BROKEN, OTHER }

  private val dispatcher = Handler(HandlerThread("yomirin-core").apply { start() }.looper).asCoroutineDispatcher("yomirin-core")
  private val main = Handler(Looper.getMainLooper())
  val scope = CoroutineScope(
    SupervisorJob() + dispatcher + CoroutineExceptionHandler { _, e -> Log.e(TAG, "見張りの中のエラー: ${e.javaClass.simpleName}") },
  )

  val device = Device(context)
  val apps = ReadingApps(ReadingApps.REAL + TEST_TARGETS)
  private val clock = TouchClock(SystemClock::elapsedRealtime)
  private val touch = TouchWatch(context) { scope.launch { clock.touched() } }
  private lateinit var feed: UsageFeed
  private lateinit var relay: FrontRelay
  private val screen = MutableStateFlow(true)
  private val file = context.getDatabasePath("yomirin.sqlite")
  private lateinit var db: SqliteDb
  private lateinit var sql: SharedSql
  private lateinit var books: BookChoice
  private lateinit var driver: SessionDriver
  private lateinit var core: CoreHost
  private val booting = Mutex()
  @Volatile private var ready = CompletableDeferred<Unit>()
  @Volatile private var broken = false // 記録のファイルが壊れていると分かった
  @Volatile private var wanted = false // 見張りを入れてあるか
  @Volatile private var frontKnown = false // 前のアプリを、いちばん新しい周で読めたか
  @Volatile private var frontReadAt = 0L // 前のアプリを、最後に読めた時刻
  private val placing = Any()
  private var watchdog: Job? = null
  private var heartbeat: Job? = null
  @Volatile private var watch: Job? = null
  private val troubles = HashSet<String>() // いま失敗している繰り返し
  private var lastPoll = 0L
  private val polling = Mutex()
  private var asking = 0
  private var overlaySite: String? = null

  /** 起動の途中(核を作ってから、動かす前)にすること(テスト用)。 */
  internal var duringBootForTest: (suspend () -> Unit)? = null

  /** サーバの代わり(テスト用)。 */
  @Volatile internal var fetchForTest: (suspend (JSONObject) -> JSONObject)? = null
  private var overlayWindow = 0

  private val _state = MutableStateFlow(State())
  val state: StateFlow<State> = _state

  val env: JSONObject = JSONObject()
    .put("version", BuildConfig.VERSION_NAME)
    .put("store", !BuildConfig.DEBUG) // 出す版では、開発用の機能を隠す
    .put("app", "android") // 画面の案内の言葉(for-app.js)
    .put("userAgent", "Yomirin/${BuildConfig.VERSION_NAME} Android/${Build.VERSION.RELEASE}")

  /** 本の上の絵(メインスレッドから使う)。 */
  internal val overlay = OverlayWindow(context, env) { method, args, session -> overlayAsks(method, args, session) }

  private val _sharing = MutableStateFlow(false)
  val sharing: StateFlow<Boolean> = _sharing

  /**
   * 読書アプリの画面を撮る所。**見つけたことのうち、核に渡すのはめくりだけ。** 撮ったのが始めた本のページかを、まだ確かめられない
   * (文字認識が決まってから・#79)ので、ページと本文の枠は、核にも本の上の絵にも渡さない。許しをもらう画面(ShareActivity)も、まだ
   * どこからも開かない。
   */
  internal val capture = ScreenCapture(
    context, onEvents = ::found, onSharing = { _sharing.value = it },
    onChecked = { checked.tryEmit(it) },
  )

  /** 共有のしかたが分かった。APP でなければ撮らない(WatchService が本人に知らせる)。 */
  val checked = MutableSharedFlow<ShareProbe.Kind>(extraBufferCapacity = 1)

  /** 前のアプリを読まない(テスト用。離れたと分かるのが遅れる間を作る)。 */
  @Volatile internal var lateForTest = false

  /** 撮った画面から見つけたこと(テスト用)。 */
  @Volatile internal var onFoundForTest: ((List<PageTracker.Event>) -> Unit)? = null

  private fun found(session: String, events: List<PageTracker.Event>) {
    debug("画面: ${events.joinToString { it.javaClass.simpleName }}")
    onFoundForTest?.invoke(events)
    scope.launch { flow.take(session, events, cut = null) } // 確かめる手段がまだ無いので、切り抜きも作らない
  }

  /**
   * 見つけたページを、始めた本のものだと確かめてから渡す所。**確かめる手段がまだ無いので、答えはいつも「分からない」**(#79)。だから
   * 届くのは、記録に入れるめくりだけ。枠・ページ・字は、ここへは来ない(確かめられるようになったら、本の上の絵へつなぐ)。
   */
  private val flow = PageFlow<GrayFrame>(
    scope, verify = { PageFlow.Seen.UNSURE }, read = { _, _ -> null },
    object : PageFlow.Out {
      override suspend fun turned(session: String, sure: Boolean) {
        this@Shell.turned(session)
      }
      override fun text(session: String, rect: TextRect) = Unit
      override fun page(session: String, page: ReadPage) = Unit
      override fun gone(session: String) = Unit
      override fun again() = Unit
    },
  )

  private suspend fun turned(session: String) = try {
    debug("めくり: ${if (driver.turned(session)) "記録した" else "数えない"}")
  } catch (e: CoreHost.JsError) { // 書けなかっためくりは伝え直さない(その1回が抜けるだけ。Mac と同じ)
    Log.e(TAG, "めくりのエラー: ${e.javaClass.simpleName}")
  }

  init {
    scope.launch { booting.withLock { boot() } }
  }

  private suspend fun boot() {
    broken = false
    var opened: SqliteDb? = null
    var shared: SharedSql? = null
    var host: CoreHost? = null
    try {
      val t = SystemClock.elapsedRealtime()
      db = SqliteDb(file, ::foundBroken).also { opened = it }
      sql = SharedSql(db).also { shared = it }
      books = BookChoice(sql, apps)
      core = CoreHost(dispatcher, { Log.w(TAG, it) }, ::coreAsks).also { host = it }
      driver = SessionDriver(apps, books, clock, { feed.front }, device::canOverlay) { fn, args -> core.invoke(fn, *args) }
      feed = UsageFeed(apps, device::events, device::state) // 核が替わったら、前のアプリも知らせ直す
      relay = FrontRelay(feed) { signal ->
        debug("前: $signal")
        driver.frontChanged(signal)
      }
      driver.onPrompt = { book -> prompt(book) }
      driver.onMeasuring = { on ->
        beat(on)
        driver.session.takeIf { on }.let { if (it != null) flow.start(it) else flow.stop() }
        capture.measuring(if (on) driver.session else null)
        publish()
      }
      duringBootForTest?.invoke()
      core.start(asset("web/apps/shared/shell/jsc-prelude.js"), asset("web/core-bundle.js"), env)
      debug("核が動いた(${SystemClock.elapsedRealtime() - t} ms)")
      _state.value = State(failed = if (broken) Failure.BROKEN else null)
      ready.complete(Unit)
      main.post { if (wanted) startWatching() } // やり直して起動できたら、入れてあった見張りも戻す
    } catch (e: Exception) {
      Log.e(TAG, "起動できない", e)
      runCatching { host?.close() }
      runCatching { shared?.close() } // 待っていた画面には失敗を返す
      runCatching { opened?.close() }
      _state.value = State(failed = if (broken) Failure.BROKEN else Failure.OTHER)
      ready.completeExceptionally(e)
    }
  }

  /** 記録のファイルが壊れていると分かった。見張りを切っていても、やり直す画面がすぐ出るように、ここで状態に入れる。 */
  private fun foundBroken() {
    broken = true
    _state.value = _state.value.copy(failed = Failure.BROKEN)
  }

  /** 動いている核と記録を閉じる(記録の一部が読めないと分かったあと、やり直すとき)。計測中だったものは、次の起動で閉じる。 */
  private suspend fun shut() {
    watch?.cancel()
    watchdog?.cancel()
    beat(false)
    capture.measuring(null)
    polling.withLock { // 読んでいる途中なら、終わるのを待つ
      core.close()
      sql.close() // 待っていた画面には失敗を返し、途中のまとめ書きは戻す
      db.close()
    }
    prompt(null)
    overlaySite = null
    main.post {
      touch.show(false)
      overlay.close() // 終わりの合図はもう来ない。本の上に残さない
    }
  }

  /** 起動に失敗していた・記録を読めなかったなら、もう一度試す。動いていれば何もしない。 */
  suspend fun retry() = again {}

  /** 本人が選んだとき: 壊れた記録を別の名前で残し、空の記録で始める。 */
  suspend fun startOver() = again {
    if (_state.value.failed == Failure.BROKEN) SqliteDb.setAside(file, "${System.currentTimeMillis()}")
  }

  // 頼んだ画面が閉じても、起動は途中でやめない
  @OptIn(ExperimentalCoroutinesApi::class) // getCompletionExceptionOrNull
  private suspend fun again(before: () -> Unit) = scope.async {
    booting.withLock {
      if (_state.value.failed == null) return@withLock
      if (ready.isCompleted && ready.getCompletionExceptionOrNull() == null) shut()
      before()
      ready = CompletableDeferred()
      boot()
    }
  }.await()

  private fun asset(path: String) = context.assets.open(path).use { it.readBytes().decodeToString() }

  /** 核が動いてから、専用のスレッドで動かす。 */
  suspend fun <T> run(body: suspend (SessionDriver) -> T): T {
    ready.await()
    return withContext(dispatcher) { body(driver) }
  }

  // MARK: 見張り(WatchService が動いている間だけ)

  /** 何度呼んでもよい。止まっていたら、また見張り始める。 */
  @OptIn(ExperimentalCoroutinesApi::class) // getCompletionExceptionOrNull
  fun startWatching() {
    wanted = true
    if (watch?.isActive == true) return
    watch = scope.launch {
      // 前に起動できなかったなら、もう一度試す。動いていて一部が読めないだけなら、本人が選ぶまで起動し直さない
      if (ready.isCompleted && ready.getCompletionExceptionOrNull() != null) retry()
      ready.await()
      lastPoll = SystemClock.elapsedRealtime()
      while (isActive) {
        attempt("見張り") { poll() }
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

  /** 見張りをやめる。計測中なら終える(離れたかどうかが、もう分からない)。終えられなくても、本の上の窓は残さない。 */
  fun stopWatching() {
    wanted = false
    watch?.cancel()
    watch = null
    frontKnown = false // 入れ直したときは、読んでから出す
    hideWindows()
    capture.measuring(null) // 許しをもらったまま、まだ始まっていない共有も手放す
    scope.launch {
      ready.await()
      if (driver.live != null) end()
      prompt(null)
      publish()
    }
  }

  fun screenChanged() {
    screen.value = device.screenOn
  }

  /** 前のアプリの出来事を読み、核へ渡す。通知の「はい」「読む」の前にも呼ぶ。 */
  suspend fun poll() = polling.withLock { // 重なると、知らせの順番が入れ替わる
    if (lateForTest) return@withLock
    val now = SystemClock.elapsedRealtime()
    try {
      relay.read(System.currentTimeMillis(), now)
    } catch (e: Exception) {
      frontKnown = false
      hideWindows()
      throw e
    }
    frontKnown = true
    frontReadAt = now
    placeWindows() // 核へ渡せなくても(記録に書けないなど)、ほかのアプリの上に窓を残さない
    if (now - lastPoll > SLEPT_MS) driver.woke()
    lastPoll = now
    relay.deliver()
    publish()
  }

  /**
   * 本の上の窓(絵・触れたことを見る 1px)を、いまの前のアプリに合わせる。見張っていない間と、前のアプリを読めない間は、出さない。
   * 見張りを切るのは別のスレッドからなので、見るのと頼むのを1つずつにする(切る前に見た「前にある」が、隠す頼みのあとに届かないように)。
   */
  private fun placeWindows() = synchronized(placing) {
    val known = wanted && frontKnown
    val reading = known && driver.reading
    val site = (feed.front as? Front.Reading)?.app?.site
    capture.reading(reading, frontReadAt)
    scope.launch { flow.reading(reading) }
    val overBook = known && site != null && site == overlaySite // 終わりのお祝いの間も見せるので、計測中かは見ない
    main.post {
      touch.show(reading)
      overlay.follow(overBook)
    }
  }

  private fun hideWindows() = synchronized(placing) {
    capture.reading(false, frontReadAt)
    scope.launch { flow.reading(false) }
    main.post {
      touch.show(false)
      overlay.follow(false)
    }
  }

  /** 繰り返しの1回分。失敗しても(記録に書けなかったなど)繰り返しは止めず、次の周でやり直す。失敗している間は、通知にそう出す。 */
  private suspend fun attempt(what: String, body: suspend () -> Unit) {
    val changed = try {
      body()
      troubles.remove(what)
    } catch (e: CancellationException) {
      throw e
    } catch (e: Exception) {
      Log.e(TAG, "$what の中のエラー: ${e.javaClass.simpleName}")
      troubles.add(what)
    }
    if (changed) _state.value = _state.value.copy(trouble = troubles.isNotEmpty())
  }

  private fun publish() {
    placeWindows() // 下は記録を読むので、失敗することがある。先に
    val app = (feed.front as? Front.Reading)?.app
    val next = State(
      failed = if (broken) Failure.BROKEN else null,
      watching = watch?.isActive == true,
      measuring = driver.live?.takeIf { driver.measuring }?.title,
      front = app?.name,
      title = app?.let { books.current(it)?.title },
      trouble = troubles.isNotEmpty(),
      canSee = device.canSeeUsage(),
      canTouch = device.canOverlay(),
    )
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

  /** 触れたことを見る 1px の窓があるか(テスト用。メインスレッドから)。 */
  internal val seesTouch: Boolean get() = touch.isOn

  /** 動いている間に、記録のファイルが壊れていると分かったことにする(テスト用)。 */
  internal suspend fun breakForTest() = run { foundBroken() }

  // MARK: 画面から

  /** 「終える」。果たせなかったら、本人に見せる言葉を返す。 */
  suspend fun end(): String? = try {
    run { it.end() }
    null
  } catch (e: CancellationException) {
    throw e
  } catch (e: Exception) {
    Log.e(TAG, "終えるときのエラー: ${e.javaClass.simpleName}")
    when {
      _state.value.failed != null -> "よみりんを起動できませんでした"
      run { it.live } == null -> "計測は終えました。記録はまだ保存できていません。あとでもう一度保存します"
      else -> "終えられませんでした。もう一度押してください"
    }
  }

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
  suspend fun pageAsks(method: String, args: JSONArray): Any? = if (method == "ui.send" && args.optJSONObject(0)?.optString("type") == "wipe_all") wipe(args) else run {
    when (method) {
      "sql" -> sql.page(args.getString(0), args.optJSONArray(1) ?: JSONArray(), all(args))
      "ui.send" -> core.invoke("fromPage", args.opt(0)).also { publish() }
      else -> throw IllegalArgumentException("その頼みは受けない: $method")
    }
  }

  /**
   * 「データを全部消す」。壊れて別の名前で残した記録も消す。核は、要約を送っている途中なら送り終わるのを待ってから
   * 表を消し、そのあともサーバの返事を 10 秒まで待つので、残した記録を先に消す(待つ間にアプリが殺されても残らない)。頼んだ画面が閉じても、途中でやめない。
   */
  private suspend fun wipe(args: JSONArray): Any? = scope.async {
    run {
      val aside = runCatching { SqliteDb.dropAside(file) }
      try {
        core.invoke("fromPage", args.opt(0)).also { aside.getOrThrow() } // 消せないものがあっても、いまの記録は消してから知らせる
      } finally {
        publish()
      }
    }
  }.await()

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
    "sql" -> sql.core(args.getString(0), args.optJSONArray(1) ?: JSONArray(), all(args))
    "fetch" -> args.getJSONObject(0).let { fetchForTest?.invoke(it) ?: ServerFetch.perform(it, "Yomirin/${BuildConfig.VERSION_NAME}") }
    "idleSeconds" -> clock.seconds()
    // 読書アプリが落ちても、Android は窓が無くなったとは教えない。前にないことは前のアプリの知らせで分かる
    "windowAlive" -> true
    "watchdog" -> setWatchdog(args.optBoolean(0))
    "indicator" -> {
      // 終わりの合図(rs_stop)はこのあとに来るが、記録に書けないと来ないことがある。ここで片付けに入り、触れる所を手放す
      if (!args.optBoolean(0)) main.post { overlay.stop() }
      driver.indicator(args.optBoolean(0))
    }
    "overlay.attach" -> {
      driver.attach(args.getInt(0), args.getString(1))
      overlaySite = driver.live?.site
      overlayWindow = args.getInt(0)
      val session = args.getString(1)
      main.post { overlay.attach(session) }
      null
    }
    "overlay.send" -> {
      if (args.getInt(0) == overlayWindow) args.optJSONObject(1)?.takeIf(driver::forOverlay)?.let { msg -> main.post { overlay.send(msg) } }
      null
    }
    else -> throw IllegalArgumentException("その頼みは受けない: $method")
  }

  private fun all(args: JSONArray) = args.optString(2, "all") == "all"

  /** 鼓動は1回で 20 秒ぶん。時計は計測ごとに、始めたときから数える(見張りを入れたときからだと、始めて数秒で1回入る)。 */
  private fun beat(on: Boolean) {
    heartbeat?.cancel()
    troubles.remove("鼓動")
    heartbeat = if (!on) null else scope.launch {
      while (isActive) {
        delay(core.tickMs)
        if (watch?.isActive == true) attempt("鼓動") { driver.tick() } // 見張っていなければ、前のアプリが分からない
      }
    }
  }

  private fun setWatchdog(on: Boolean) {
    watchdog?.cancel()
    troubles.remove("見回り")
    watchdog = if (!on) null else scope.launch {
      while (isActive) {
        delay(WATCHDOG_MS)
        attempt("見回り") { core.invoke("onWatchdog") }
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
