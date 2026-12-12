#!/usr/bin/env bash
# Use the same tick, SARS receiver and fixture as the directional tests.
set -euo pipefail
cd "$(dirname "$0")/.."
source tests/directional-backoff.sh >/dev/null
[[ $enable_upload_burst == 0 ]]
source <(sed -n '/^observe_upload_load()$/,/^}$/p; /^select_upload_burst()$/,/^}$/p; /^change_state_main()$/,/^}$/p' cake-autorate.sh)
guard=$(sed -n '/^if .*enable_upload_burst.*!= 0/,/^fi$/p' cake-autorate.sh)
[[ -n $guard ]]
for value in 0 1; do enable_upload_burst=$value bash -c "$guard"; done
for value in 2 -1 yes ""; do
	if enable_upload_burst=$value bash -c "$guard" 2>/dev/null; then exit 1; fi
done

# Replace Bash's clock only in this offline test process.
unset EPOCHREALTIME
checks=0
init() {
	reset_case
	enable_upload_burst=1 enable_directional_backoff=0
	burst_left=6 burst_low_since=0 burst_pending=0 burst_stamp=0 burst_clean=0 burst_ready=0
	sum_dl_delays=0 sum_ul_delays=0 bufferbloat_detected=(0 0)
	avg_owd_delta_us=(5000 5000)
	main_state=RUNNING
}
sample() {
	t_start_us=$((t_start_us+200000))
	EPOCHREALTIME=$t_start_us
	shaper_rate_kbps=(200000 40000)
	receive_load SARS "${1:-20000}" "${2:-36000}" "$((t_start_us - (${3:-0})))" "${4:-200000}"
}
step() {
	local expected=$1
	shift
	sample "$@"
	tick || exit 1
	((++checks))
	if (( shaper_rate_kbps[UL] != expected )); then
		echo "check $checks expected $expected got ${shaper_rate_kbps[UL]}" >&2
		exit 1
	fi
}
prime() { init; step 41600; step 41600; }
prime
for i in {1..6}; do step 42400; done
step 41600
(( burst_left == 0 ))
# 15 observations span only 2.8 seconds.
for i in {1..15}; do step 40000 1000 1000; done
(( burst_left == 0 ))
step 40000 1000 1000
(( burst_left == 6 ))
step 41600; step 41600; step 42400
sum_ul_delays=3 bufferbloat_detected[UL]=1
step 39600
(( burst_left == 0 ))
sum_ul_delays=0 bufferbloat_detected[UL]=0
step 40000 # First 200 ms are still inside the standard 300 ms cooldown.
for i in {1..4}; do step 41600; done
prime; enable_upload_burst=0; step 41600
prime; enable_directional_backoff=1; step 42400
prime; step 41600 100000
prime; step 41600 0 35999
prime; step 42400 99999
prime; step 41600 1000 36000 400001
prime; step 41600 1000 36000 -1
prime; step 41600 1000 36000 0 0
prime; step 41600 1000 36000 200000
prime; adjust_shaper_rate[DL]=0; step 41600
prime; adjust_shaper_rate[UL]=0; step 41600
prime; sum_dl_delays=1; step 41600
prime; avg_owd_delta_us[DL]=5001; step 41600
prime; t_last_bufferbloat_us[DL]=$t_start_us; step 41600
prime; shaper_rate_max_adjust_up_load_high=1050; step 42000
prime; max_shaper_rate_kbps[UL]=41900; step 41900; (( burst_left == 5 ))
prime; max_shaper_rate_kbps[UL]=41600; step 41600; (( burst_left == 6 ))
prime; sample; sample; tick || exit 1
(( burst_clean == 1 && burst_left == 6 ))
for i in {1..5}; do tick || exit 1; done
(( burst_clean == 1 && burst_left == 6 ))
prime; step 42400; change_state_main STALL; change_state_main RUNNING
(( burst_left == 0 && burst_clean == 0 ))
for i in {1..12}; do step 40000 1000 1000; done
t_start_us=$((t_start_us+4000000))
for i in {1..6}; do step 40000 1000 1000; done
(( burst_left == 0 ))
prime; step 42400; sum_dl_delays=3 bufferbloat_detected[DL]=1
step 41600
(( burst_left == 0 ))
# 300 ms probe replies vs. 200 ms load samples. A response arrives
# after one, then two new load messages. Neither earns a third clean tick.
init
for i in {1..5}; do
	sample; tick || exit 1
	(( shaper_rate_kbps[UL] == 41600 ))
	sample; sample; tick || exit 1
	(( shaper_rate_kbps[UL] == 41600 && burst_left == 6 ))
done
step 41600; step 42400 # Recover once each sample is probed again.
# Congestion before the first bonus interrupts the streak but preserves
# the unspent allowance. Wait for cooldown and three clean observations.
init
sum_dl_delays=3 bufferbloat_detected[DL]=1
step 41600
(( burst_left == 6 ))
sum_dl_delays=0 bufferbloat_detected[DL]=0
step 41600
step 41600
step 41600
step 42400
(( checks == 119 ))
echo "$checks upload rate checks passed"
