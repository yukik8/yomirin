// 拡張の殻が、核の記録の表の口(ports.db)に IndexedDB(background/store.js)を差し込む(#73)。読み込むだけで
// 差し込まれる。Service Worker・ダッシュボード・ポップアップ・オンボーディングが読み込む。

import { installPorts } from '../core/ports.js';
import * as store from '../background/store.js';

installPorts({ db: store });
