#!/usr/bin/env bash
#
# ra9530-charge-policy.sh — RA9530 磁吸笔的守护进程，一个进程管两件事：
#
#   1) 充电策略：用笔的 BLE 电量控制 RA9530 充电（防止长期满电搁置）
#   2) 停靠闸门：笔吸在磁吸位上时，屏蔽数字化仪当成"悬停"上报的笔事件
#
# 【为什么需要 2】
#   磁吸位就在感应区内、屏幕左侧偏上（换算到桌面大约 2560x1600 上的 (103, 515)）。
#   吸附中的笔会被 HID-over-I2C 数字化仪的 Stylus 集合（0018:4858:121A @ i2c-0/0x4f，
#   即 /dev/input/event10）当成"悬停"反复上报；udev 把它标成 ID_INPUT_TABLET，而
#   GNOME/mutter 对 tablet tool 是**绝对定位并直接 warp 光标** —— 于是光标一次次
#   被拽到磁吸位那个点。
#   屏蔽用内核现成的 /sys/class/input/inputN/inhibited：input_get_disposition() 里
#   直接 filter-out，不会关掉 gnome-shell 已经打开的 evdev fd，解除后立刻恢复，
#   且抑制时会正经地把 BTN_TOOL_PEN 放开。
#
# 【逻辑 1：充电（按状态门控，避免无效 BLE 唤醒）】
#   * pen_present == 0（笔未吸附）：完全跳过 BLE 读取，阻塞等笔吸上（0 蓝牙射频）
#   * pen_present == 1 且正在充电（CHG_STATE != off）或刚吸上（0→1）：
#       允许主动连接读电量（每 INTERVAL 秒，默认 120s），电量 >= HIGH 写 enabled=0 停充
#   * pen_present == 1 且已停充（CHG_STATE == off）：
#       拉长到 IDLE_INTERVAL（默认 900s）并用 --passive 仅在笔已连接时读电量，
#       不主动 bluetoothctl connect 吵醒休眠的笔和蓝牙芯片；电量 <= LOW 写 enabled=1 恢复
#   * 读不到电量（笔在睡觉/断连）-> 保持现状，什么都不做
#
# 【逻辑 2：停靠闸门（事件驱动 + 慢速兜底）】
#   * pen_present == 1（吸附）-> stylus 的 inhibited=1
#   * pen_present == 0（取下）-> inhibited=0，笔恢复正常输入
#   * 驱动 >= 1.0.3 在霍尔跳变时 sysfs_notify("pen_present")，ra9530-charge-policy-wait.py
#     同时 poll(POLLPRI) 等 pen_present 和 NETLINK_KOBJECT_UEVENT 等 input 设备重探测
#     （HID 复位 / 挂起恢复后新节点立即可被重新屏蔽），所以主循环兜底 TICK 放宽到 60s，
#     不再每 1 秒空醒一次。没有 python3 时退回 FALLBACK_TICK 秒轮询。
#
# 用法:
#   ./ra9530-charge-policy.sh                 # 前台跑（Ctrl-C 停）
#   HIGH=85 LOW=75 INTERVAL=120 ./ra9530-charge-policy.sh
#   sudo systemctl enable --now ra9530-charge-policy   # 用附带的 service
#   ./ra9530-charge-policy.sh --release       # 只放开笔输入（单元的 ExecStopPost）
#
# 依赖：ra9530-pen-battery.sh（读电量）、RA9530 驱动（enabled / pen_present 属性）、
#       可选 python3（事件驱动等待器；没有就退回轮询）

set -u

