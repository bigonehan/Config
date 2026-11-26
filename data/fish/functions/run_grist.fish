function run_grist --description 'Start the web Grist collection Vite server'
    if test (count $argv) -ne 0
        echo 'usage: run_grist' >&2
        return 2
    end

    set -l collection_dir /home/tree/manage_work/tools/grist/run_grist_customwidget_server
    if not test -f "$collection_dir/package.json"
        echo "run_grist: project not found: $collection_dir" >&2
        return 2
    end

    if not command -q npm
        echo 'run_grist: npm is required' >&2
        return 127
    end
    if not command -q bash
        echo 'run_grist: bash is required for single-key input' >&2
        return 127
    end
    if not command -q setsid
        echo 'run_grist: setsid is required for process group cleanup' >&2
        return 127
    end

    # 창·pane을 닫거나 강제 종료되어 남은 이전 서버(별도 세션)를 먼저 정리한다.
    set -l stale_groups
    for pid in (command pgrep -f -- "$collection_dir/node_modules/.bin/vite")
        set -a stale_groups (string trim -- (command ps -o pgid= -p $pid))
    end
    if test (count $stale_groups) -gt 0
        echo "run_grist: stopping previous server (pgid $stale_groups)"
        for group in $stale_groups
            command kill -TERM -- -$group 2>/dev/null
        end
        for i in (seq 50)
            command pgrep -f -- "$collection_dir/node_modules/.bin/vite" >/dev/null; or break
            command sleep 0.1
        end
        for group in $stale_groups
            command kill -KILL -- -$group 2>/dev/null
        end
    end

    command setsid npm --prefix "$collection_dir" run dev -- --port 5175 </dev/null &
    set -l collection_pid $last_pid

    # setsid 세션은 터미널 SIGHUP을 받지 않으므로 창 닫기·종료 신호에도 서버 그룹을 함께 종료한다.
    function __run_grist_stop --on-signal INT --on-signal HUP --on-signal TERM --on-event fish_exit --inherit-variable collection_pid
        command kill -TERM -- -$collection_pid 2>/dev/null
    end

    echo 'Grist collection is running. Press q to stop.'
    set -l stop_requested false
    while command kill -0 $collection_pid 2>/dev/null
        set -l key (command bash -c 'IFS= read -rsn1 -t 0.25 key && printf "%s" "$key"')
        if string match --quiet --ignore-case q -- $key
            set stop_requested true
            command kill -TERM -- -$collection_pid 2>/dev/null
            break
        end
    end

    if test "$stop_requested" = false
        command kill -TERM -- -$collection_pid 2>/dev/null
    end
    wait $collection_pid
    set -l wait_status $status
    functions --erase __run_grist_stop
    if test "$stop_requested" = true
        echo 'Grist collection stopped.'
        return 0
    end
    return $wait_status
end
