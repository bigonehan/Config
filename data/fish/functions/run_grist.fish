function run_grist --description 'Start the web Grist collection Vite server and scene_maker_mobile web server'
    if test (count $argv) -ne 0
        echo 'usage: run_grist' >&2
        return 2
    end

    set -l collection_dir /home/tree/manage_work/tools/grist/run_grist_customwidget_server
    set -l mobile_dir /home/tree/manage_work/tools/mobile/scene_maker_mobile
    set -l mobile_entry "$mobile_dir/server/serve.ts"
    if not test -f "$collection_dir/package.json"
        echo "run_grist: project not found: $collection_dir" >&2
        return 2
    end
    if not test -f "$mobile_entry"
        echo "run_grist: mobile server not found: $mobile_entry" >&2
        return 2
    end

    if not command -q npm
        echo 'run_grist: npm is required' >&2
        return 127
    end
    if not command -q bun
        echo 'run_grist: bun is required' >&2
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

    for tool in ss ip curl
        if not command -q $tool
            echo "run_grist: $tool is required" >&2
            return 127
        end
    end

    # 창·pane을 닫거나 강제 종료되어 남은 이전 서버(별도 세션)를 먼저 정리한다.
    set -l stale_patterns "$collection_dir/node_modules/.bin/vite" "$mobile_entry"
    set -l stale_groups
    for pattern in $stale_patterns
        for pid in (command pgrep -f -- "$pattern")
            set -l pgid (string trim -- (command ps -o pgid= -p $pid))
            if test -n "$pgid"; and not contains -- "$pgid" $stale_groups
                set -a stale_groups "$pgid"
            end
        end
    end
    if test (count $stale_groups) -gt 0
        for group in $stale_groups
            command kill -TERM -- -$group 2>/dev/null
        end
        for i in (seq 50)
            set -l still_running false
            for pattern in $stale_patterns
                if command pgrep -f -- "$pattern" >/dev/null
                    set still_running true
                    break
                end
            end
            if test "$still_running" = false
                break
            end
            command sleep 0.1
        end
        for group in $stale_groups
            command kill -KILL -- -$group 2>/dev/null
        end
    end

    # setsid가 그룹 리더로 실행돼 자식을 남기고 종료하면 $last_pid로 서버를 추적할 수 없다.
    set -l job_control interactive
    status is-full-job-control; and set job_control full
    status is-no-job-control; and set job_control none
    status job-control none
    command setsid npm --loglevel error --prefix "$collection_dir" run dev -- --logLevel warn </dev/null >/dev/null &
    set -l collection_pid $last_pid
    command setsid bun run --cwd "$mobile_dir" "$mobile_entry" </dev/null >/dev/null &
    set -l mobile_pid $last_pid
    status job-control $job_control

    # setsid 세션은 터미널 SIGHUP을 받지 않으므로 창 닫기·종료 신호에도 두 서버 그룹을 함께 종료한다.
    function __run_grist_stop --on-signal INT --on-signal HUP --on-signal TERM --on-event fish_exit --inherit-variable collection_pid --inherit-variable mobile_pid
        command kill -TERM -- -$collection_pid -$mobile_pid 2>/dev/null
    end

    set -l routes cartoon concept mindmap video
    set -l names cartoon_maker gallery_concept mindmap scene_maker
    set -l web_pending true
    set -l mobile_pending true
    set -l probe curl --noproxy '*' --silent --head --max-time 1 --output /dev/null --write-out '%{http_code}'
    set -l stop_requested false
    while command kill -0 $collection_pid 2>/dev/null; and command kill -0 $mobile_pid 2>/dev/null
        if test "$web_pending" = true
            set -l listener (command ss -Hlnpt4 'sport = :5175' | string match -rg 'pid=([0-9]+),')
            if test -n "$listener"; and test (string trim -- (command ps -o pgid= -p $listener)) = "$collection_pid"
                for i in (seq (count $routes))
                    set -l code (command $probe "http://127.0.0.1:5175/$routes[$i]")
                    if test "$code" = 200
                        echo "- $names[$i]"
                    else
                        echo "run_grist: $names[$i] HTTP $code" >&2
                    end
                end
                set web_pending false
            end
        end
        if test "$mobile_pending" = true
            set -l port (command ss -Hlnpt4 | string match -rg "0[.]0[.]0[.]0:([0-9]+) .*pid=$mobile_pid,")
            if test -n "$port"
                # 모바일에서 접근할 수 있는 사설망을 WSL 내부 주소보다 우선한다.
                set -l interfaces (command ip -o -4 addr show up scope global)
                set -l vpn (string match -rg ' tailscale0 +inet ([^/]+)/' -- $interfaces)
                set -l addresses (string match -rg ': (?!lo |tailscale0 )[^ ]+ +inet ([^/]+)/' -- $interfaces)
                for address in $vpn $addresses 127.0.0.1
                    set -l url "http://$address:$port"
                    if test (command $probe "$url") = 200
                        echo "- (mobile)scene_maker : $url"
                        set mobile_pending false
                        break
                    end
                end
            end
        end
        set -l key (command bash -c 'IFS= read -rsn1 -t 0.25 key && printf "%s" "$key"')
        if string match --quiet --ignore-case q -- $key
            set stop_requested true
            break
        end
    end

    __run_grist_stop
    wait $collection_pid
    wait $mobile_pid
    functions --erase __run_grist_stop
    if test "$stop_requested" = true
        return 0
    end
    return 1
end
