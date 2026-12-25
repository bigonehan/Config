#!/usr/bin/env bash
# Config/data → 기기 설정 동기화. 기본은 확인만, --apply일 때만 바꾼다.
#   1. links.tsv 항목을 HOME 아래에 링크 (기존 실제 파일·폴더는 <경로>.bak-<날짜>로 옮김)
#   2. manage_work: 없으면 clone·있으면 pull, mw 연결, AI 전역 규칙·Skill·hook 동기화 (mw mission end system sync_global_rule)
#   3. zellij: 권한 캐시 연결, 플러그인 zellij 버전 확인, bridge_zellij CLI 설치·권한 허용
#   4. git hook: core.hooksPath=hooks → git pull 뒤 자동으로 sync.sh --apply
# 사용: ./sync.sh [--apply] [--hook]   (새 기기: git clone 후 ./sync.sh --apply 한 번)
set -u
cd "$(dirname "$(readlink -f "$0")")" || exit 1
CONFIG=$PWD
apply=0; quiet=0
for arg in "$@"; do
  case $arg in
    --apply) apply=1 ;;
    --hook) apply=1; quiet=1 ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "알 수 없는 인자: $arg" >&2; exit 2 ;;
  esac
done
stamp=$(date +%y%m%d-%H%M%S)
changes=0; problems=0
say() { echo "$@"; }
note() { [ $quiet = 1 ] || echo "$@"; }
todo() { changes=$((changes + 1)); if [ $apply = 1 ]; then say "적용: $*"; else say "예정: $*"; fi; }
warn() { problems=$((problems + 1)); say "확인 필요: $*"; }

# 1. 링크
while IFS=$'\t' read -r src dst; do
  case $src in ''|'#'*) continue ;; esac
  from=$CONFIG/$src; to=$HOME/$dst
  if [ ! -e "$from" ]; then warn "Config에 없음: $src"; continue; fi
  if [ -L "$to" ] && [ "$(readlink -f "$to")" = "$(readlink -f "$from")" ]; then note "유지: ~/$dst"; continue; fi
  if [ -e "$to" ] || [ -L "$to" ]; then
    if [ -d "$to" ] && [ -d "$from" ] && ! [ -L "$to" ]; then
      diff=$(diff -rq "$from" "$to" 2>/dev/null | wc -l)
    else
      diff=$(diff -q "$from" "$to" >/dev/null 2>&1 && echo 0 || echo 1)
    fi
    todo "~/$dst → $src 링크 (기존은 ~/$dst.bak-$stamp, 다른 항목 $diff개)"
    [ $apply = 1 ] && mv "$to" "$to.bak-$stamp"
  else
    todo "~/$dst → $src 링크 (새로)"
  fi
  [ $apply = 1 ] && mkdir -p "$(dirname "$to")" && ln -sfn "$from" "$to"
done < "$CONFIG/links.tsv"

# 2. manage_work: 없으면 clone, 변경 없으면 pull, 그 뒤 mw 연결·전역 규칙 동기화
MW=$HOME/manage_work
# Config를 받은 주소·인증 방식 그대로 같은 계정의 manage_work를 받는다.
MW_REPO=${MW_REPO:-$(git -C "$CONFIG" remote get-url origin | sed 's#/Config\(\.git\)\{0,1\}$#/manage_work.git#; s#:Config\(\.git\)\{0,1\}$#:manage_work.git#')}
if [ "${CONFIG_SKIP_MANAGE_WORK_UPDATE:-0}" = 1 ]; then
  note "manage_work 저장소 갱신을 건너뜀"
elif [ ! -d "$MW/.git" ]; then
  todo "manage_work clone → ~/manage_work"
  [ $apply = 1 ] && { git clone -q -b "${MW_BRANCH:-main}" "$MW_REPO" "$MW" || warn "manage_work clone 실패"; }
elif [ -n "$(git -C "$MW" status --porcelain --untracked-files=no)" ]; then
  note "manage_work 작업 중 변경 있음 → pull 건너뜀"
else
  git -C "$MW" fetch -q 2>/dev/null
  if [ -n "$(git -C "$MW" rev-list HEAD..@{u} 2>/dev/null | head -1)" ]; then
    todo "manage_work pull (fast-forward)"
    [ $apply = 1 ] && { git -C "$MW" pull -q --ff-only || warn "manage_work pull 실패"; }
  fi
