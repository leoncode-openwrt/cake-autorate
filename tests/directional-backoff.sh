#!/usr/bin/env bash
# Exercise the daemon's actual rate-update loop without starting its workers.
set -euo pipefail
cd "$(dirname "$0")/.."
source defaults.sh
[[ $enable_directional_backoff == 0 ]]
source config.primary.sh
[[ $enable_directional_backoff == 0 ]]

# Check the actual entry-point guard before any workers or interfaces are touched.
guard=$(sed -n '/^if .*enable_directional_backoff.*!= 0/,/^fi$/p' cake-autorate.sh)
[[ -n $guard ]]
for value in 0 1; do
	enable_directional_backoff=$value bash -c "$guard"
done
for value in 2 -1 yes ""; do
	if enable_directional_backoff=$value bash -c "$guard" 2>/dev/null; then
		echo "unexpectedly accepted [$value]" >&2
		exit 1
	fi
done

# Isolate the same controller code that runs immediately before tc is called.
source <(sed -n '/^select_directional_backoff()$/,/^}$/p' cake-autorate.sh)
source <(
	echo 'tick() {'
	sed -n '/^[[:space:]]*# Update shaper rates$/,/^[[:space:]]*set_shaper_rates$/p' cake-autorate.sh
	echo '}'
)
set_shaper_rates() { :; }
declare -F select_directional_backoff >/dev/null

reset_case() {
	DL=0 UL=1 LOAD_HIGH=2
	enable_directional_backoff=1 pinger_method=fping
	t_start_us=1000000 t_last_load_us=950000 load_sample_interval_us=200000
	monitor_achieved_rates_interval_us=200000 bufferbloat_refractory_period_us=300000
	decay_refractory_period_us=1000000
	soften_direction=-1 backoff_used=0
	sum_dl_delays=3 sum_ul_delays=3
	bufferbloat_detected=(1 1)
	load_state=(2 1) load_percent=(90 20)
	adjust_shaper_rate=(1 1)
	achieved_rate_updated=(1 1)
	shaper_rate_kbps=(200000 40000)
	min_shaper_rate_kbps=(100000 20000)
	base_shaper_rate_kbps=(200000 40000)
	max_shaper_rate_kbps=(400000 150000)
	t_last_bufferbloat_us=(0 0) t_last_decay_us=(0 0)
	avg_owd_delta_us=(22500 22500)
	compensated_owd_delta_delay_thr_us=(15000 15000)
	compensated_avg_owd_delta_max_adjust_down_thr_us=(30000 30000)
	compensated_avg_owd_delta_max_adjust_up_thr_us=(5000 5000)
	shaper_rate_min_adjust_down_bufferbloat=990 shaper_rate_max_adjust_down_bufferbloat=750
	shaper_rate_min_adjust_up_load_high=1000 shaper_rate_max_adjust_up_load_high=1040
	shaper_rate_adjust_down_load_low=990 shaper_rate_adjust_up_load_low=1010
}
checks=0
expect() {
	# Individual arithmetic expressions may return zero in the daemon.
	tick || { echo "rate update failed" >&2; exit 1; }
	if [[ ${shaper_rate_kbps[*]} != "$1 $2" ]]; then
		echo "FAIL $3 expected $1 $2, got ${shaper_rate_kbps[*]}" >&2
		exit 1
	fi
	echo "ok $3"
	((++checks))
}

# The fixture normally calls for a 13% decrease, softened to 3.25%.
reset_case
enable_directional_backoff=0
expect 174000 34800 disabled
reset_case
expect 174000 38700 download
[[ ${t_last_bufferbloat_us[*]} == '1000000 1000000' && ${t_last_decay_us[*]} == '1000000 1000000' ]]
t_start_us=1300000
expect 174000 38700 cooldown
t_start_us=1300001 t_last_load_us=1300000
expect 151380 33669 persistent
sum_dl_delays=1 sum_ul_delays=0 bufferbloat_detected=(0 0)
achieved_rate_updated=(0 0)
expect 151380 33669 partial-clear
[[ $backoff_used == 1 ]]
sum_dl_delays=0
expect 151380 33669 full-clear
[[ $backoff_used == 0 ]]
t_start_us=1600002 t_last_load_us=1600000
sum_dl_delays=3 sum_ul_delays=3 bufferbloat_detected=(1 1)
expect 131700 32574 rearmed