HERE=$(dirname "$(readlink -f "$0")")
BATT_SH=${BATT_SH:-$HERE/ra9530-pen-battery.sh}
ENABLED=${ENABLED:-/sys/bus/i2c/devices/1-003b/enabled}
PEN_PRESENT=${PEN_PRESENT:-/sys/bus/i2c/devices/1-003b/pen_present}
STYLUS_NAME=${STYLUS_NAME:-hid-over-i2c 4858:121A Stylus}
INPUT_CLASS=${INPUT_CLASS:-/sys/class/input}   # 只影响找节点，便于测试
NAME=${NAME:-Xiaomi Smart Pen}
HIGH=${HIGH:-85}
LOW=${LOW:-75}
INTERVAL=${INTERVAL:-120}              # 充电中 BLE 检查周期（秒）
IDLE_INTERVAL=${IDLE_INTERVAL:-900}    # 停充搁置时被动检查周期（秒）
UNDOCKED_INTERVAL=${UNDOCKED_INTERVAL:-3600}  # 笔未吸附时的休眠兜底周期（秒，吸上会立刻唤醒）
TICK=${TICK:-60}                       # 事件模式下的停靠闸门慢速兜底对账周期（秒）
FALLBACK_TICK=${FALLBACK_TICK:-2}      # 无 python3 / 等待器时的轮询周期（秒）
CONNECT_TIMEOUT=${CONNECT_TIMEOUT:-10} # BLE 主动连接超时（秒）
WAITER=${WAITER:-$HERE/ra9530-charge-policy-wait.py}
RUNDIR=${RUNDIR:-${RUNTIME_DIRECTORY:-/tmp}}   # systemd 会设 RUNTIME_DIRECTORY
EVENTS=${EVENTS:-$RUNDIR/ra9530-pen-events}
CHARGE_WAKE=${CHARGE_WAKE:-$RUNDIR/ra9530-charge-wake}

log() { printf '%(%F %T)T [policy] %s\n' -1 "$*"; }

# ---------------------------------------------------------------- 停靠闸门

# 按设备名找数字化仪的 Stylus 输入节点：inputN 的编号每次开机都可能变，
# 所以不能写死 input15。
stylus_inhibit_path() {
    local d name
    for d in "$INPUT_CLASS"/input*/; do
        [[ -r "$d/name" && -w "$d/inhibited" ]] || continue
        name=""
        read -r name 2>/dev/null < "$d/name"
        if [[ "$name" == "$STYLUS_NAME" ]]; then
            printf '%s' "${d%/}/inhibited"
            return 0
        fi
    done
    return 1
}

release_gate() {
    local path=$1 cur=""
    [[ -n "$path" && -w "$path" ]] || return 0
    read -r cur 2>/dev/null < "$path"
    if [[ "$cur" == "1" ]]; then
        echo 0 > "$path" 2>/dev/null && log "解除笔输入屏蔽（$path）"
    fi
}

# --release：给单元的 ExecStopPost 用。进程被 SIGKILL 时 trap 不会跑，靠这条兜底，
# 免得服务死了、笔却一直被屏蔽着。
if [[ "${1:-}" == "--release" ]]; then
    p=$(stylus_inhibit_path) || p=""
    release_gate "$p"
    exit 0
fi

[[ -x "$BATT_SH" ]] || { echo "找不到 $BATT_SH" >&2; exit 1; }

GATE_PATH=$(stylus_inhibit_path) || GATE_PATH=""
GATE_WARNED=no
GATE_WRITE_WARNED=no
LAST_PEN_PRESENT=""
HAVE_CHARGE_WAKE=no

# 每次事件或慢速兜底都跟 sysfs 里的实际值对账，而不是记一个"我以为已经写进去了"的状态：
# 设备重新探测（HID 复位、挂起恢复）会给出一个 inhibited=0 的新节点，记状态的
# 话就再也不会把它补回来，光标又会开始闪。
#
# 热路径故意用 bash 内建 read 而不是 $(cat ...)：避免无谓 fork/exec。
apply_gate() {
    local present="" want cur=""
    read -r present 2>/dev/null < "$PEN_PRESENT"
    case "$present" in 0|1) ;; *) return 0 ;; esac   # 读不到吸附状态就不动笔

    # 笔从取下变为吸附（0 -> 1）时立刻唤醒充电策略循环，无需等待休眠超时
    if [[ "$present" == "1" && "$LAST_PEN_PRESENT" == "0" && "$HAVE_CHARGE_WAKE" == "yes" ]]; then
        printf 'dock\n' >&8 2>/dev/null || true
    fi
    LAST_PEN_PRESENT=$present
    want=$present                                    # 吸附(1) → 屏蔽(1)

    if [[ -z "$GATE_PATH" || ! -w "$GATE_PATH" ]]; then
        GATE_PATH=$(stylus_inhibit_path) || GATE_PATH=""
    fi
    if [[ -z "$GATE_PATH" ]]; then
        if [[ "$GATE_WARNED" == no ]]; then
            log "找不到 \"$STYLUS_NAME\" 的输入节点，暂不屏蔽笔输入"
            GATE_WARNED=yes
        fi
        return 0
    fi
    GATE_WARNED=no

    read -r cur 2>/dev/null < "$GATE_PATH"
    [[ "$cur" == "$want" ]] && return 0

    if echo "$want" > "$GATE_PATH" 2>/dev/null; then
        GATE_WRITE_WARNED=no
        if [[ "$want" == 1 ]]; then
            log "笔已吸附 → 屏蔽笔输入（$GATE_PATH），避免光标被拽到磁吸位"
        else
            log "笔已取下 → 恢复笔输入"
        fi
    elif [[ "$GATE_WRITE_WARNED" == no ]]; then
        log "写 $GATE_PATH 失败，下一拍重试"
        GATE_WRITE_WARNED=yes
    fi
}

