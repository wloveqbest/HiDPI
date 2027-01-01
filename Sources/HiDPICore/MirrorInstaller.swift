#if os(macOS) && !HIDPI_OFFLINE
import Foundation

/// 授权安装与面板状态查询分开。只生成预定义操作，避免将系统输出、权限记录或旧安装内容作为命令执行。
extension MirrorRegistration {
  // 隔离测试沿用相同的文件操作，跳过 launchctl 调用和授权助手执行。
  private var serviceCommands: String {
    #if HIDPI_INSTALL_TEST
    return """
    loaded() { return 1; }
    start_job() { :; }
    stop_job() { :; }
    retry_job() { :; }
    restore_access() { :; }
    """
    #else
    return """
    service='system/\(Self.wallpaperLabel)'
    loaded() {
      # A missing plist can leave the job loaded. Verify the system job,
      # launch path and all arguments before bootout or kickstart.
      if report=$(LC_ALL=C /bin/launchctl print "$service" 2>&1); then
        [ -n "$account" ] || exit 73
        printf '%s\\n' "$report" | /usr/bin/awk -v w="$wall" -v h="$helper" -v a="$account" '
          { sub(/^[[:space:]]+/, "") }
          $0 == "path = " w { path++ }
          $0 == "program = " h { program++ }
          $0 == "arguments = {" { args++; n = NR }
          n && NR == n+1 && $0 == h { bin++ }
          n && NR == n+2 && $0 == "--wallpaper" { flag++ }
          n && NR == n+3 && $0 == a { owner++ }
          n && NR == n+4 && $0 == "}" { endargs++ }
          END { exit !(path == 1 && program == 1 && args == 1 && bin == 1 &&
                      flag == 1 && owner == 1 && endargs == 1) }' || exit 73
        return 0
      else
        rc=$?
        if [ "$rc" = 113 ]; then return 1; fi
        case "$report" in *"Could not find service"*) return 1 ;; esac
        exit 76
      fi
    }
    start_job() {
      /bin/launchctl bootstrap system "$wall" || return 1
      loaded
    }
    stop_job() {
      /bin/launchctl bootout "$service" || return 1
      n=0
      while loaded; do
        n=$((n + 1))
        [ "$n" -lt 30 ] || return 1
        /bin/sleep 0.1
      done
    }
    restore_access() {
      [ -f "$lock/tool" ] && "$lock/tool" --wallpaper-remove "$account"
    }
    retry_job() { /bin/launchctl kickstart "$service"; }
    """
    #endif
  }

