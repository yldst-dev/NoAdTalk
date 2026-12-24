#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Scripts/patch.sh

# macOS의 Bash 3.2는 set -e로도 단독 [[ ... ]] 실패를 무시한다.
fail() {
    printf '검사 실패 (test.sh %s행): %s\n' "${BASH_LINENO[0]}" "${1:-기댓값과 다릅니다.}" >&2
    exit 1
}

test_dir="$(mktemp -d "${TMPDIR:-/tmp}/no-ad-talk-test.XXXXXXXX")"
trap 'rm -rf -- "$test_dir"' EXIT
app="$(find_app)"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")"
PATCHED_SHA=""
for original in "$app/Contents/Resources/FSMainViewController.nib" "$(backup_root)/FSMainViewController.nib"; do
    [[ -f "$original" ]] || continue
    original_sha="$(digest "$original")"
    case "$original_sha" in
        "$ORIGINAL_SHA") # 26.9.0
            PATCHED_SHA="d71a99a9b6ea0a825c6b01a3e12557d9386c3c6b7cba71e5bea92f2d3a4a5651"; break ;;
        "06bc6a9d67960a1933b6098094c39b56596e3c41afe41531bb50c03d1ee1eabe") # 26.11.0
            PATCHED_SHA="56b52a53e3552e322b0383bb7fb27f21a4626cd8ea53cb76a8ad71f1bdaa2c0f"; break ;;
    esac
done
[[ -n "$PATCHED_SHA" ]] || fail "${version}-${build}의 원본 화면 파일을 찾지 못했거나 회귀 검사 기준에 없는 버전입니다."

patch_nib "$original" "$test_dir/patched.nib"
[[ "$(digest "$test_dir/patched.nib")" == "$PATCHED_SHA" ]] || fail
printf 'invalid\n' > "$test_dir/invalid.nib"
printf 'unchanged\n' > "$test_dir/untouched.nib"
if patch_nib "$test_dir/invalid.nib" "$test_dir/untouched.nib"; then exit 1; fi
[[ "$(cat "$test_dir/untouched.nib")" == 'unchanged' ]] || fail

cp "$original" "$test_dir/swap.nib"
chmod 640 "$test_dir/swap.nib"
if replace_nib "$test_dir/invalid.nib" "$test_dir/swap.nib" "$original_sha" "$PATCHED_SHA"; then exit 1; fi
[[ "$(digest "$test_dir/swap.nib")" == "$original_sha" ]] || fail
if compgen -G "$test_dir/.no-ad-talk.*" >/dev/null; then exit 1; fi
replace_nib "$test_dir/patched.nib" "$test_dir/swap.nib" "$original_sha" "$PATCHED_SHA"
[[ "$(/usr/bin/stat -f '%Lp' "$test_dir/swap.nib")" == '640' ]] || fail
if replace_nib "$original" "$test_dir/swap.nib" "$original_sha" "$original_sha"; then exit 1; fi
[[ "$(digest "$test_dir/swap.nib")" == "$PATCHED_SHA" ]] || fail
replace_nib "$original" "$test_dir/swap.nib" "$PATCHED_SHA" "$original_sha"
[[ "$(digest "$test_dir/swap.nib")" == "$original_sha" ]] || fail

/usr/bin/python3 -B tests/test_nib.py "$original" "$test_dir/relocated.nib"

for fixture in original patched relocated; do
    mkdir -p "$test_dir/$fixture.app/Contents/Resources"
    cp "$app/Contents/Info.plist" "$test_dir/$fixture.app/Contents/Info.plist"
done
cp "$original" "$test_dir/original.app/Contents/Resources/FSMainViewController.nib"
cp "$test_dir/patched.nib" "$test_dir/patched.app/Contents/Resources/FSMainViewController.nib"
cp "$test_dir/relocated.nib" "$test_dir/relocated.app/Contents/Resources/FSMainViewController.nib"
/usr/bin/clang -fobjc-arc -Werror -framework Cocoa tests/nib_probe.m -o "$test_dir/nib_probe"
original_layout="$("$test_dir/nib_probe" "$test_dir/original.app" 2>"$test_dir/original.log")" || { cat "$test_dir/original.log" >&2; exit 1; }
patched_layout="$("$test_dir/nib_probe" "$test_dir/patched.app" 2>"$test_dir/patched.log")" || { cat "$test_dir/patched.log" >&2; exit 1; }
[[ "$original_layout" == '100 1 0 487 100 1' ]] || fail
[[ "$patched_layout" == '0 0 1 588 0 0' ]] || fail
[[ "$("$test_dir/nib_probe" "$test_dir/relocated.app" 2>"$test_dir/relocated.log")" == "$patched_layout" ]] || fail

fixture="$test_dir/KakaoTalk.app"
cp -cR "$app" "$fixture"
cp "$original" "$fixture/Contents/Resources/FSMainViewController.nib"
/usr/bin/codesign --verify --strict --deep "$fixture"
for denied_action in apply restore; do
    if [[ "$denied_action" == restore ]]; then cp "$test_dir/patched.nib" "$fixture/Contents/Resources/FSMainViewController.nib"; fi
    mkdir -p "$test_dir/denied-backup"
    cp "$original" "$test_dir/denied-backup/FSMainViewController.nib"
    before_denial="$(digest "$fixture/Contents/Resources/FSMainViewController.nib")"
    if (
        find_app() { printf '%s\n' "$fixture"; }
        backup_root() { printf '%s\n' "$test_dir/denied-backup"; }
        privileged() { printf 'mktemp: Operation not permitted\n' >&2; return 1; }
        kakao_running() { touch "$test_dir/unexpected-running-check"; return 1; }
        quit_app() { touch "$test_dir/unexpected-quit"; }
        main "$denied_action"
    ) 2>"$test_dir/permission.log"; then exit 1; else [[ "$?" == 77 ]] || fail; fi
    [[ ! -e "$test_dir/unexpected-running-check" && ! -e "$test_dir/unexpected-quit" ]] || fail
    [[ "$(digest "$fixture/Contents/Resources/FSMainViewController.nib")" == "$before_denial" ]] || fail
    /usr/bin/grep -q '앱 관리' "$test_dir/permission.log"
