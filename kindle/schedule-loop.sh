#!/bin/sh

# Power-saving update loop for the schedule display (Kindle 4).
#
# Each cycle: WiFi on -> fetch image -> display if changed -> WiFi off ->
# set RTC wake alarm -> suspend to RAM. Between updates the Kindle sleeps.
#
# Maintenance mode: if STAY_AWAKE exists locally (/mnt/us/schedule/STAY_AWAKE)
# or on the server (STAY_URL), the loop exits with WiFi on and without
# suspending, so the Kindle stays reachable via SSH. Delete the file and run
# init-schedule.sh again to resume.

DIR=/mnt/us/schedule
IMAGE_URL=http://192.168.40.191/schedule-script-output.png
STAY_URL=http://192.168.40.191/STAY_AWAKE

# Local time zone (POSIX format, Germany)
export TZ=CET-1CEST,M3.5.0,M10.5.0/3

# Update times (HH:MM, ascending), a few minutes after the Pi cron jobs
WEEKDAY_TIMES="06:05 06:35 07:05 08:05 15:05 17:05"
WEEKEND_TIMES="08:05 15:05"

SUSPEND=1            # 1 = suspend to RAM between updates, 0 = plain sleep (WiFi still off)
WIFI_TIMEOUT=45      # seconds to wait for a WiFi connection
MAX_FAILURES=3       # show error image after this many failed fetches in a row
LOW_BATTERY=20       # show a charging hint below this battery level (percent)
EMPTY_BATTERY=5      # show a full-screen "please charge" image below this level
EINK_SETTLE=5        # seconds to let the e-ink refresh finish before suspending

LOG=$DIR/schedule.log
LAST=$DIR/last.png
NEW=/tmp/schedule-new.png

cd "$DIR" || exit 1

# Keep running when the SSH session that started us is closed
trap '' HUP

log() {
	echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"
	# Keep the log small
	if [ "$(wc -c < "$LOG")" -gt 100000 ]; then
		tail -n 200 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
	fi
}

wifi_on() {
	lipc-set-prop com.lab126.wifid enable 1
	i=0
	while [ $i -lt $WIFI_TIMEOUT ]; do
		if [ "$(lipc-get-prop com.lab126.wifid cmState 2>/dev/null)" = "CONNECTED" ]; then
			# Give DHCP/DNS a moment
			sleep 2
			return 0
		fi
		sleep 1
		i=$((i + 1))
	done
	return 1
}

wifi_off() {
	lipc-set-prop com.lab126.wifid enable 0
}

stay_awake_requested() {
	[ -e "$DIR/STAY_AWAKE" ] && return 0
	wget -q -O /dev/null "$STAY_URL" 2>/dev/null
}

enter_maintenance() {
	log "maintenance mode, staying awake"
	wifi_on
	eips 1 1 "Wartungsmodus: SSH aktiv"
	exit 0
}

# Update times for a weekday (1=Mon .. 7=Sun)
times_for_day() {
	if [ "$1" -ge 6 ]; then
		echo "$WEEKEND_TIMES"
	else
		echo "$WEEKDAY_TIMES"
	fi
}

