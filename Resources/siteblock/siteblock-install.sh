#!/bin/bash
# One-time setup for blocking websites while focusing (run by b·organised with administrator privileges).
#   siteblock-install.sh <user>
# Installs the helper (root-owned, so it can't be changed without an admin), lets <user> run only that helper
# without a password, and adds a LaunchDaemon that lifts an expired block every 5 minutes.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
user=${1:-}
[[ $user =~ ^[A-Za-z0-9._-]+$ ]] || { echo "bad user name" >&2; exit 2; }
dir=$(cd "$(dirname "$0")" && pwd)
helper=/Library/PrivilegedHelperTools/app.borganised.siteblock
label=app.borganised.siteblock
plist=/Library/LaunchDaemons/$label.plist

install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
install -o root -g wheel -m 755 "$dir/siteblock.sh" "$helper"

tmp=$(mktemp /private/tmp/borganised-sudoers.XXXXXX)
printf '%s ALL=(root) NOPASSWD: %s\n' "$user" "$helper" > "$tmp"
visudo -cf "$tmp" >/dev/null
install -d -o root -g wheel -m 755 /etc/sudoers.d
install -o root -g wheel -m 440 "$tmp" /etc/sudoers.d/borganised-siteblock
rm -f "$tmp"

cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key><array><string>$helper</string><string>expire</string></array>
  <key>StartInterval</key><integer>300</integer>
  <key>RunAtLoad</key><true/>
</dict></plist>
PLIST
chown root:wheel "$plist"; chmod 644 "$plist"
launchctl bootout system/$label 2>/dev/null || true
launchctl bootstrap system "$plist"
echo installed
