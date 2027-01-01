// 端末にたずねること(#78): 前のアプリの出来事・画面と鍵・許可。ユーザー補助(アクセシビリティ)は使わない。

package yomirin.app

import android.Manifest
import android.app.AppOpsManager
import android.app.KeyguardManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.PowerManager
import android.os.Process
import android.provider.Settings
import yomirin.shell.RawEvent
import yomirin.shell.UsageFeed

class Device(private val context: Context) {
  private val usage = context.getSystemService(UsageStatsManager::class.java)
  private val ops = context.getSystemService(AppOpsManager::class.java)
  private val power = context.getSystemService(PowerManager::class.java)
  private val keyguard = context.getSystemService(KeyguardManager::class.java)

  val screenOn: Boolean get() = power.isInteractive

  fun state() = UsageFeed.Device(screenOn = screenOn, locked = keyguard.isKeyguardLocked)

  /** 「使用状況へのアクセス」の許可。切れていても queryEvents は空を返すだけなので、読むたびに見る。 */
  @Suppress("DEPRECATION") // 代わりの checkOpRawNoThrow は Android 14 には無い
  fun canSeeUsage(): Boolean =
    ops.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), context.packageName) == AppOpsManager.MODE_ALLOWED

  fun canOverlay(): Boolean = Settings.canDrawOverlays(context)

  fun canNotify(): Boolean = context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

  fun installed(packages: Set<String>): Boolean =
    packages.any { runCatching { context.packageManager.getPackageInfo(it, 0) }.isSuccess }

  /** 2つの時刻の間の出来事。許可が無い・読めないなら null。 */
  fun events(fromMs: Long, toMs: Long): List<RawEvent>? {
    if (!canSeeUsage()) return null
    val found = runCatching { usage.queryEvents(fromMs, toMs) }.getOrNull() ?: return null
    val out = ArrayList<RawEvent>()
    val e = UsageEvents.Event()
    while (found.getNextEvent(e)) {
      val kind = when (e.eventType) {
        UsageEvents.Event.ACTIVITY_RESUMED -> RawEvent.Kind.RESUMED
        UsageEvents.Event.ACTIVITY_PAUSED -> RawEvent.Kind.PAUSED
        UsageEvents.Event.ACTIVITY_STOPPED -> RawEvent.Kind.STOPPED
        UsageEvents.Event.SCREEN_INTERACTIVE -> RawEvent.Kind.SCREEN_ON
        UsageEvents.Event.SCREEN_NON_INTERACTIVE -> RawEvent.Kind.SCREEN_OFF
        UsageEvents.Event.KEYGUARD_SHOWN -> RawEvent.Kind.LOCKED
        UsageEvents.Event.KEYGUARD_HIDDEN -> RawEvent.Kind.UNLOCKED
        UsageEvents.Event.DEVICE_STARTUP, UsageEvents.Event.DEVICE_SHUTDOWN -> RawEvent.Kind.BOOTED
        else -> continue
      }
      out += RawEvent(e.timeStamp, kind, e.packageName.orEmpty(), e.className.orEmpty())
    }
    return out
  }
}
