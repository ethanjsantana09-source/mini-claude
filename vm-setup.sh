#!/bin/bash
# One-time setup for "Where Mini Claude works › Virtual Mac": a Lume macOS VM with cua-driver inside,
# reached over SSH with a key (no passwords after this). Safe to run again; finished steps are skipped.
set -euo pipefail
VM=mini-claude-vm
DIR="$HOME/.claude/mini-claude"
KEY="$DIR/vm_key"
LUME="$HOME/.local/bin/lume"
mkdir -p "$DIR"

# 1. Lume (the trycua VM tool), installed to ~/.local without a background service
if [ ! -x "$LUME" ]; then
  curl -fsSL https://raw.githubusercontent.com/trycua/cua/main/libs/lume/scripts/install.sh -o "${TMPDIR:-/tmp}/lume-install.sh"
  bash "${TMPDIR:-/tmp}/lume-install.sh" --no-background-service
fi

# 2. the macOS image (about 18 GB download, comes with SSH on; user lume / password lume)
if ! "$LUME" get "$VM" >/dev/null 2>&1; then
  FREE_GB=$(df -g / | awk 'NR==2 {print $4}')
  if [ "$FREE_GB" -lt 40 ]; then echo "Only ${FREE_GB} GB free; the virtual Mac needs about 40 GB. Free some space and run this again." >&2; exit 1; fi
  "$LUME" pull macos-sequoia-cua:latest "$VM"
fi

# 3. size: 4 cores, 6 GB (leaves the rest of a 16 GB Mac for you)
"$LUME" set "$VM" --cpu 4 --memory 6GB >/dev/null 2>&1 || true

# 4. boot it (no window) and wait for an IP
if ! "$LUME" get "$VM" --format json | grep -q '"status" *: *"running"'; then
  "$LUME" run "$VM" --display none --detach >/dev/null
fi
for _ in $(seq 1 90); do
  IP=$("$LUME" get "$VM" --format json | sed -n 's/.*"ipAddress" *: *"\([0-9.]*\)".*/\1/p' | head -1)
  [ -n "$IP" ] && "$LUME" ssh "$VM" true >/dev/null 2>&1 && break
  sleep 2
done
[ -n "${IP:-}" ] || { echo "The virtual Mac didn't come up. Try: $LUME run $VM" >&2; exit 1; }

# 5. SSH key, so Mini Claude never needs the password
[ -f "$KEY" ] || ssh-keygen -q -t ed25519 -N "" -C mini-claude-vm -f "$KEY"
"$LUME" ssh "$VM" "mkdir -p ~/.ssh && chmod 700 ~/.ssh && grep -qF '$(cat "$KEY.pub")' ~/.ssh/authorized_keys 2>/dev/null || echo '$(cat "$KEY.pub")' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys"
SSH=(ssh -i "$KEY" -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$DIR/vm_known_hosts" "lume@$IP")
"${SSH[@]}" true

# 6. cua-driver inside the VM: the same app this Mac uses
if ! "${SSH[@]}" test -x /Applications/CuaDriver.app/Contents/MacOS/cua-driver; then
  tar -C /Applications -czf - CuaDriver.app | "${SSH[@]}" "tar -C /Applications -xzf -"
fi
"${SSH[@]}" /Applications/CuaDriver.app/Contents/MacOS/cua-driver --version

cat <<DONE

Virtual Mac is ready ($IP).
Two things only you can do, in the virtual Mac's window (opening now):
  1. System Settings › Privacy & Security: allow CuaDriver under Accessibility and Screen Recording.
     (Open CuaDriver once from Applications if it isn't listed.)
  2. Sign in to any accounts you want Mini Claude to use there (Google, etc.).
Then pick "Where Mini Claude works › Virtual Mac" in the widget's menu.
DONE
"$LUME" attach "$VM" >/dev/null 2>&1 &
