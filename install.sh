#!/bin/sh
# smartunlock を ~/.local/bin と systemd ユーザーユニットに入れる
set -eu
cd "$(dirname "$0")"
config_home=${XDG_CONFIG_HOME:-$HOME/.config}
conf_dir=$config_home/smartunlock
wp_conf=$config_home/wireplumber/wireplumber.conf.d/52-bluez-no-sink-roles.conf
install -Dm755 smartunlock "$HOME/.local/bin/smartunlock"
install -Dm644 systemd/smartunlock.service "$config_home/systemd/user/smartunlock.service"
[ -e "$conf_dir/config" ] || install -Dm600 config.example "$conf_dir/config"
# probe モードでスマホの A2DP/HFP が繋がらないように、PC のシンク側の役割を外す
if ! cmp -s wireplumber/52-bluez-no-sink-roles.conf "$wp_conf"; then
	install -Dm644 wireplumber/52-bluez-no-sink-roles.conf "$wp_conf"
	echo "WirePlumber の設定を入れた。反映: systemctl --user restart wireplumber"
fi
systemctl --user daemon-reload
echo "installed. $conf_dir/config の DEVICE を設定してから:"
echo "  systemctl --user enable --now smartunlock"
