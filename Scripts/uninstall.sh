#!/bin/zsh
set -euo pipefail

script_directory="${0:A:h}"
user_home="${HOME:A}"
destination_app="/Applications/LidAwake.app"
bundled_app="${script_directory:h:h}"
launch_agent_plist="$user_home/Library/LaunchAgents/com.kafeifei.LidAwake.menu.plist"
launch_agent_label="com.kafeifei.LidAwake.menu"
user_domain="gui/$(/usr/bin/id -u)"
configuration_file="$user_home/Library/Application Support/LidAwake/config.json"
configuration_directory="${configuration_file:h}"

if [[ -f "$bundled_app/Contents/Info.plist" ]] && \
   [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundled_app/Contents/Info.plist" 2>/dev/null || true)" == "com.kafeifei.LidAwake" ]]; then
    destination_app="$bundled_app"
fi

if [[ -d "$destination_app" ]]; then
    bundle_identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$destination_app/Contents/Info.plist" 2>/dev/null || true)"
    if [[ "${destination_app:t}" != "LidAwake.app" || "$bundle_identifier" != "com.kafeifei.LidAwake" ]]; then
        print -u2 "拒绝删除无法验证的应用：$destination_app"
        exit 1
    fi
fi

app_executable="$destination_app/Contents/MacOS/LidAwake"
login_item_unregistered=false
if [[ -x "$app_executable" ]]; then
    if "$app_executable" --unregister-login-item >/dev/null 2>&1; then
        login_item_unregistered=true
    else
        print -u2 "警告：无法取消系统登录项，将继续卸载其余组件。"
    fi
fi

# 当前用户无权删除应用本体时（例如 /Applications 只对管理员可写），
# 交给同一次管理员授权的特权步骤一并删除。
typeset -a privileged_arguments
privileged_arguments=()
if [[ -d "$destination_app" ]] && { [[ ! -w "${destination_app:h}" ]] || [[ ! -w "$destination_app" ]]; }; then
    privileged_arguments=("$destination_app")
fi

# 管理员授权必须先成功，之后才退出应用、删除文件。授权被取消时后台服务仍在控制睡眠，
# 所以要把登录项放回去并保留应用，不能留下一个没有界面可管的后台服务。
# LIDAWAKE_PRIVILEGED_RUNNER 只供 Scripts/test-uninstall.sh 替换授权步骤。
privileged_runner="${LIDAWAKE_PRIVILEGED_RUNNER:-/usr/bin/osascript}"
if ! "$privileged_runner" "$script_directory/uninstall-privileged.applescript" "${privileged_arguments[@]}"; then
    if [[ "$login_item_unregistered" == true ]]; then
        "$app_executable" --register-login-item >/dev/null 2>&1 || \
            print -u2 "警告：无法恢复系统登录项，请重新打开 lidawake。"
    fi
    print -u2 "未获得管理员授权，卸载已取消：后台服务和应用保持原状。"
    exit 1
fi

# 菜单里的“卸载 lidawake…”会在应用仍在运行时启动本脚本，所以让它退出；
# 应用本体此时可能已被特权步骤删除，因此只按进程的可执行路径匹配。
for process_pid in ${(@f)"$(/usr/bin/pgrep -x LidAwake 2>/dev/null || true)"}; do
    [[ -n "$process_pid" ]] || continue
    running_command="$(/bin/ps -ww -p "$process_pid" -o command= 2>/dev/null || true)"
    if [[ "$running_command" == "$app_executable" ]]; then
        /bin/kill -TERM "$process_pid" >/dev/null 2>&1 || true
    fi
done

/bin/launchctl bootout "$user_domain/$launch_agent_label" >/dev/null 2>&1 || true
/bin/rm -f "$launch_agent_plist"
/bin/rm -f "$configuration_file"
/bin/rmdir "$configuration_directory" >/dev/null 2>&1 || true

if [[ -d "$destination_app" ]]; then
    /bin/rm -rf "$destination_app"
fi

print "lidawake 已卸载，并已恢复正常睡眠设置。"
