#!/bin/sh
# zellij 플러그인 권한을 기기마다 묻지 않게 캐시 permissions.kdl을 Config의 permissions.kdl에 연결한다.
# zellij는 새 권한을 저장할 때 링크를 일반 파일로 바꾸므로, 다시 실행하면 새 항목을 Config에 합치고 다시 연결한다.
# 새 기기: ~/.config/zellij -> ~/Config/data/zellij 연결 후 실행. 바뀐 게 없으면 출력 없음.
src="$HOME/.config/zellij/permissions.kdl"
dst="${XDG_CACHE_HOME:-$HOME/.cache}/zellij/permissions.kdl"
[ -f "$src" ] || exit 0
[ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ] && exit 0
mkdir -p "$(dirname "$dst")" || exit 1
if [ -f "$dst" ] && ! [ -L "$dst" ]; then
  # 캐시(zellij가 새로 쓴 쪽)를 우선하고, 캐시에 없는 Config 항목만 뒤에 붙인다.
  tmp="$src.tmp.$$"
  { cat "$dst"; awk 'NR==FNR { if ($0 ~ /^"/) seen[$1]=1; next }
       /^"/ { keep = !($1 in seen) } keep { print }' "$dst" "$src"; } > "$tmp" && mv "$tmp" "$src" || exit 1
  mv "$dst" "$dst.bak"
fi
ln -sfn "$src" "$dst" && echo "zellij 권한 연결: $dst -> $src"
