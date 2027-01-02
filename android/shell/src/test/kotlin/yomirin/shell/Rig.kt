package yomirin.shell

import java.io.Closeable
import java.io.File
import java.sql.DriverManager
import java.util.concurrent.Executors
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject

/** JVM の SQLite(メモリの中)。Android の SQLite の口(app の SqliteDb)と同じ約束。 */
class JdbcSql : Sql, Closeable {
  private val db = DriverManager.getConnection("jdbc:sqlite::memory:")

  /** true を返した文は失敗させる(読むのを失敗させるとき。書くほうは SQL のトリガーでもできる)。 */
  var refuses: (statement: String, params: JSONArray) -> Boolean = { _, _ -> false }

  override var inTransaction = false
    private set

  override fun execute(statement: String, params: JSONArray, all: Boolean): Any {
    if (refuses(statement, params)) error("読めない")
    return run(statement, params, all).also {
      when (statement.trim().uppercase()) {
        "BEGIN", "BEGIN IMMEDIATE" -> inTransaction = true
        "COMMIT", "ROLLBACK" -> inTransaction = false
      }
    }
  }

  private fun run(statement: String, params: JSONArray, all: Boolean): Any = db.prepareStatement(statement).use { st ->
    for (i in 0 until params.length()) when (val v = SqlValue.of(params.get(i))) {
      SqlValue.Null -> st.setObject(i + 1, null)
      is SqlValue.Whole -> st.setLong(i + 1, v.value)
      is SqlValue.Real -> st.setDouble(i + 1, v.value)
      is SqlValue.Text -> st.setString(i + 1, v.value)
    }
    val rows = JSONArray()
    if (st.execute()) st.resultSet.use { r ->
      while (r.next()) rows.put(JSONObject().apply { for (c in 1..r.metaData.columnCount) put(r.metaData.getColumnLabel(c), r.getObject(c) ?: JSONObject.NULL) })
    }
    if (all) rows else JSONObject().put("changes", maxOf(0, st.updateCount))
  }

  override fun close() = db.close()
}

/**
 * 本物の核(まとめたスクリプト)・本物の SQLite・作りものの端末(出来事と時計)をつないだもの。アプリ(app の Shell)と同じ順に呼ぶ。
 */
class Rig(val sql: JdbcSql = JdbcSql()) : Closeable {
  val kindle = ReadingApp("kindle", setOf("test.kindle"))
  val play = ReadingApp("play_books", setOf("test.play"))
  val apps = ReadingApps(listOf(kindle, play))
  val shared = SharedSql(sql)
  val books = BookChoice(shared, apps)
  val asked = ArrayList<String>()
  val logs = ArrayList<String>()
  val prompts = ArrayList<Book?>()
  val marks = ArrayList<Boolean>()

  /** 本の上の絵まで届いた合図。 */
  val toOverlay = ArrayList<String>()

  var wall = 1_800_000_000_000L
  var up = 5_000_000L
  var screen = true
  var locked = false
  var readable = true
  var seesTouch = true
  var attachFails = false
  val events = ArrayList<RawEvent>()
  val feed = UsageFeed(apps, { a, b -> if (readable) events.filter { it.atMs in a..b } else null }, { UsageFeed.Device(screen, locked) })
  val clock = TouchClock { up }

  private val thread = Executors.newSingleThreadExecutor()
  val driver = SessionDriver(apps, books, clock, { feed.front }, { seesTouch }) { fn, args -> core.invoke(fn, *args) }
  val core: CoreHost = CoreHost(thread.asCoroutineDispatcher(), { logs += it }) { method, args ->
    asked += method
    when (method) {
      "sql" -> shared.core(args.getString(0), args.getJSONArray(1), args.getString(2) == "all")
      "idleSeconds" -> clock.seconds()
      "windowAlive" -> true
      "overlay.attach" -> if (attachFails) error("重ねる窓を出せない") else driver.attach(args.getInt(0), args.getString(1))
      "overlay.send" -> null.also { args.getJSONObject(1).let { if (driver.forOverlay(it)) toOverlay += it.getString("type") } }
      "indicator" -> driver.indicator(args.getBoolean(0))
      "fetch" -> error("テストではサーバを呼ばない")
      else -> null
    }
  }

  init {
    driver.onPrompt = { prompts += it }
    driver.onMeasuring = { marks += it }
    runBlocking { core.start(prelude, "$bundle\n$SKIP", JSONObject().put("version", "0.1.0").put("store", false).put("userAgent", "yomirin-android-test")) }
  }

  /** 時間を進める(核の時計も)。 */
  suspend fun pass(ms: Long) {
    wall += ms
    up += ms
    core.invoke("skip", ms)
  }

  fun event(kind: RawEvent.Kind, app: String = "", activity: String = "main") = run {
    events += RawEvent(wall, kind, app, activity)
    when (kind) {
      RawEvent.Kind.SCREEN_ON -> screen = true
      RawEvent.Kind.SCREEN_OFF -> screen = false
      RawEvent.Kind.LOCKED -> locked = true
      RawEvent.Kind.UNLOCKED -> locked = false
      else -> {}
    }
  }

  /** 前のアプリを替える(いまのものが退いてから)。 */
  suspend fun front(app: String, from: String? = null) {
    if (from != null) event(RawEvent.Kind.PAUSED, from)
    event(RawEvent.Kind.RESUMED, app)
    poll()
  }

  private val relay = FrontRelay(feed) { driver.frontChanged(it) }
  suspend fun poll() {
    relay.read(wall, up)
    relay.deliver()
  }

  /** [table] への書き込みを失敗させる / 直す。 */
  fun breakWrites(table: String) = run<Unit> { sql.execute("CREATE TRIGGER broken BEFORE INSERT ON $table BEGIN SELECT RAISE(ABORT, 'broken'); END", JSONArray(), all = false) }
  fun mendWrites() = run<Unit> { sql.execute("DROP TRIGGER broken", JSONArray(), all = false) }

  suspend fun onboard() = check(
    (page("complete_onboarding", "answers" to JSONArray(listOf(2, 1, 1, 0)), "telemetry" to false, "text" to false, "trivia" to false)).getBoolean("ok"),
  )

  suspend fun page(type: String, vararg extra: Pair<String, Any>): JSONObject =
    core.invoke("fromPage", JSONObject().put("type", type).apply { extra.forEach { (k, v) -> put(k, v) } }) as JSONObject

  suspend fun current(): JSONObject? = core.invoke("getCurrent") as JSONObject?

  fun rows(table: String): List<JSONObject> =
    (sql.execute("SELECT v FROM $table ORDER BY k") as JSONArray).let { a -> (0 until a.length()).map { JSONObject(a.getJSONObject(it).getString("v")) } }

  override fun close() {
    core.close()
    thread.shutdown()
    sql.close()
  }

  companion object {
    private val web = File(checkNotNull(System.getProperty("yomirin.web")))
    private const val SKIP =
      "{ let ms = 0; const real = Date.now.bind(Date); Date.now = () => real() + ms; yomirin.skip = (n) => { ms += n; }; }"
    val prelude = web.resolve("apps/shared/shell/jsc-prelude.js").readText()
    val bundle = web.resolve("core-bundle.js").readText()
    const val OTHER = "test.secret"
  }
}

fun rig(body: suspend Rig.() -> Unit) = Rig().use { r -> runBlocking { r.body() } }
