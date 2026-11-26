# Zellij 안에서 셸 시작·폴더 이동 때 폴더 이름 신호만 남긴다. 탭 이름은 zellij_stage_bar plugin이 이 셸의 탭에만 적용한다.
if status is-interactive; and set -q ZELLIJ; and set -q ZELLIJ_PANE_ID; and set -q ZELLIJ_SESSION_NAME; and not set -q T26_ROLE; and not set -q TMUX
    function __zellij_tab_name --on-variable PWD
        set -q T26_ROLE; or set -q TMUX; and return
        set -l name (basename $PWD)
        mkdir -p ~/.config/zellij/state/tab-name; and echo $name > ~/.config/zellij/state/tab-name/$ZELLIJ_SESSION_NAME.$ZELLIJ_PANE_ID
        if test -d ~/manage_work/.ai
            mkdir -p ~/manage_work/.ai/gate/tab-name; and echo $name > ~/manage_work/.ai/gate/tab-name/$ZELLIJ_SESSION_NAME.$ZELLIJ_PANE_ID
        end
    end
    __zellij_tab_name
end
