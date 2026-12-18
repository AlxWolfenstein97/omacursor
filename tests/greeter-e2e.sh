#!/bin/bash
# The greeter cleanup as root, for real: run only inside a throwaway
# container (CI's, or: podman run --rm -v "$PWD":/src:ro,Z archlinux bash
# /src/tests/greeter-e2e.sh). It adds accounts and writes under /var/lib.
set -u
if [[ $EUID != 0 ]] || [[ -z ${GITHUB_ACTIONS:-} && ! -e /run/.containerenv && ! -e /.dockerenv ]]; then
  echo "greeter-e2e: only as root inside a throwaway container" >&2
  exit 2
fi
src=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
c=$src/lib/cleanup-legacy-sddm.sh
fail=0
is() {
  local name=$1; shift
  if "$@"; then printf 'ok  %s\n' "$name"; else printf 'FAIL %s\n' "$name"; fail=1; fi
}

command -v sudo >/dev/null && command -v setpriv >/dev/null && command -v script >/dev/null \
  || pacman -Sy --noconfirm --needed sudo util-linux >/dev/null 2>&1
id sddm >/dev/null 2>&1 || useradd -r -d /var/lib/sddm -m sddm
id tester >/dev/null 2>&1 || useradd -m tester
echo 'tester ALL=(ALL) NOPASSWD: ALL' >/etc/sudoers.d/tester
state=/home/tester/.local/state/omarchy/omacursor
note=$state/sddm-linked
g=/var/lib/sddm/.icons/default

# What the old helper left: a cursor tree and index.theme in the greeter's
# home, all handed to the greeter account.
plant() {
  rm -rf /var/lib/sddm/.icons "$state"
  mkdir -p "$g/cursors" "$state"
  echo omacursor >"$g/cursors/.omacursor-owned"
  printf 'Xcur ours' >"$g/cursors/left_ptr"
  printf '# Managed by OmaCursor — SDDM default icon theme\n[Icon Theme]\nName=default\n' >"$g/index.theme"
  chown -R sddm:sddm /var/lib/sddm/.icons
  : >"$note"
  chown -R tester /home/tester/.local
}
retire() { su tester -c "script -qec 'bash $c --retire $note --ask' /dev/null" >/dev/null 2>&1; }

plant
retire
is "the greeter tree is removed" [ ! -e /var/lib/sddm/.icons ]
is "the note is deleted" [ ! -e "$note" ]

# The changes run as the greeter account, not root: a root-owned folder
# inside the tree survives (root would delete it), and since a change
# failed, the note stays.
plant
mkdir "$g/cursors/rootonly"
touch "$g/cursors/rootonly/f"
retire
is "a root-owned file inside the greeter tree survives" [ -e "$g/cursors/rootonly/f" ]
is "a failed change keeps the note" [ -e "$note" ]

# A greeter home owned by root: no greeter account to act as, so the tree
# is left alone and the note stays.
plant
chown root:root /var/lib/sddm
retire
is "root-owned home: the tree is left alone" [ -e "$g/cursors/left_ptr" ]
is "root-owned home: the note stays" [ -e "$note" ]
chown sddm:sddm /var/lib/sddm

if (( fail )); then echo "greeter-e2e: FAILED"; exit 1; fi
echo "greeter-e2e: all good"