fi
mw_src=$HOME/manage_work/scripts/mw
if [ -x "$mw_src" ]; then
  if [ "$(readlink -f "$HOME/.local/bin/mw" 2>/dev/null)" != "$mw_src" ]; then
    todo "~/.local/bin/mw → manage_work/scripts/mw 링크"
    [ $apply = 1 ] && mkdir -p "$HOME/.local/bin" && ln -sfn "$mw_src" "$HOME/.local/bin/mw"
  fi
  if [ $apply = 1 ]; then
    "$mw_src" mission end system sync_global_rule --root "$HOME/manage_work" --home "$HOME" >/dev/null || warn "mw mission end system sync_global_rule 실패"
    note "전역 규칙 동기화: mw mission end system sync_global_rule"
  else
    out=$("$mw_src" mission end system sync_global_rule --root "$HOME/manage_work" --home "$HOME" --dry_run 2>&1 | grep -o '"out_of_sync": *[0-9]*' | grep -o '[0-9]*$')
    if [ "${out:-x}" = 0 ]; then note "유지: 전역 규칙·Skill·hook"; else todo "전역 규칙·Skill·hook 동기화 (mw mission end system sync_global_rule, 다른 항목 ${out:-?}개)"; fi
  fi
else
  note "manage_work 없음 → 전역 규칙 동기화 건너뜀"
fi

# 3. zellij (manage_work 플러그인 소스로 bridge_zellij 빌드)
if command -v zellij >/dev/null; then
  if [ $apply = 1 ]; then sh "$CONFIG/data/zellij/link_permissions.sh"
  else
    perm=${XDG_CACHE_HOME:-$HOME/.cache}/zellij/permissions.kdl
    [ "$(readlink "$perm" 2>/dev/null)" = "$HOME/.config/zellij/permissions.kdl" ] || todo "zellij 권한 캐시 연결 (link_permissions.sh)"
  fi
  have=$(zellij --version | awk '{print $2}')
  plugin=$HOME/manage_work/tools/plugin/zellij_manage_work
  want=$(awk '/^name = "zellij-tile"$/ { getline; gsub(/[^0-9.]/, ""); print; exit }' "$plugin/Cargo.lock" 2>/dev/null)
  # 플러그인 API는 0.x.y의 x까지 같으면 호환 → 패치 버전 차이는 무시
  [ -n "$want" ] && [ "${have%.*}" != "${want%.*}" ] && warn "zellij $have, 플러그인은 $want용 → zellij를 ${want%.*}.x로 맞추기"
  if [ -d "$plugin" ]; then
    bin=$HOME/.local/bin/bridge_zellij
    if [ ! -x "$bin" ] || [ -n "$(find "$plugin/src" "$plugin/Cargo.toml" "$plugin/Cargo.lock" "$plugin/host/src" "$plugin/host/Cargo.toml" -newer "$bin" 2>/dev/null | head -1)" ]; then
      todo "bridge_zellij CLI 빌드 → ~/.local/bin/bridge_zellij"
      if [ $apply = 1 ]; then
        if command -v cargo >/dev/null && (cd "$plugin" && cargo build --release --target-dir "$plugin/target" --bin bridge_zellij -q); then
          if ! { mkdir -p "$(dirname "$bin")" && install -m 755 "$plugin/target/release/bridge_zellij" "$bin"; }; then
            warn "bridge_zellij 설치 실패 ($bin)"
          else
            # stage_bar 플러그인 권한을 미리 허용해 첫 실행 질문을 없앤다.
            "$bin" ensure-permissions || warn "bridge_zellij ensure-permissions 실패"
          fi
        else warn "bridge_zellij 빌드 실패 (cargo 확인)"; fi
      fi
    else
      # stage_bar 플러그인 권한을 미리 허용해 첫 실행 질문을 없앤다.
      [ $apply = 1 ] && [ -x "$bin" ] && { "$bin" ensure-permissions || warn "bridge_zellij ensure-permissions 실패"; }
    fi
  fi
fi

# 4. git hook
if [ "$(git -C "$CONFIG" config core.hooksPath)" != hooks ]; then
  todo "git pull 뒤 자동 동기화 (core.hooksPath=hooks)"
  [ $apply = 1 ] && git -C "$CONFIG" config core.hooksPath hooks
fi

if [ $apply = 1 ]; then note "완료: 적용 $changes개, 확인 필요 $problems개"
else say "확인만 함: 예정 $changes개, 확인 필요 $problems개 → 적용은 ./sync.sh --apply"; fi
[ $problems = 0 ]