reset_case
pinger_method=ping load_state=(0 2) load_percent=(0 96)
expect 193500 34800 upload
reset_case
t_last_bufferbloat_us=(800000 800000)
expect 200000 40000 both-in-cooldown
t_start_us=1100001
expect 174000 38700 first-eligible-cut
reset_case
load_percent=(80 49)
expect 174000 38700 below-half
reset_case
load_percent=(80 50)
expect 174000 34800 half
reset_case
load_state=(2 2) load_percent=(80 85)
expect 174000 34800 both-busy
t_start_us=1300001 t_last_load_us=1300000 load_state=(2 1) load_percent=(90 10)
expect 151380 30276 no-late-softening
reset_case
load_state=(1 1) load_percent=(60 25)
expect 174000 34800 neither-busy
for method in irtt tsping fping-ts; do
	reset_case
	pinger_method=$method
	expect 174000 34800 "$method"
done
for stamp in 0 599999 1000001; do
	reset_case
	t_last_load_us=$stamp
	expect 174000 34800 "invalid-sample-$stamp"
done
reset_case
adjust_shaper_rate=(1 0)
expect 174000 34800 monitor-only
reset_case
avg_owd_delta_us=(30000 30000)
expect 150000 30000 severe
# A collapsed severity range forces the maximum cut even when the average
# is lower than the detection threshold. Neither side may be softened.
for limit in 60000 55000; do
	reset_case
	compensated_owd_delta_delay_thr_us=(60000 60000)
	compensated_avg_owd_delta_max_adjust_down_thr_us=(60000 "$limit")
	avg_owd_delta_us=(35000 35000)
	expect 150000 30000 "collapsed-threshold-$limit"
done
reset_case
compensated_avg_owd_delta_max_adjust_down_thr_us=(15000 30000)
avg_owd_delta_us=(12000 12000)
expect 150000 39600 severe-busy-side
reset_case
shaper_rate_kbps=(100000 40000)
expect 100000 34800 busy-at-minimum
reset_case
shaper_rate_kbps=(200000 20100)
expect 174000 20000 clamp
reset_case
bufferbloat_detected=(0 1) sum_dl_delays=2
expect 200000 34800 isolated-delay
reset_case
t_last_bufferbloat_us=(800000 0)
expect 200000 34800 one-in-cooldown
reset_case
bufferbloat_detected=(0 0) sum_dl_delays=0 sum_ul_delays=0 avg_owd_delta_us=(4000 4000)
expect 208000 40000 clean-growth
# Exercise both ends of the internal load message. Stop the real monitor
# after one sample and feed its output into the daemon's SARS case.
source <(sed -n '/^monitor_achieved_rates()$/,/^}$/p' cake-autorate.sh)
source <(
	echo 'receive_load() {'
	echo 'local -a command=("$@")'
	echo 'case ${command[0]} in'
	sed -n '/^[[:space:]]*SARS)$/,/^[[:space:]]*;;$/p' cake-autorate.sh
	echo 'esac'
	echo '}'
)
log_msg() { :; }
sleep_remaining_tick_time() { exit 0; }
reset_case
main_fd=1 max_wire_packet_rtt_us=60000
before=${EPOCHREALTIME/.}
message=$(monitor_achieved_rates /dev/null /dev/null "$monitor_achieved_rates_interval_us")
after=${EPOCHREALTIME/.}
read -r -a fields <<< "$message"
[[ ${#fields[@]} == 5 && ${fields[0]} == SARS ]]
(( fields[3] >= before && fields[3] <= after && fields[4] == 600000 ))
high_load_thr_percent=75 LOAD_LOW=1 LOAD_IDLE=0 output_load_stats=0
connection_active_thr_kbps=2000
t_last_load_us=0 load_sample_interval_us=0
receive_load "${fields[@]}" || exit 1
[[ $t_last_load_us == "${fields[3]}" && $load_sample_interval_us == 600000 ]]
[[ ${load_state[*]} == '0 0' ]]

# A sample queued for 500 ms is stale at 200 ms but fresh at 600 ms.
for interval in 200000 600000; do
	reset_case
	receive_load SARS 180000 8000 500000 "$interval"
	[[ $t_last_load_us == 500000 && $load_sample_interval_us == "$interval" ]]
	if (( interval == 200000 )); then
		expect 174000 34800 queued-sample
	else
		expect 174000 38700 compensated-interval
	fi
done
reset_case
receive_load SARS 180000 8000 600000 200000
expect 174000 38700 exact-age-limit
echo "$checks rate checks passed"
