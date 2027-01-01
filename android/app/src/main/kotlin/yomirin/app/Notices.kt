// 通知(#78)。Mac のメニューバーと「計測しますか?」の板にあたる。
//   見張りの通知  見張っている間ずっと出る(静か)。「読む」「終える」はここ
//   たずねる通知  読書アプリを前に出したとき。「はい」か「いいえ」。離れたら引っ込める

package yomirin.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import yomirin.shell.Book

internal object Notices {
  const val WATCH_ID = 1
  const val PROMPT_ID = 2
  private const val WATCH = "watch"
  private const val PROMPT = "prompt"

  fun channels(c: Context) {
    val m = c.getSystemService(NotificationManager::class.java)
    m.createNotificationChannel(NotificationChannel(WATCH, "見張り・計測中", NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) })
    m.createNotificationChannel(
      NotificationChannel(PROMPT, "計測しますか?", NotificationManager.IMPORTANCE_HIGH).apply {
        setSound(null, null) // 読み始めを邪魔しない
        enableVibration(false)
        setShowBadge(false)
      },
    )
  }

  fun watch(c: Context, s: Shell.State): Notification {
    val b = base(c, WATCH).setOngoing(true).setOnlyAlertOnce(true).setContentIntent(open(c))
    when {
      s.measuring != null -> b.setContentTitle("計測中").setContentText(if (s.trouble) "記録に書けていません。やり直しています" else "「${s.measuring}」").addAction(act(c, "終える", WatchService.END))
      s.failed != null -> b.setContentTitle(if (s.failed == Shell.Failure.BROKEN) "記録のファイルが壊れています" else "起動できませんでした").setContentText("ここを押すと、やり直せます")
      !s.canSee -> b.setContentTitle("前のアプリが分かりません").setContentText("「使用状況へのアクセス」の許可がありません")
      !s.canTouch -> b.setContentTitle("計測を始められません").setContentText("「他のアプリの上に重ねて表示」の許可がありません")
      s.front != null && s.title != null -> b.setContentTitle("「${s.title}」").setContentText(s.front).addAction(act(c, "読む", WatchService.READ))
      s.front != null -> b.setContentTitle("いま読む本を選ぶと、計測できます").setContentText(s.front)
      else -> b.setContentTitle("読書アプリを待っています")
    }
    return b.build()
  }

  fun prompt(c: Context, book: Book?, onboarded: Boolean) {
    val m = c.getSystemService(NotificationManager::class.java)
    if (book == null) return m.cancel(PROMPT_ID)
    val yes = if (onboarded) {
      act(c, "はい", WatchService.YES, book.key)
    } else {
      // 最初の設定(はじめに)がまだなら、先にそれを開く
      action(c, "はい", PendingIntent.getActivity(c, 2, PageActivity.intent(c, PageActivity.ONBOARDING), FLAGS))
    }
    m.notify(
      PROMPT_ID,
      base(c, PROMPT).setContentTitle("計測しますか?").setContentText("「${book.title}」").setAutoCancel(true).setOnlyAlertOnce(true)
        .setContentIntent(open(c)) // 違う本なら、ここから選び直す
        .addAction(yes).addAction(act(c, "いいえ", WatchService.NO)).build(),
    )
  }

  private fun base(c: Context, channel: String) =
    Notification.Builder(c, channel).setSmallIcon(R.drawable.ic_book).setColor(c.getColor(R.color.caramel))
      .setVisibility(Notification.VISIBILITY_PRIVATE) // 書名を鍵の画面に出さない

  private fun act(c: Context, label: String, name: String, key: String? = null): Notification.Action {
    val i = Intent(c, WatchService::class.java).setAction(name).putExtra(WatchService.KEY, key)
    return action(c, label, PendingIntent.getForegroundService(c, 0, i, FLAGS))
  }

  private fun action(c: Context, label: String, i: PendingIntent) = Notification.Action.Builder(null, label, i).build()

  private fun open(c: Context) = PendingIntent.getActivity(c, 1, Intent(c, MainActivity::class.java), FLAGS)

  private const val FLAGS = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
}
