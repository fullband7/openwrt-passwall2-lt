#!/bin/sh

. /usr/share/passwall2/utils.sh

CRON_FILE=/etc/crontabs/root
CRON_MARKER="passwall2-subscribe-auto"
CRON_LINE="* * * * * /usr/share/passwall2/subscribe_auto.sh check >/dev/null 2>&1 # ${CRON_MARKER}"
LOCK_FILE=/var/lock/passwall2_subscribe.lock

is_uint() {
	case "$1" in
		''|*[!0-9]*) return 1 ;;
		*) return 0 ;;
	esac
}

sync_cron() {
	local restart_cron="$1"
	local enabled
	enabled=$(config_t_get global_subscribe auto_update_enabled 0)
	mkdir -p /etc/crontabs /var/lock
	touch "$CRON_FILE"
	local tmp
	tmp=$(mktemp /etc/crontabs/.root.XXXXXX) || return 1
	grep -v "$CRON_MARKER" "$CRON_FILE" >"$tmp" 2>/dev/null
	if [ "$enabled" = "1" ]; then
		echo "$CRON_LINE" >>"$tmp"
	fi
	if [ "$(md5sum "$tmp" | awk '{print $1}')" = "$(md5sum "$CRON_FILE" | awk '{print $1}')" ]; then
		rm -f "$tmp"
	else
		cat "$tmp" >"$CRON_FILE"
		rm -f "$tmp"
		if [ "$restart_cron" != "no-restart" ] && [ -x /etc/init.d/cron ]; then
			/etc/init.d/cron restart >/dev/null 2>&1
		fi
	fi
	if [ "$enabled" = "1" ]; then
		local last
		last=$(config_t_get global_subscribe last_auto_update)
		if ! is_uint "$last"; then
			uci -q set "${CONFIG}.@global_subscribe[0].last_auto_update=$(date +%s)"
			uci -q commit "$CONFIG"
		fi
	fi
	return 0
}

check_due() {
	local enabled interval last now
	enabled=$(config_t_get global_subscribe auto_update_enabled 0)
	[ "$enabled" = "1" ] || return 1
	interval=$(config_t_get global_subscribe auto_update_interval 24)
	is_uint "$interval" || return 1
	[ "$interval" -ge 1 ] && [ "$interval" -le 720 ] || return 1
	last=$(config_t_get global_subscribe last_auto_update)
	now=$(date +%s)
	if ! is_uint "$last"; then
		uci -q set "${CONFIG}.@global_subscribe[0].last_auto_update=${now}"
		uci -q commit "$CONFIG"
		return 1
	fi
	if [ "$last" -gt "$now" ]; then
		uci -q set "${CONFIG}.@global_subscribe[0].last_auto_update=${now}"
		uci -q commit "$CONFIG"
		return 1
	fi
	[ $((now - last)) -ge $((interval * 3600)) ]
}

run_check() {
	check_due || exit 0
	mkdir -p /var/lock
	exec 9>"$LOCK_FILE"
	flock -n 9 || exit 0
	check_due || exit 0
	local now
	now=$(date +%s)
	uci -q set "${CONFIG}.@global_subscribe[0].last_auto_update=${now}"
	uci -q commit "$CONFIG"
	log 0 "Subscription auto-update started."
	lua /usr/share/passwall2/subscribe_run.lua update_all >/dev/null 2>&1
	log 0 "Subscription auto-update finished."
}

case "$1" in
	sync)
		sync_cron "$2"
		;;
	check|"")
		run_check
		;;
	*)
		exit 1
		;;
esac
