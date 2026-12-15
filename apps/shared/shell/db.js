// アプリの殻の差し込み口(拡張の extension/src/shell/db.js にあたる・#74)。核の記録の表の口に、殻の SQLite を差し込む。

import { installPorts } from '../../../extension/src/core/ports.js';
import { sqlite } from './native.js';

installPorts({ db: sqlite().db });