# HH:MM -> seconds since midnight (strip leading zeros, ash reads 08 as octal)
to_seconds() {
	th=${1%:*}; th=${th#0}
	tm=${1#*:}; tm=${tm#0}
	echo $((th * 3600 + tm * 60))
}

# Seconds until the next update
seconds_to_next_update() {
	dow=$(date +%u)
	h=$(date +%H); h=${h#0}
	m=$(date +%M); m=${m#0}
	s=$(date +%S); s=${s#0}
	now=$((h * 3600 + m * 60 + s))

	# Next slot today; the 60 s margin skips the slot we just woke up for
	# in case the RTC fired slightly early
	for t in $(times_for_day "$dow"); do
		ts=$(to_seconds "$t")
		if [ $ts -gt $((now + 60)) ]; then
			echo $((ts - now))
			return
		fi
	done

	# Otherwise the first slot of tomorrow
	set -- $(times_for_day $(( dow % 7 + 1 )))
	echo $((86400 - now + $(to_seconds "$1")))
}

# Full refresh: clear first (flash) and let it finish, then draw the image
show_image() {
	eips -c
	sleep 1
	eips -g "$1"
}

update_display() {
	rm -f "$NEW"
	if wget -q -O "$NEW" "$IMAGE_URL" && [ -s "$NEW" ]; then
		failures=0
		if [ -e "$LAST" ] && cmp -s "$NEW" "$LAST"; then
			log "image unchanged"
		else
			show_image "$NEW"
			mv "$NEW" "$LAST"
			log "image updated"
		fi
	else
		failures=$((failures + 1))
		log "fetch failed ($failures)"
		if [ $failures -ge $MAX_FAILURES ]; then
			show_image "$DIR/weather-image-error.png"
			# Force a redraw once the server is reachable again
			rm -f "$LAST"
		fi
	fi
}

# Draw a pre-rotated tile (see make-battery-images.py). eips always draws
# at the bottom left corner, the tiles are padded to their position.
draw_tile() {
	eips -g "$DIR/battery/$1.png" > /dev/null
}

# Battery level (percent) and charging state (1/0) into $batt and $charging.
# powerd is stopped by init-schedule.sh, so lipc usually has no answer;
# fall back to gasgauge-info and the battery driver's sysfs files.
YOSHI=/sys/devices/system/yoshi_battery/yoshi_battery0

read_battery() {
	batt=$(lipc-get-prop com.lab126.powerd battLevel 2>/dev/null)
	[ -z "$batt" ] && batt=$(gasgauge-info -s 2>/dev/null)
	if [ -z "$batt" ]; then
		batt=$(cat "$YOSHI/battery_capacity" 2>/dev/null)
	fi
	# "85%" -> 85 (no tr -cd, BusyBox 1.7 on the Kindle 4 is very limited)
	batt=${batt%%%*}
	case "$batt" in
		''|*[!0-9]*) batt="" ;;
	esac

	charging=$(lipc-get-prop com.lab126.powerd isCharging 2>/dev/null)
	if [ -z "$charging" ]; then
		# Battery current in mA, positive while charging
		current=$(cat "$YOSHI/battery_current" 2>/dev/null)
		case "$current" in
			[1-9]*) charging=1 ;;
			*) charging=0 ;;
		esac
	fi
}

# Show the battery level at the bottom left (landscape), with a charging
# hint when low. eips text is always portrait, so the line is assembled from
# image tiles. Redrawn every cycle, since a new image overwrites it.
show_battery() {
	read_battery
	if [ -z "$batt" ]; then
		log "battery level unavailable"
		return
	fi

	if [ "$batt" -lt $EMPTY_BATTERY ] && [ "$charging" != "1" ]; then
		log "battery empty: $batt%"
		show_image "$DIR/battery/empty.png"
		# Redraw the schedule once the Kindle is charged again
		rm -f "$LAST"
		return
	fi

	if [ "$charging" = "1" ]; then
		suffix=charging
	elif [ "$batt" -lt $LOW_BATTERY ]; then
		suffix=low
		log "low battery: $batt%"
	else
		suffix=none
	fi

	# Right to left, every tile paints white over the area left of itself
	draw_tile $suffix
	draw_tile pct
	digits=$(printf '%3s' "$batt" | tr ' ' '_')
	for cell in 7 6 5; do
		ch=${digits#${digits%?}}
		digits=${digits%?}
		[ "$ch" = "_" ] && ch=sp
		draw_tile "$cell-$ch"
	done
	draw_tile akku
}

# Program RTC wake alarm and suspend to RAM
suspend_for() {
	if [ "$SUSPEND" != "1" ]; then
		log "sleeping for $1 s"
		sleep "$1"
		return
	fi
	rtc=""
	for r in /sys/class/rtc/rtc1 /sys/class/rtc/rtc0; do
		if [ -e "$r/wakealarm" ]; then
			rtc=$r
			break
		fi
	done
	if [ -z "$rtc" ]; then
		log "no RTC wakealarm found, falling back to sleep"
		sleep "$1"
		return
	fi
	echo 0 > "$rtc/wakealarm"
	echo $(( $(cat "$rtc/since_epoch") + $1 )) > "$rtc/wakealarm"
	# eips returns before the panel has finished its refresh; suspending
	# too early leaves a faint, half-drawn image
	sync
	sleep "$EINK_SETTLE"
	log "suspending for $1 s"
	echo mem > /sys/power/state
	# Execution continues here after wake-up
	log "woke up, rtc wakealarm now: $(cat "$rtc/wakealarm")"
}

failures=0
log "loop started"
# Always draw on the first cycle, even if the image has not changed
rm -f "$LAST"

while true; do
	if wifi_on; then
		stay_awake_requested && enter_maintenance
		update_display
	else
		failures=$((failures + 1))
		log "no WiFi connection ($failures)"
		[ -e "$DIR/STAY_AWAKE" ] && enter_maintenance
	fi

	show_battery
	wifi_off
	suspend_for "$(seconds_to_next_update)"
done
