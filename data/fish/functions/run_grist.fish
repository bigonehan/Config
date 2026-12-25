function run_grist --description 'Grist 위젯과 모바일 통합 서버'
    if test (count $argv) -ne 0
        echo 'usage: run_grist' >&2
        return 2
    end
    set -l dir "$HOME/manage_work/tools/grist/run_grist_customwidget_server"
    if not test -f "$dir/server/serve.ts"
        echo "run_grist: 통합 서버 없음: $dir" >&2
        return 2
    end
    for tool in bun npm ss ip setsid bash
        command -q $tool; or return 127
    end
    set -lx PORT "$PORT"
    test -n "$PORT"; or set PORT 5175
    set -l base "http://127.0.0.1:$PORT"
    set -lx PUBLIC_ORIGIN "$PUBLIC_ORIGIN"
    if test -z "$PUBLIC_ORIGIN"; and command -q tailscale
        set -l origin
        for line in (timeout 5 tailscale serve status 2>/dev/null)
            if string match -qr '^https?://' -- "$line"
                set origin (string match -rg '^(https?://[^ ]+)' -- "$line")
            else if string match -q -- "*proxy $base/manage/" "$line"
                set PUBLIC_ORIGIN "$origin"
                break
            end
        end
    end

    set -l rows (command ss -Hlnpt "sport = :$PORT")
    or return 1
    set -l owned
    if set -q rows[1]
        set -l pid (string match -arg 'pid=([0-9]+),' -- $rows)
        if test (count $pid) -ne 1; or not test (readlink /proc/$pid/cwd) = (realpath "$dir"); or not string match -qr '(^|/)server/serve\.ts$' -- (string split0 < /proc/$pid/cmdline)
            echo "run_grist: $PORT 포트를 다른 서버가 사용 중입니다." >&2
            return 1
        end
        if isatty stdin
            set owned $pid
        end
    else
        # dev의 준비 단계 후 셸을 bun으로 교체해 리스너만 남긴다.
        set -l mode interactive
        status is-full-job-control; and set mode full
        status is-no-job-control; and set mode none
        status job-control none
        command setsid bash -ec 'cd "$1"; npm run --silent --if-present predev; exec bun --watch server/serve.ts' run_grist "$dir" </dev/null >/dev/null &
        set owned $last_pid
        status job-control $mode
    end
    if set -q owned[1]
        function __run_grist_stop --on-signal INT --on-signal HUP --on-signal TERM --on-event fish_exit --inherit-variable owned
            command kill -TERM -- -$owned 2>/dev/null; or command kill -TERM $owned 2>/dev/null
            for i in (seq 50)
                command kill -0 $owned 2>/dev/null; or return
                sleep 0.05
            end
            command kill -KILL -- -$owned 2>/dev/null; or command kill -KILL $owned 2>/dev/null
        end
    end
    if not set -q rows[1]
        while not command ss -Hlnpt "sport = :$PORT" | string match -q "*pid=$owned,*"
            if not command kill -0 $owned 2>/dev/null
                functions -e __run_grist_stop
                return 1
            end
            sleep 0.1
        end
    end

    set -l interfaces (ip -o -4 addr show up scope global)
    set -l hosts (string match -rg ' tailscale0 +inet ([^/]+)/' -- $interfaces) (string match -rg ' inet ([^/]+)/' -- $interfaces) 127.0.0.1
    set -l manage "$base/manage/"
    if test -n "$PUBLIC_ORIGIN"
        set manage "$PUBLIC_ORIGIN ($manage)"
    end

    set -l names (string pad -r 이름 cartoon_maker gallery_concept mindmap scene_maker '(mobile)scene_maker' '(mobile)manage_work')
    set -l addresses (string pad -r 주소 "$base/cartoon" "$base/concept" "$base/mindmap" "$base/video" "http://$hosts[1]:$PORT/scene/" "$manage")
    set -l left (string repeat -n (math (string length -V "$names[1]") + 2) ─)
    set -l right (string repeat -n (math (string length -V "$addresses[1]") + 2) ─)
    echo "┌$left┬$right┐"
    echo "│ $names[1] │ $addresses[1] │"
    echo "├$left┼$right┤"
    for i in (seq 2 (count $names))
        echo "│ $names[$i] │ $addresses[$i] │"
    end
    echo "└$left┴$right┘"
    set -q owned[1]; or return 0

    if isatty stdin
        while command kill -0 $owned 2>/dev/null
            command bash -c 'IFS= read -rsn1 -t 0.25 key; rc=$?; [[ $key == [qQ] || $rc == 1 ]]'
            and begin
                __run_grist_stop
                break
            end
        end
    end
    while command kill -0 $owned 2>/dev/null
        sleep 0.5
    end
    functions -e __run_grist_stop
end
