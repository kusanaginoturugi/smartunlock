# smartunlock

スマホ（Pixel 8a）との Bluetooth 接続で在席を判定して、離れたら画面をロック、近づいたら解除する。

- 判定方法は 3 つ（`MODE`）
  - `probe`（デフォルト）: `PROBE_INTERVAL` 秒ごとにスマホへ一瞬だけ認証付きで接続して応答を見る。常時接続しない。最後の応答から `AWAY_TIMEOUT` 秒たったら「遠い」
  - `classic`: ペアリング済みスマホとのクラシック（BR/EDR）接続を見る。接続中は「近い」、切れて `AWAY_TIMEOUT` 秒たったら「遠い」。切断中は `RECONNECT_INTERVAL` 秒ごとに再接続を試す
  - `ble`: LE スキャンで対象スマホの広告の RSSI と最終受信時刻を追跡する
- ロック／解除は `dms ipc call lock lock|unlock`（dms-shell のロック画面）
- 依存はシステムの `python-dbus` と `python-gobject` だけ（`/usr/bin/python3` で動かす。mise の Python は使わない）

## 仕組み

### probe モード

- `l2ping` / `sdptool` と同じ考え方で、スマホの SDP（L2CAP PSM 1）に接続してすぐ閉じる。一般ユーザーの L2CAP ソケットでできる
- ソケットに `BT_SECURITY_MEDIUM` を設定し、ペアリング済みのリンクキーでの認証を必須にしている。アドレスを偽装しただけの端末では接続できない
- 応答があれば 1 秒未満で成功する。いなければページタイムアウト（約 5 秒）で失敗する。接続は閉じたあと数秒で切れる
- 一瞬の接続をきっかけにスマホが A2DP / HFP を繋ぎにくるので、PC 側でスマホの音声を受ける役割を無効にしている（`wireplumber/52-bluez-no-sink-roles.conf` を `install.sh` が `~/.config/wireplumber/wireplumber.conf.d/` に入れる。`bluez5.roles` から `a2dp_sink` `hfp_hf` `hsp_hs` を外す）。WF-C700N などへの出力には影響しない
- スマホの電池: 5 秒ごとに数十ミリ秒の接続と認証をするだけ。待ち受け（ページスキャン）は Bluetooth オンなら常にしているので、増えるのはわずか

### classic モード

- スマホとのプロファイル接続（A2DP など）の `Connected` を 2 秒ごとに見る。上の WirePlumber 設定を入れると Pixel とは A2DP が繋がらなくなるので、このモードは使えない
- 切断中の再接続は `Device1.Connect()`。今と同じ A2DP 接続を張り直すだけ
- 接続中の RSSI は mgmt の Get Connection Information で取れるが、CAP_NET_ADMIN が必要で一般ユーザーでは `Permission Denied` になる。読めないときは接続の有無だけで判定するので、「離れた」の距離は Bluetooth が切れる距離（屋内で 10m 前後、壁次第）になり、ロックまで切断検出（数秒〜20 秒）＋ `AWAY_TIMEOUT` かかる
- 距離を調整したいなら btmgmt に権限を付ける（btmgmt で BT の管理操作が誰でもできるようになるので注意。パッケージ更新で外れる）

  ```sh
  sudo setcap cap_net_admin+ep /usr/bin/btmgmt
  ```

### ble モード

- スマホはプライバシー保護のためランダムアドレス（RPA）で広告する。PC と LE で bond しておくと BlueZ が IRK で RPA を解決し、ペアリング済みデバイスの D-Bus オブジェクトの `RSSI` を更新する。smartunlock はそれを見る
- スマホのペアリングが BR/EDR だけだと IRK が無く使えない（`/var/lib/bluetooth/<adapter>/<device>/info` に `[IdentityResolvingKey]` があるか確認）。Pixel 8a は BR/EDR だけでペアリングされていた

### 共通