# 事件等待器把 pen_present 通知与 input add uevent 写进 fifo，这里用内建 read -t 等它：
# 等事件或 TICK 秒超时都不 fork，且 bash 在 read -t 上能被信号立刻打断执行 trap。
gate_loop() {
    apply_gate             # 启动就落实当前状态：开机时笔往往已经吸着

    rm -f "$EVENTS"
    if [[ -f "$WAITER" ]] && command -v python3 >/dev/null 2>&1 &&
       mkfifo "$EVENTS" 2>/dev/null; then
        local t0 line
        exec 9<>"$EVENTS"      # 读写都握着，所以 read 永远看不到 EOF
        while :; do
            t0=$SECONDS
            python3 "$WAITER" "$PEN_PRESENT" >&9 &
            WAITER_PID=$!
            log "停靠闸门：事件驱动（pen_present + input uevent，兜底每 ${TICK}s 对账）"
            while kill -0 "$WAITER_PID" 2>/dev/null; do
                apply_gate
                line=""
                read -t "$TICK" -r -u 9 line || true
                # 合并突发事件（如一次 HID 重探测连续创建多个 inputN）
                while read -t 0 -u 9 2>/dev/null; do
                    local extra=""
                    read -r -u 9 extra || break
                    [[ "$extra" == "reload" ]] && line="reload"
                done
                [[ "$line" == "reload" ]] && break
            done
            wait "$WAITER_PID" 2>/dev/null
            WAITER_PID=""
            apply_gate
            # 等待器退出通常意味着驱动模块重载（pen_present 重建、enabled 重置回 1），
            # 唤醒充电循环立刻按最新 sysfs 值重新对账。
            if [[ "$HAVE_CHARGE_WAKE" == "yes" ]]; then
                printf 'dock\n' >&8 2>/dev/null || true
            fi
            if (( SECONDS - t0 < 2 )); then
                log "事件等待器起不来，5 秒后重试（期间靠兜底对账）"
                sleep 5
            else
                sleep "$FALLBACK_TICK"
            fi
        done
    fi

    log "没有 python3 / 等待器 / fifo：停靠闸门退回每 ${FALLBACK_TICK}s 轮询"
    while :; do
        sleep "$FALLBACK_TICK"
        apply_gate
    done
}

# ---------------------------------------------------------------- 充电策略

CHG_STATE=""         # 与 sysfs enabled 实时同步: on / off / ""
CHG_WARNED=no
PASSIVE_SKIP_LOGGED=no
NEXT_CHARGE_WAIT=$INTERVAL

sync_charge_state() {
    local cur=""
    if [[ -r "$ENABLED" ]]; then
        read -r cur 2>/dev/null < "$ENABLED"
        case "$cur" in
            0) CHG_STATE="off" ;;
            1) CHG_STATE="on" ;;
        esac
    fi
}

