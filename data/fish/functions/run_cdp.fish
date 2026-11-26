function run_cdp --description 'Start the shared CDP browser and relay daemon, then run relay requests typed at the prompt'
    argparse 'p/port=' 'd/data-dir=' 'b/browser=' 'e/extension=' 'u/url=' 'replace' 'detach' 'headless' 'no-extension' 'h/help' -- $argv
    or return 2
    if set -q _flag_help
        echo 'Usage: run_cdp [-p PORT] [-d DATA_DIR] [-b BROWSER] [-e EXTENSION_DIR[,DIR]] [-u URL] [--detach] [--replace] [--headless] [--no-extension]'
        echo '  Starts the shared :9222 browser and the resident relay daemon, then reads requests from the prompt.'
        echo '  --detach : start both and return without the prompt.'
        __run_cdp_help
        return 0
    end
    if not command -q node
        echo 'run_cdp: node is required' >&2
        return 127
    end

    set -l script /home/tree/ai/skills/access-stagehand/scripts/stagehand.mjs
    set -l options browser
    if set -q _flag_port
        set -a options --port $_flag_port
    end
    if set -q _flag_data_dir
        set -a options --data-dir $_flag_data_dir
    end
    if set -q _flag_browser
        set -a options --browser $_flag_browser
    end
    if set -q _flag_extension
        for spec in $_flag_extension
            set -a options --extension $spec
        end
    end
    if set -q _flag_url
        set -a options --url $_flag_url
    end
    for flag in replace headless no-extension
        if set -q _flag_$flag
            set -a options --$flag
        end
    end

    # 1. 공용 브라우저(:9222)를 띄우거나 이미 떠 있으면 붙는다.
    command node $script $options
    or begin
        echo 'run_cdp: browser start failed' >&2
        return 1
    end

    # 2. 상주 중계 데몬을 띄운다(이미 떠 있으면 재사용). ready=true면 브라우저까지 연결된 상태다.
    command node $script serve --detach
    or begin
        echo 'run_cdp: relay daemon start failed (see /tmp/stagehand-relay.log)' >&2
        return 1
    end
    if set -q _flag_detach
        return 0
    end

    # 3. 프롬프트에서 요청을 읽어 중계 데몬에 보내고 결과 한 줄을 보여 준다.
    function __run_cdp_stop_on_signal --on-signal INT --on-signal HUP --on-signal TERM --on-event fish_exit
        __run_cdp_stop
    end
    echo 'CDP relay is running. Type a request (JSON or shorthand), "help" for the list, q to stop.'
    while read -P 'cdp> ' -l line
        set line (string trim -- $line)
        test -z "$line"; and continue
        switch $line
            case q quit exit
                break
            case help '?'
                __run_cdp_help
                continue
        end
        set -l request (__run_cdp_request $line)
        or begin
            echo "run_cdp: unknown request: $line (type help)" >&2
            continue
        end
        command node $script relay $request
    end
    functions --erase __run_cdp_stop_on_signal
    __run_cdp_stop
    echo 'CDP relay stopped. The shared browser stays open.'
end

function __run_cdp_help
    echo 'Requests (shorthand; quote a selector that has spaces, e.g. "#host >> #key"):'
    echo '  open URL [EXT_DIR,EXT_DIR]      load the page (and extensions) in the relay tab'
    echo '  click SELECTOR'
    echo '  type SELECTOR TEXT...           real key events'
    echo '  read SELECTOR [FIELD]           default FIELD=value'
    echo '  wait SELECTOR [MS]'
    echo '  shot PATH                       screenshot to PATH'
    echo '  storage EXT_ID KEY[,KEY]        chrome.storage.local of the extension'
    echo '  eval EXPR...                    JavaScript in the page'
    echo '  {"op":"...",...}                raw relay JSON'
    echo '  q                               stop the relay daemon and exit'
end

function __run_cdp_json_string --argument-names value
    set value (string replace -a '\\' '\\\\' -- $value)
    set value (string replace -a '"' '\\"' -- $value)
    printf '"%s"' $value
end

function __run_cdp_json_list --description 'comma list -> JSON array'
    set -l items
    for item in (string split ',' -- $argv[1])
        test -n "$item"; and set -a items (__run_cdp_json_string $item)
    end
    printf '[%s]' (string join ',' -- $items)
end

function __run_cdp_request --description 'shorthand line -> relay JSON (stdout); returns 1 when unknown'
    set -l line (string join ' ' -- $argv)
    if string match -q '{*' -- $line
        echo $line
        return 0
    end
    # fish 토크나이저가 `#`을 주석으로 보므로 잠시 바꿔 두었다가 되돌린다.
    set -l ph (printf '\ue000')
    echo (string replace -a '#' $ph -- $line) | read -t -la p
    or return 1
    set p (string replace -a $ph '#' -- $p)
    set -l op $p[1]
    set -l n (count $p)
    switch $op
        case open
            test $n -ge 2; or return 1
            if test $n -ge 3
                printf '{"op":"open","url":%s,"extensions":%s}' (__run_cdp_json_string $p[2]) (__run_cdp_json_list $p[3])
            else
                printf '{"op":"open","url":%s}' (__run_cdp_json_string $p[2])
            end
        case click
            test $n -ge 2; or return 1
            printf '{"op":"click","selector":%s}' (__run_cdp_json_string $p[2])
        case type
            test $n -ge 3; or return 1
            printf '{"op":"type","selector":%s,"text":%s}' (__run_cdp_json_string $p[2]) (__run_cdp_json_string (string join ' ' -- $p[3..]))
        case read
            test $n -ge 2; or return 1
            set -l field value
            test $n -ge 3; and set field $p[3]
            printf '{"op":"read","selector":%s,"field":%s}' (__run_cdp_json_string $p[2]) (__run_cdp_json_string $field)
        case wait
            test $n -ge 2; or return 1
            if test $n -ge 3
                printf '{"op":"wait","selector":%s,"ms":%s}' (__run_cdp_json_string $p[2]) $p[3]
            else
                printf '{"op":"wait","selector":%s}' (__run_cdp_json_string $p[2])
            end
        case shot screenshot
            test $n -ge 2; or return 1
            printf '{"op":"screenshot","path":%s}' (__run_cdp_json_string $p[2])
        case storage
            test $n -ge 3; or return 1
            printf '{"op":"storage","extensionId":%s,"keys":%s}' (__run_cdp_json_string $p[2]) (__run_cdp_json_list $p[3])
        case eval
            test $n -ge 2; or return 1
            # 식은 따옴표를 그대로 살리기 위해 토큰이 아니라 원문 나머지를 쓴다.
            printf '{"op":"eval","expr":%s}' (__run_cdp_json_string (string replace -r '^eval\s+' '' -- $line))
        case '*'
            return 1
    end
    echo
end

function __run_cdp_stop --description 'stop the resident relay daemon started for run_cdp'
    set -l pids (command pgrep -f -- 'access-stagehand/scripts/stagehand.mjs serve')
    test (count $pids) -eq 0; and return 0
    command kill -TERM $pids 2>/dev/null
    for i in (seq 30)
        command pgrep -f -- 'access-stagehand/scripts/stagehand.mjs serve' >/dev/null; or break
        command sleep 0.1
    end
    command kill -KILL $pids 2>/dev/null
    command rm -f /tmp/access-stagehand-locks/relay.sock
end
