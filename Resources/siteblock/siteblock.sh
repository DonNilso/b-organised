#!/bin/bash
# b·organised website blocker. Runs as root (installed once to /Library/PrivilegedHelperTools and allowed
# for the one user through /etc/sudoers.d/borganised-siteblock). It only ever adds or removes its OWN lines
# in /etc/hosts: every line it writes ends in "# borganised-focus", and removing means dropping exactly those.
#
#   on <minutes> <domain>...  block the domains (and www.) until now + minutes (renewed by the app)
#   off                       remove the block
#   expire                    remove the block if its time is up (run every 5 min by the LaunchDaemon,
#                             so a crashed or quit app never leaves sites blocked)
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 022

HOSTS=/etc/hosts
TAG="# borganised-focus"

strip() { grep -v -- " $TAG\$" "$HOSTS" || true; }

flush() {
  dscacheutil -flushcache 2>/dev/null || true
  killall -HUP mDNSResponder 2>/dev/null || true
}

write() {  # write stdin to /etc/hosts in place (keeps its owner and mode)
  local tmp
  tmp=$(mktemp /private/tmp/borganised-hosts.XXXXXX)
  cat > "$tmp"
  [ -s "$tmp" ] || { rm -f "$tmp"; echo "refusing to write an empty hosts file" >&2; exit 1; }
  cat "$tmp" > "$HOSTS"
  rm -f "$tmp"
}

valid() {  # a plain domain: lowercase letters, digits, hyphens, at least one dot, no leading/trailing hyphen
  local d=$1
  [ ${#d} -le 253 ] || return 1
  [[ $d =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] || return 1
  [[ $d == *.local ]] && return 1
  return 0
}

cmd=${1:-}
case "$cmd" in
  on)
    mins=${2:-}
    [[ $mins =~ ^[0-9]+$ ]] && [ "$mins" -ge 1 ] && [ "$mins" -le 720 ] || { echo "bad minutes" >&2; exit 2; }
    shift 2
    [ $# -ge 1 ] && [ $# -le 200 ] || { echo "need 1 to 200 domains" >&2; exit 2; }
    expiry=$(( $(date +%s) + mins * 60 ))
    {
      strip
      echo "#until=$expiry $TAG"
      for d in "$@"; do
        valid "$d" || { echo "skipping $d" >&2; continue; }
        echo "0.0.0.0 $d $TAG"
        echo ":: $d $TAG"
        if [[ $d != www.* ]]; then
          echo "0.0.0.0 www.$d $TAG"
          echo ":: www.$d $TAG"
        fi
      done
    } | write
    flush
    ;;
  off)
    if grep -q -- " $TAG\$" "$HOSTS"; then strip | write; flush; fi
    ;;
  expire)
    line=$(grep -m1 -- "^#until=[0-9]* $TAG\$" "$HOSTS" || true)
    if [ -n "$line" ]; then
      expiry=${line#\#until=}; expiry=${expiry%% *}
      if [ "$(date +%s)" -ge "$expiry" ]; then strip | write; flush; fi
    elif grep -q -- " $TAG\$" "$HOSTS"; then
      strip | write; flush
    fi
    ;;
  *)
    echo "usage: $0 on <minutes> <domain>... | off | expire" >&2; exit 2
    ;;
esac
