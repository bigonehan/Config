function run_grist --description 'Start the web Grist collection Vite server, scene_maker_mobile, and work_manager_mobile web servers'
    if test (count $argv) -ne 0
        echo 'usage: run_grist' >&2
        return 2
    end

    set -l collection_dir "$HOME/manage_work/tools/grist/run_grist_customwidget_server"
    set -l mobile_dir "$HOME/manage_work/tools/mobile/scene_maker_mobile"
    set -l mobile_entry "$mobile_dir/server/serve.ts"
    set -l work_manager_dir "$HOME/manage_work/tools/mobile/work_manager_mobile"
    set -l work_manager_entry "$work_manager_dir/server/serve.ts"
    if not test -f "$collection_dir/package.json"
        echo "run_grist: project not found: $collection_dir" >&2
        return 2
    end
    if not test -f "$mobile_entry"
        echo "run_grist: mobile server not found: $mobile_entry" >&2
        return 2
    end
    if not test -f "$work_manager_entry"
        echo "run_grist: work_manager_mobile server not found: $work_manager_entry" >&2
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
    set -l stale_patterns "$collection_dir/node_modules/.bin/vite" "$mobile_entry" "$work_manager_entry"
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

    set -l work_manager_port 8083
    if set -q WORK_MANAGER_MOBILE_PORT; and test -n "$WORK_MANAGER_MOBILE_PORT"
        set work_manager_port "$WORK_MANAGER_MOBILE_PORT"
    end
    set -l work_manager_public_origin ""
    if set -q PUBLIC_ORIGIN; and test -n "$PUBLIC_ORIGIN"
        set work_manager_public_origin "$PUBLIC_ORIGIN"
    else if command -q tailscale
        set -l current_origin ""
        for line in (command tailscale serve status 2>/dev/null)
            set -l matched_origin (string match -rg '^(https?://[^ ]+)' -- "$line")
            if test -n "$matched_origin"
                set current_origin "$matched_origin"
            else if test -n "$current_origin"; and string match -q -- "*proxy http://127.0.0.1:$work_manager_port*" "$line"
                set work_manager_public_origin "$current_origin"
                break
            end
        end
    end

    set -l probe curl --noproxy '*' --silent --head --max-time 1 --output /dev/null --write-out '%{http_code}'
    set -l work_manager_pid ""
    set -l work_manager_external false
    if test (command $probe "http://127.0.0.1:$work_manager_port/") = 200
        set work_manager_external true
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
    if test "$work_manager_external" = false
        HOST=127.0.0.1 PORT=$work_manager_port PUBLIC_ORIGIN="$work_manager_public_origin" command setsid bun run --cwd "$work_manager_dir" "$work_manager_entry" </dev/null >/dev/null &
        set work_manager_pid $last_pid
    end
    status job-control $job_control

    # setsid 세션은 터미널 SIGHUP을 받지 않으므로 창 닫기·종료 신호에도 직접 띄운 서버 그룹을 함께 종료한다.
    function __run_grist_stop --on-signal INT --on-signal HUP --on-signal TERM --on-event fish_exit --inherit-variable collection_pid --inherit-variable mobile_pid --inherit-variable work_manager_pid
        command kill -TERM -- -$collection_pid -$mobile_pid 2>/dev/null
        if test -n "$work_manager_pid"
            command kill -TERM -- -$work_manager_pid 2>/dev/null
        end
    end

    set -l routes cartoon concept mindmap video
    set -l names cartoon_maker gallery_concept mindmap scene_maker
    set -l web_pending true
    set -l mobile_pending true
    set -l work_manager_pending true
    set -l stop_requested false
    while command kill -0 $collection_pid 2>/dev/null; and command kill -0 $mobile_pid 2>/dev/null; and begin; test -z "$work_manager_pid"; or command kill -0 $work_manager_pid 2>/dev/null; end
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
        if test "$work_manager_pending" = true
            set -l work_manager_url "http://127.0.0.1:$work_manager_port"
            if test (command $probe "$work_manager_url/") = 200
                if test -n "$work_manager_public_origin"
                    echo "- (mobile)manage_work : $work_manager_public_origin ($work_manager_url)"
                else
                    echo "- (mobile)manage_work : $work_manager_url"
                end
                set work_manager_pending false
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
    if test -n "$work_manager_pid"
        wait $work_manager_pid
    end
    functions --erase __run_grist_stop
    if test "$stop_requested" = true
        return 0
    end
    return 1
end