- 判定: RSSI の指数移動平均が `NEAR_RSSI` 以上なら「近い」、`FAR_RSSI` 未満または `AWAY_TIMEOUT` 秒受信なしなら「遠い」。その間は状態を変えない（ヒステリシス）
- **エッジでだけ動く**: 近い→遠い でロック、遠い→近い で解除。在席中に手動ロックやアイドルロックをしても勝手には解除しない
- ペアリング済みの鍵で認証された接続（classic）か IRK で解決したアドレス（ble）だけを信用するので、MAC アドレスを偽装しただけでは解除できない。ただし電波を中継するリレー攻撃は原理的に防げない。気になるなら `UNLOCK=0` でロック専用にする

## セットアップ

1. スマホをペアリングして trust する

   スマホの「新しいデバイスとペア設定」画面を開いた状態で `bluetoothctl` の `scan on`、`[NEW] Device ... Pixel 8a` が出たら `pair` と `trust`。見つかる前に `pair` すると `not available` になる。アドレスはスマホの 設定 → デバイス情報 → Bluetooth アドレス でも確認できる

2. インストールして `DEVICE` を設定する

   ```sh
   ./install.sh
   $EDITOR ~/.config/smartunlock/config
   ```

3. dry-run で確認する（ロック／解除はしない）

   ```sh
   smartunlock run -n -v        # 判定のログを出す dry-run
   smartunlock scan -p          # ble モード: ペアリング済みデバイスの RSSI 一覧
   ```

   スマホを持って離れ、`near -> far` と `lock (dry-run)` が出るか、戻って `far -> near` と `unlock (dry-run)` が出るかを見る。RSSI が読めるなら、席と離れたい距離での値を見て `NEAR_RSSI` と `FAR_RSSI` を決める。

4. 常駐させる

   ```sh
   systemctl --user enable --now smartunlock
   journalctl --user -u smartunlock -f
   ```

## 注意

- probe モード: スマホの Bluetooth をオフにすると「離れた」と判定してロックする
- probe モード: 不在時は 5 秒のページングが繰り返されるので、PC 側の BT オーディオが途切れるようなら `PROBE_INTERVAL` を延ばす
- classic モードは Pixel の音声が PC に流れうる A2DP 接続を前提にしている。スマホ側でこの接続を切ると「離れた」と判定してロックする
- ble モード: 画面オフ時のスマホの BLE 広告の頻度は Android 側次第。`run -n -v` でスマホをスリープさせても数秒〜十数秒おきに RSSI が届くか確認すること。届かない間隔が長いなら `AWAY_TIMEOUT` を延ばす
- ble モード: スキャンを常時回すので、BT オーディオ（WF-C700N）の音質や接続に影響が出たら `RSSI_ALPHA` やタイムアウトではなくスキャン方式そのものを見直す必要がある

## 電源オン（対象外）

smartunlock はロックと解除だけで、PC の電源オンはしない。PC 内蔵の Bluetooth は電源オフ（S5）中は止まっているので、スマホが近づいても検出できない。

電源オンまで自動化したい場合は [soba-unlock](https://github.com/524y/soba-unlock) を参照。ESP32-S3 を BLE でスマホと繋ぎ、USB の remote wakeup でサスペンドや電源オフから PC を起こす。BIOS で USB キーボードからの電源オン（ASRock なら ACPI 設定の USB Keyboard/Remote Power On）を有効にできる必要がある。

作者の環境（ASRock B550 TW）は BIOS にこの項目が無く、電源オフから起こせるのは WOL と RTC アラームだけなので見送った。ほかの手は次のとおり。

- サスペンド（S3）にしておき、ESP32 の USB wake で起こす
- `rtcwake -m off -t <時刻>` で電源を切り、決まった時刻に起動する
- WOL（受け側の NIC で `WakeOnLan=magic` を設定し、同じ LAN の常時起動機から送る。有線 LAN と Wi-Fi が別系統だと Wi-Fi 側からは届かない）
