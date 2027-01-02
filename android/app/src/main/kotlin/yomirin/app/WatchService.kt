// 読書アプリが前に来るのを見張る間と、計測の間、動き続けるための前面サービス(#78)。本人が画面で入れたときだけ動き、
// 動いている間はいつも通知が出る。通知のボタン(はい・いいえ・読む・終える)もここで受ける。

package yomirin.app

import android.app.Activity
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.media.projection.MediaProjectionManager
import android.os.IBinder
import android.util.Log
import android.widget.Toast
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.launch
import yomirin.shell.SessionDriver.Start
import yomirin.shell.ShareProbe

class WatchService : Service() {
  // 核が起動できなかったときに、ボタンを押しても落ちない(通知には「起動できませんでした」と出ている)
  private val ui = CoroutineScope(SupervisorJob() + Dispatchers.Main + CoroutineExceptionHandler { _, e -> Log.e("yomirin", "通知の頼みを果たせない: ${e.javaClass.simpleName}") })
  private val screen = object : BroadcastReceiver() {
    override fun onReceive(c: Context, i: Intent) = shell.screenChanged()
  }

  override fun onBind(intent: Intent?): IBinder? = null

  override fun onCreate() {
    super.onCreate()
    foreground(sharing = false)
    registerReceiver(screen, IntentFilter().apply { addAction(Intent.ACTION_SCREEN_ON); addAction(Intent.ACTION_SCREEN_OFF) })
    ui.launch { shell.sharing.collect { if (!it) foreground(sharing = false) } }
    ui.launch {
      shell.checked.filter { it != ShareProbe.Kind.APP }.collect {
        say(
          when (it) {
            ShareProbe.Kind.WHOLE -> "画面全体は撮りません。計測は続きます\n次は「1つのアプリ」を選んでください"
            ShareProbe.Kind.OTHER -> "共有したのが、読んでいる本のアプリではないので、撮りません\n計測は続きます。次は、本のアプリを選んでください"
            else -> "共有のしかたが分からないので、撮りません\n計測は続きます"
          },
        )
      }
    }
    ui.launch {
      shell.state.collect { getSystemService(NotificationManager::class.java).notify(Notices.WATCH_ID, Notices.watch(this@WatchService, it)) }
    }
  }

  override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
    shell.startWatching() // 「入」を送り直したときも、止まっていれば見張り始める
    val key = intent?.getStringExtra(KEY)
    when (intent?.action) {
      YES -> begin { it.answeredYes(key ?: "") }
      READ -> begin { it.read() }
      NO -> ui.launch { shell.run { it.answeredNo() } }
      END -> ui.launch { shell.end()?.let(::say) }
      SHARE -> intent.getParcelableExtra(DATA, Intent::class.java)?.let { ui.launch { shared(it) } }
    }
    return START_STICKY
  }

  /** 「画面の共有」の種類になれるのは、本人が許したあとだけ。その種類でないと、共有は始められない。 */
  private fun foreground(sharing: Boolean) = startForeground(
    Notices.WATCH_ID, Notices.watch(this, shell.state.value),
    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE or if (sharing) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION else 0,
  )

  /**
   * 本人が画面の共有を許した。始められなければ、共有なしのまま(計測はできる)。前の共有の片付けを待ってから種類を付ける。待たないと、
   * 前の共有が終わった知らせ(上の sharing)があとから届き、付けた種類を外してしまう。
   */
  private suspend fun shared(data: Intent) {
    shell.capture.replacing()
    try {
      foreground(sharing = true)
      getSystemService(MediaProjectionManager::class.java).getMediaProjection(Activity.RESULT_OK, data)!!.let(shell.capture::granted)
    } catch (e: RuntimeException) { // 許しを使い終えている・もう切れている
      Log.w("yomirin", "共有を始められない: ${e.javaClass.simpleName}")
      foreground(sharing = false)
      shell.capture.notReplaced()
      shell.checked.tryEmit(ShareProbe.Kind.UNKNOWN)
    }
  }

  /** 押したいま、読書アプリが前にあるかを確かめてから始める。 */
  private fun begin(start: suspend (yomirin.shell.SessionDriver) -> Start) {
    ui.launch {
      val result = try {
        shell.run { shell.poll(); start(it) }
      } catch (e: CancellationException) {
        throw e
      } catch (e: Exception) {
        Log.e("yomirin", "始めるときのエラー: ${e.javaClass.simpleName}")
        Start.FAILED
      }
      val message = when (result) {
        Start.STARTED, Start.BUSY -> return@launch
        Start.NEEDS_ONBOARDING -> "よみりんの「はじめに」を済ませると計測できます"
        Start.NO_BOOK -> "よみりんで、いま読む本を選ぶと計測できます"
        Start.NOT_IN_FRONT -> "読書アプリを前に出してから押してください"
        Start.NO_TOUCH -> "「他のアプリの上に重ねて表示」を許可すると計測できます"
        Start.FAILED -> "始められませんでした。もう一度押してください"
      }
      say(message)
    }
  }

  private fun say(message: String) = Toast.makeText(this, message, Toast.LENGTH_LONG).show()

  override fun onDestroy() {
    ui.cancel()
    unregisterReceiver(screen)
    shell.stopWatching()
    super.onDestroy()
  }

  companion object {
    const val YES = "yes"
    const val NO = "no"
    const val READ = "read"
    const val END = "end"
    const val KEY = "key"
    private const val SHARE = "share"
    private const val DATA = "data"

    fun share(c: Context, data: Intent) {
      c.startForegroundService(Intent(c, WatchService::class.java).setAction(SHARE).putExtra(DATA, data))
    }

    fun set(c: Context, on: Boolean) {
      val i = Intent(c, WatchService::class.java)
      if (on) c.startForegroundService(i) else c.stopService(i)
    }
  }
}
