// 最後の操作(キー・マウス・トラックパッド)からの秒(#74・アーキテクチャの ⑭)。何を押したか・どこを触ったかは
// 見ない(秒だけ)。入力の監視の許可は要らない。アプリの殻の JS(apps/shared/app-shell.js)が、計測中で本の窓が
// 前にあるときだけたずねる。

import CoreGraphics

public enum Idle {
  public static func seconds() -> Double {
    // kCGAnyInputEventType(~0): どの種類の入力でも
    guard let any = CGEventType(rawValue: ~0) else { return .infinity }
    return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
  }
}