  /// 先安装助手再部署任务。登录窗口可能早于镜像启动读取壁纸，因此由独立任务提前检查读取权限。
  func command(installing payload: Data?, replacing previous: String? = nil,
               cleanupHelper: Data? = nil) throws -> String {
    guard !requiresAccount || account != nil else { throw MirrorError.account }
    if let previous {
      guard payload != nil, previous.count == 64, previous.allSatisfy({ $0.isASCII && $0.isHexDigit })
      else { throw MirrorError.conflict }
    }
    guard library.path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._-".contains($0)) })
    else { throw MirrorError.conflict }
    let image = payload ?? cleanupHelper
    if let image, !Self.helperSize.contains(image.count) { throw MirrorError.package }
    let stageTool = image.map { data in
      """
      printf %s '\(data.base64EncodedString())' | /usr/bin/base64 -D > "$lock/tool"
      /bin/chmod 755 "$lock/tool"
      check "$lock/tool" 755
      verify "$lock/tool"
      """
    } ?? ""
    let shell = """
    set -eu
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    export PATH
    umask 022
    uid='\(owner)'
    [ "$(/usr/bin/id -u)" = "$uid" ] || exit 71
    for dir in '\(library.path)' '\(agents.path)' '\(tools.path)' '\(daemons.path)'; do
      [ ! -L "$dir" ] || exit 71
      [ -e "$dir" ] || /bin/mkdir -m 755 "$dir"
      [ -d "$dir" ] && [ "$(/usr/bin/stat -f '%u:%Lp' "$dir")" = "$uid:755" ] || exit 71
    done
    agent='\(agent.path)'
    helper='\(binary.path)'
    wall='\(wallpaperAgent.path)'
    account='\(account?.uuidString ?? "")'
    receiptPrefix='\(database.path)/\(Self.wallpaperLabel).'
    # An earlier account's receipt may outlive both plists. Do not claim
    # another user's repair or discard their only uninstall mechanism.
    for receipt in "$receiptPrefix"????????-????-????-????-????????????; do
      if [ -e "$receipt" ] || [ -L "$receipt" ]; then
        [ "$receipt" = "$receiptPrefix$account" ] || exit 73
      fi
    done
    lock="$helper.lock"
    check() {
      [ ! -L "$1" ] && [ -f "$1" ] &&
        [ "$(/usr/bin/stat -f '%u:%Lp:%l' "$1")" = "$uid:$2:1" ] || exit 71
    }
    verify() {
      /usr/bin/codesign --verify --strict -R='identifier "\(Self.label)"' "$1" || exit 73
    }
    \(serviceCommands)
    wasLoaded=0
    if loaded; then wasLoaded=1; fi
    # The advisory lock is held by this shell. The directory is a journal,
    # never a mutex. Only a journal from this account can be resumed.
    [ ! -L "$lock" ] || exit 72
    if [ -e "$lock" ]; then
      [ -d "$lock" ] && [ "$(/usr/bin/stat -f '%u:%Lp' "$lock")" = "$uid:700" ] || exit 72
      # The named, private directory can be empty if the previous shell
      # stopped between mkdir and owner creation, or during final cleanup.
      # Reuse only an empty directory under the verified, locked parent.
      if [ ! -e "$lock/owner" ] && [ ! -L "$lock/owner" ]; then
        entries=$(/bin/ls -A "$lock") || exit 72
        [ -z "$entries" ] || exit 72
        (umask 077; printf '%s' "HiDPI-I1-$account" > "$lock/owner")
      fi
      check "$lock/owner" 600
      printf '%s' "HiDPI-I1-$account" | /usr/bin/cmp -s - "$lock/owner" || exit 72
      for f in "$lock"/* "$lock"/.[!.]* "$lock"/..?*; do
        [ ! -L "$f" ] || exit 72
        [ -e "$f" ] || continue
        case "$f" in
          "$lock"/owner|"$lock"/job|"$lock"/wall|"$lock"/tool|"$lock"/before|"$lock"/previous|"$lock"/next)
            [ -f "$f" ] && [ "$(/usr/bin/stat -f '%u:%l' "$f")" = "$uid:1" ] || exit 72 ;;
          *) exit 72 ;;
        esac
      done
      # Roll forward only from an unchanged old or verified new helper.
      # Keep the old copy until the entire retry has committed.
      if [ -f "$lock/previous" ]; then
        check "$lock/previous" 755
        verify "$lock/previous"
        check "$helper" 755
        verify "$helper"
        if ! /usr/bin/cmp -s "$helper" "$lock/previous"; then
          check "$lock/next" 644
          /usr/bin/shasum -a 256 "$helper" | /usr/bin/awk '{print $1}' | /usr/bin/cmp -s - "$lock/next" || exit 73
        fi
      fi
      /bin/rm -f "$lock/job" "$lock/wall" "$lock/tool" "$lock/before"
    else
      /bin/mkdir -m 700 "$lock" || exit 72
      (umask 077; printf '%s' "HiDPI-I1-$account" > "$lock/owner")
    fi
    newTool=0
    newAgent=0
    newWall=0
    publishing=0
    cleanup() {
      rc=$?
      trap - EXIT
      trap '' HUP INT TERM
      if [ "$rc" != 0 ]; then
        if [ "$publishing" = 1 ]; then
          if [ "$newWall" = 1 ]; then /bin/rm -f "$wall"; fi
          if [ "$newAgent" = 1 ]; then /bin/rm -f "$agent"; fi
          if [ "$newTool" = 1 ]; then /bin/rm -f "$helper"; fi
          if [ -f "$lock/previous" ]; then /bin/mv -f "$lock/previous" "$helper"; fi
        elif [ -f "$lock/previous" ]; then
          # A preflight failure cannot discard a previous interrupted update.
          exit "$rc"
        fi
      fi
      /bin/rm -f "$lock/job" "$lock/tool" "$lock/wall" "$lock/previous" "$lock/before" "$lock/next" "$lock/owner"
      /bin/rmdir "$lock"
      exit "$rc"
    }
    trap cleanup EXIT
    trap 'exit 74' HUP INT TERM
    stage_job() {
      [ ! -L "$1" ] || exit 71
      printf %s "$3" | /usr/bin/base64 -D > "$2"
      /usr/bin/plutil -lint "$2" >/dev/null
      check "$2" 644
      if [ -e "$1" ]; then
        check "$1" 644
        /usr/bin/cmp -s "$1" "$2" || exit 73
      fi
    }
    stage_job "$agent" "$lock/job" '\(definition.base64EncodedString())'
    if [ -n "$account" ]; then
      stage_job "$wall" "$lock/wall" '\(wallpaperDefinition.base64EncodedString())'
    else
      [ ! -e "$wall" ] && [ ! -L "$wall" ] || exit 73
    fi
    \(stageTool)
    """ + "\n"
    guard payload != nil else {
      let removal = shell + """
      if [ -n "$account" ]; then
        if [ "$wasLoaded" = 1 ]; then stop_job || exit 76; fi
        # Removal is idempotent without a receipt. Never skip a surviving
        # receipt just because launchd or the plist is already gone.
        if ! restore_access; then
          if [ "$wasLoaded" = 1 ] && [ -f "$wall" ]; then start_job || exit 76; fi
          exit 77
        fi
        if [ -f "$wall" ]; then /bin/rm "$wall"; fi
      fi
      if [ -f "$agent" ]; then /bin/rm "$agent"; fi
      if [ ! -L "$helper" ] && [ ! -e "$helper" ]; then exit 0; fi
      if ! (check "$helper" 755 && verify "$helper"); then exit 75; fi
      /bin/rm "$helper"
      """
      return ScaleOverride.withExclusiveLock(removal, directory: library.path)
    }
    let installation = shell + """
    [ ! -L "$helper" ] || exit 71
    if [ -e "$helper" ]; then
      check "$helper" 755
      verify "$helper"
    fi
    previous='\(previous ?? "")'
    if [ -n "$previous" ]; then
      [ -f "$helper" ] || exit 73
      [ "$(/usr/bin/shasum -a 256 "$helper" | /usr/bin/awk '{print $1}')" = "$previous" ] || exit 73
    elif [ -e "$helper" ]; then
      /usr/bin/cmp -s "$helper" "$lock/tool" || exit 73
    fi
    publishing=1
    if [ -n "$previous" ]; then
      if [ ! -f "$lock/previous" ]; then
        /usr/bin/shasum -a 256 "$lock/tool" | /usr/bin/awk '{print $1}' > "$lock/next"
        /bin/cp -p "$helper" "$lock/before"
        /usr/bin/cmp -s "$helper" "$lock/before" || exit 74
        /bin/mv "$lock/before" "$lock/previous"
      else
        /usr/bin/shasum -a 256 "$lock/tool" | /usr/bin/awk '{print $1}' | /usr/bin/cmp -s - "$lock/next" || exit 73
      fi
      /bin/mv -f "$lock/tool" "$helper"
    elif [ ! -e "$helper" ]; then
      newTool=1
      /bin/mv "$lock/tool" "$helper"
    fi
    if [ ! -e "$agent" ]; then
      newAgent=1
      /bin/mv "$lock/job" "$agent" || exit 74
    fi
    if [ -n "$account" ]; then
      if [ ! -e "$wall" ]; then
        newWall=1
        /bin/mv "$lock/wall" "$wall" || exit 74
      fi
      if loaded; then retry_job || exit 76
      else start_job || exit 76
      fi
    fi
    """
    return ScaleOverride.withExclusiveLock(installation, directory: library.path)
  }
}
#endif
