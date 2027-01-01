// 核を動かす所(#78)。QuickJS で、前置き(apps/shared/shell/jsc-prelude.js。Mac と同じ)と、核を1つにまとめたスクリプト
// (tools/apps/bundle.mjs が apps/shared/shell/host.js から作る)を読み、globalThis.yomirin の関数を呼ぶ。Mac の JSCoreHost にあたる。
// 2027-01-02 に見えない WebView・JavaScriptSandbox と測り比べて決めた(docs/design.md §2)。
//
// JS を動かすのは [dispatcher] の1本のスレッドだけ。やりとりは JSON の文字列だけ。JS から殻を呼ぶ関数は、その場では番号を
// 受け取るだけで、答えは次の番に __reply で返す(JS の中から JS を呼び直さない)。

package yomirin.shell

import com.dokar.quickjs.QuickJs
import com.dokar.quickjs.binding.function
import java.io.Closeable
import java.security.MessageDigest
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener

class CoreHost(
  private val dispatcher: CoroutineDispatcher,
  /** 核の困りごと(文言だけ。本文や記録は渡さない)。 */
  private val log: (String) -> Unit = {},
  /** 核から殻への頼み。返せるのは JSON にできるものだけ。 */
  private val handler: suspend (method: String, args: JSONArray) -> Any?,
) : Closeable {
  class JsError(message: String) : Exception("核: $message")

  private val scope = CoroutineScope(SupervisorJob() + dispatcher)
  private val timers = HashMap<Int, Job>()
  private val waiting = HashMap<Int, CompletableDeferred<String>>()
  private val booted = CompletableDeferred<Unit>()
  private var next = 1
  @Volatile private var closed = false
  private lateinit var js: QuickJs

  /** 鼓動の見回りの間隔(核が決める)。 */
  var tickMs = 20_000L
    private set

  /** 前置きと核を読み、boot()(表を作り、残っていたセッションを閉じる)を待つ。env は殻の素性(JS の __yomirin)。 */
  suspend fun start(prelude: String, bundle: String, env: JSONObject) = withContext(dispatcher) {
    js = QuickJs.create(Dispatchers.Unconfined) // 非同期の関数は渡さないので、このスレッドの外では何も動かない
    install()
    js.evaluate<Any?>("globalThis.__yomirin = $env; undefined", "env.js")
    js.evaluate<Any?>(GLUE, "quickjs-host.js")
    js.evaluate<Any?>("$prelude\n;undefined", "jsc-prelude.js")
    js.evaluate<Any?>("$bundle\n;undefined", "core-bundle.js")
    val info = call("boot", JSONArray()) as? JSONObject
    info?.optLong("tickMs")?.takeIf { it > 0 }?.let { tickMs = it }
    booted.complete(Unit)
    Unit
  }

  /** yomirin[fn](...args) を呼び、返る Promise の値(JSON から戻したもの。null は null)を返す。 */
  suspend fun invoke(fn: String, vararg args: Any?): Any? {
    booted.await()
    return withContext(dispatcher) { call(fn, JSONArray(args.map { it ?: JSONObject.NULL })) }
  }

  private suspend fun call(fn: String, args: JSONArray): Any? {
    if (closed) throw JsError("閉じた")
    val id = next++
    val reply = CompletableDeferred<String>()
    waiting[id] = reply
    try {
      evaluate("__start($id, ${JSONObject.quote(fn)}, ${JSONObject.quote(args.toString())})")
      return JSONTokener(reply.await()).nextValue().takeIf { it != JSONObject.NULL }
    } finally {
      waiting.remove(id)
    }
  }

  private suspend fun evaluate(code: String) {
    try {
      js.evaluate<Any?>("$code; undefined")
    } catch (e: CancellationException) {
      throw e
    } catch (e: Exception) {
      log("核の中のエラー: ${e.message?.take(300)}")
    }
  }

  // MARK: 素の QuickJS に置く小さな関数。GLUE がこの上に __host を作り、前置きがその上に setTimeout・crypto・__native を作る

  private fun install() {
    js.function("__setTimer") { a ->
      val id = (a[0] as Number).toInt()
      val ms = (a[1] as Number).toLong()
      timers[id] = scope.launch {
        delay(ms)
        timers.remove(id)
        evaluate("__fireTimer($id)")
      }
      null
    }
    js.function("__clearTimer") { a -> timers.remove((a[0] as Number).toInt())?.cancel().let { null } }
    js.function("__uuid") { UUID.randomUUID().toString() }
    js.function("__sha256") { a ->
      val bytes = (a[0] as String).let { s -> if (s.isEmpty()) ByteArray(0) else s.split(',').map { it.toInt().toByte() }.toByteArray() }
      MessageDigest.getInstance("SHA-256").digest(bytes).joinToString(",") { (it.toInt() and 0xff).toString() }
    }
    js.function("__ask") { a ->
      val id = (a[0] as Number).toInt()
      val method = a[1] as String
      val args = a[2] as String
      scope.launch { answer(id, method, args) }
      null
    }
    js.function("__done") { a ->
      val reply = waiting.remove((a[0] as Number).toInt())
      val error = a[1] as String?
      if (error != null) reply?.completeExceptionally(JsError(error)) else reply?.complete(a[2] as String? ?: "null")
      null
    }
  }

  private suspend fun answer(id: Int, method: String, args: String) {
    val code = try {
      "__reply($id, ${JSONObject.quote(json(handler(method, JSONArray(args))))}, null)"
    } catch (e: CancellationException) {
      throw e
    } catch (e: Exception) {
      "__reply($id, null, ${JSONObject.quote(e.message ?: e.javaClass.simpleName)})"
    }
    evaluate(code)
  }

  /** 待っている呼び出しは、答えが来ないので失敗にする。JS を動かすスレッドから呼ぶ。 */
  override fun close() {
    closed = true
    booted.completeExceptionally(JsError("閉じた")) // 起動を待っていたもの。起動できていれば何も変わらない
    scope.cancel()
    waiting.values.toList().forEach { it.completeExceptionally(JsError("閉じた")) }
    if (::js.isInitialized) js.close()
  }

  companion object {
    /** JSON の文字列にする。無限大・NaN は null。 */
    fun json(v: Any?): String = when (v) {
      null, Unit, JSONObject.NULL -> "null"
      is String -> JSONObject.quote(v)
      is Double -> if (v.isFinite()) v.toString() else "null"
      is Boolean, is Number, is JSONObject, is JSONArray -> v.toString()
      else -> throw IllegalArgumentException("核へ返せない値: ${v.javaClass.simpleName}")
    }

    private val GLUE = checkNotNull(CoreHost::class.java.getResource("/quickjs-host.js")).readText()
  }
}