done
cp "$original" "$fixture/Contents/Resources/FSMainViewController.nib"
(
    find_app() { printf '%s\n' "$fixture"; }
    backup_root() { printf '%s\n' "$test_dir/backup"; }
    kakao_running() { return 1; }
    quit_app() { was_running=0; }
    main apply
)
[[ "$(digest "$fixture/Contents/Resources/FSMainViewController.nib")" == "$PATCHED_SHA" ]] || fail
[[ "$(digest "$test_dir/backup/FSMainViewController.nib")" == "$original_sha" ]] || fail
if /usr/bin/codesign --verify --strict --deep "$fixture" >/dev/null 2>&1; then exit 1; fi
(
    find_app() { printf '%s\n' "$fixture"; }
    backup_root() { printf '%s\n' "$test_dir/backup"; }
    main apply
)
(
    find_app() { printf '%s\n' "$fixture"; }
    backup_root() { printf '%s\n' "$test_dir/backup"; }
    kakao_running() { return 1; }
    quit_app() { was_running=0; }
    main restore
)
[[ "$(digest "$fixture/Contents/Resources/FSMainViewController.nib")" == "$original_sha" ]] || fail
/usr/bin/codesign --verify --strict --deep "$fixture"
(
    find_app() { printf '%s\n' "$fixture"; }
    backup_root() { printf '%s\n' "$test_dir/backup"; }
    main restore
)
printf 'invalid\n' > "$test_dir/backup/FSMainViewController.nib"
if (
    find_app() { printf '%s\n' "$fixture"; }
    backup_root() { printf '%s\n' "$test_dir/backup"; }
    main apply
) 2>"$test_dir/invalid-backup.log"; then exit 1; fi
[[ "$(digest "$fixture/Contents/Resources/FSMainViewController.nib")" == "$original_sha" ]] || fail
/usr/bin/codesign --verify --strict --deep "$fixture"
cp "$original" "$test_dir/backup/FSMainViewController.nib"
if (
    find_app() { printf '%s\n' "$fixture"; }
    backup_root() { printf '%s\n' "$test_dir/backup"; }
    kakao_running() { return 1; }
    quit_app() { was_running=1; }
    launch_app() { return 1; }
    open_app() { return 0; }
    main apply
) 2>"$test_dir/rollback.log"; then exit 1; fi
[[ "$(digest "$fixture/Contents/Resources/FSMainViewController.nib")" == "$original_sha" ]] || fail
/usr/bin/codesign --verify --strict --deep "$fixture"
/usr/bin/grep -q '원본을 복구했습니다' "$test_dir/rollback.log"
# 이전 고정 위치 패치는 26.9.0 화면 파일에서만 만들 수 있다.
if [[ "$original_sha" == "$ORIGINAL_SHA" ]]; then
    /bin/dd if="$test_dir/patched.nib" of="$test_dir/legacy.nib" bs=1 count=4692 2>/dev/null
    printf '\012\023\000\000\000' >> "$test_dir/legacy.nib"
    /bin/dd if="$test_dir/patched.nib" bs=1 skip=4693 2>/dev/null >> "$test_dir/legacy.nib"
    printf '\360\117\000\000' | /bin/dd of="$test_dir/legacy.nib" bs=1 seek=46 conv=notrunc 2>/dev/null
    [[ "$(digest "$test_dir/legacy.nib")" == "$LEGACY_SHA" ]] || fail
    cp "$test_dir/legacy.nib" "$fixture/Contents/Resources/FSMainViewController.nib"
    (
        find_app() { printf '%s\n' "$fixture"; }
        backup_root() { printf '%s\n' "$test_dir/backup"; }
        kakao_running() { return 1; }
        quit_app() { was_running=0; }
        main apply
    )
    [[ "$(digest "$fixture/Contents/Resources/FSMainViewController.nib")" == "$PATCHED_SHA" ]] || fail
    [[ "$(digest "$test_dir/backup/FSMainViewController.nib")" == "$original_sha" ]] || fail
    cp "$test_dir/legacy.nib" "$fixture/Contents/Resources/FSMainViewController.nib"
    (
        find_app() { printf '%s\n' "$fixture"; }
        backup_root() { printf '%s\n' "$test_dir/backup"; }
        kakao_running() { return 1; }
        quit_app() { was_running=0; }
        main restore
    )
    /usr/bin/codesign --verify --strict --deep "$fixture"
fi
/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 27.1.0' "$fixture/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleVersion 3000' "$fixture/Contents/Info.plist"
(
    find_app() { printf '%s\n' "$fixture"; }
    backup_root() { printf '%s\n' "$test_dir/versions/$version-$build"; }
    verify_signature() { return 0; }
    kakao_running() { return 1; }
    quit_app() { was_running=0; }
    (main check)
    [[ ! -d "$test_dir/versions" ]] || fail
    (main apply)
    [[ -f "$test_dir/versions/27.1.0-3000/FSMainViewController.nib" ]] || fail
    if (main check); then exit 1; else [[ "$?" == 3 ]] || fail; fi
    (main restore)
)
[[ "$(digest "$fixture/Contents/Resources/FSMainViewController.nib")" == "$original_sha" ]] || fail
/usr/bin/python3 -B tests/test_automation.py
/usr/bin/python3 -B tests/test_manage.py
printf '검사 통과\n'