run_charge_policy() {
    local fresh_dock=${1:-0}
    local present="" pct out rc passive=0

    if [[ ! -w "$ENABLED" ]]; then
        if [[ "$CHG_WARNED" == no ]]; then
            log "找不到可写的 $ENABLED（驱动没加载？），跳过充电策略"
            CHG_WARNED=yes
        fi
        NEXT_CHARGE_WAIT=$IDLE_INTERVAL
        return 0
    fi
    CHG_WARNED=no

    # 每次与真实的 sysfs enabled 对账，避免 modprobe 重载驱动把 enabled 复位为 1 后
    # 仍误信内存里缓存的 CHG_STATE="off" 而漏写停充。
    sync_charge_state

    # 笔未吸附时不触发任何 BLE 操作，等吸附事件唤醒
    read -r present 2>/dev/null < "$PEN_PRESENT"
    if [[ "$present" == "0" ]]; then
        PASSIVE_SKIP_LOGGED=no
        NEXT_CHARGE_WAIT=$UNDOCKED_INTERVAL
        return 0
    elif [[ "$present" != "1" ]]; then
        NEXT_CHARGE_WAIT=$IDLE_INTERVAL
        return 0
    fi

    # 已经停充搁置且不是刚重新吸附：仅被动读取已连接的 Battery1，不主动 BLE 建链
    if [[ "$CHG_STATE" == "off" && "$fresh_dock" -eq 0 ]]; then
        passive=1
        out=$(NAME="$NAME" "$BATT_SH" --passive 2>&1)
        rc=$?
    else
        out=$(NAME="$NAME" CONNECT_TIMEOUT="$CONNECT_TIMEOUT" "$BATT_SH" 2>&1)
        rc=$?
    fi
    pct=${out%%$'\n'*}

    if [[ "$pct" =~ ^[0-9]+$ ]]; then
        PASSIVE_SKIP_LOGGED=no
        if (( pct >= HIGH )) && [[ "$CHG_STATE" != "off" ]]; then
            echo 0 > "$ENABLED" 2>/dev/null && {
                log "笔电量 ${pct}% ≥ ${HIGH}% → 停止充电"
                CHG_STATE="off"
            }
        elif (( pct <= LOW )) && [[ "$CHG_STATE" != "on" ]]; then
            echo 1 > "$ENABLED" 2>/dev/null && {
                log "笔电量 ${pct}% ≤ ${LOW}% → 恢复充电"
                CHG_STATE="on"
            }
        else
            log "笔电量 ${pct}%（阈值 ${LOW}-${HIGH}%，保持 ${CHG_STATE:-默认}）"
        fi
    elif [[ "$passive" -eq 1 && "$rc" -eq 2 ]]; then
        if [[ "$PASSIVE_SKIP_LOGGED" == no ]]; then
            log "笔已停充且未连接 BLE，保持停充并跳过主动连接"
            PASSIVE_SKIP_LOGGED=yes
        fi
    else
        log "读不到电量（${pct:-电量脚本无输出}），保持现状"
    fi

    if [[ "$CHG_STATE" == "off" ]]; then
        NEXT_CHARGE_WAIT=$IDLE_INTERVAL
    else
        NEXT_CHARGE_WAIT=$INTERVAL
    fi
}

# 充电那条路放后台独立运行，不阻塞停靠闸门。
# 用内建 read -t 等 CHARGE_WAKE fifo：笔未吸附或已停充时安静长睡，笔刚吸上时立刻唤醒。
charge_loop() {
    local fresh_dock=0 wake_reason=""
    sync_charge_state
    while :; do
        run_charge_policy "$fresh_dock"
        fresh_dock=0
        if [[ "$HAVE_CHARGE_WAKE" == "yes" ]]; then
            wake_reason=""
            if read -t "$NEXT_CHARGE_WAIT" -r -u 8 wake_reason; then
                [[ "$wake_reason" == "dock" ]] && fresh_dock=1
                while read -t 0 -u 8 2>/dev/null; do
                    read -r -u 8 wake_reason || break
                    [[ "$wake_reason" == "dock" ]] && fresh_dock=1
                done
            fi
        else
            sleep "$NEXT_CHARGE_WAIT"
        fi
    done
}

# ---------------------------------------------------------------- main

CHARGE_PID=""
WAITER_PID=""

cleanup() {
    local p
    trap - INT TERM EXIT
    for p in "$CHARGE_PID" "$WAITER_PID"; do
        if [[ -n "$p" ]]; then
            kill "$p" 2>/dev/null
            wait "$p" 2>/dev/null
        fi
    done
    release_gate "$GATE_PATH"
    rm -f "$EVENTS" "$CHARGE_WAKE" 2>/dev/null
    log "退出"
    exit 0
}

trap cleanup INT TERM EXIT

rm -f "$CHARGE_WAKE"
if mkfifo "$CHARGE_WAKE" 2>/dev/null; then
    exec 8<>"$CHARGE_WAKE"
    HAVE_CHARGE_WAKE=yes
fi

log "启动：充电策略 ${LOW}-${HIGH}%（充电 ${INTERVAL}s / 停充被动 ${IDLE_INTERVAL}s），停靠闸门兜底 ${TICK}s"
charge_loop &
CHARGE_PID=$!
gate_loop
