package yomirin.app

import android.app.Application
import android.content.Context

class YomirinApp : Application() {
  /** 核と記録は、プロセスに1つだけ(画面と見張りが同じものを使う)。 */
  val shell by lazy { Shell(this) }

  override fun onCreate() {
    super.onCreate()
    Notices.channels(this)
  }
}

internal val Context.shell: Shell get() = (applicationContext as YomirinApp).shell
