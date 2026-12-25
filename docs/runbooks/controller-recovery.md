# Runbook — controller recovery

The controller is wherever Ansible (and Claude Code) runs. It holds the only copies of:

| What | Why it matters |
|---|---|
| `~/.ssh/homelab-controller` | SSH is key-only: without it, no remote login to any node |
| `~/.homelab_vault_pass` | Opens every ansible-vault file, including the WireGuard backup |
| `inventory/hosts.yml`, `inventory/group_vars/homelab/*.yml` | Real inventory and secrets; git-ignored |
| `~/.ssh/github-homelab-infrastructure` + the `github-homelab` entry in `~/.ssh/config` | The deploy key that pushes this repository to GitHub; replaceable in the repository's Settings → Deploy keys |

Lose these and recovery means a monitor and keyboard at every node.

## Make a bundle (after every meaningful change)

From `ansible/` on node4:

~~~bash
~/homelab/.venv/bin/ansible-playbook playbooks/recovery-bundle.yml
~~~

The playbook adds this machine's root-only `/etc/wireguard`, built in memory.
`scripts/make-recovery-bundle.sh` on its own leaves it out.

Output: `~/homelab-recovery/homelab-recovery-YYYYMMDD-HHMM.tar.gpg` (+ `.sha256`),
encrypted with the homelab password, verified by decrypting and listing it.

It packs the repository that holds the inventory in use, so it can also run from a
worktree, with `-i <main checkout>/inventory/hosts.yml`.

**Copy it to at least two places that are not this machine.** The bundle of 2026-12-25 is
also on node4's backup stick and on the installer stick made for the Dell; both are in the
same house as node4. Onto the backup stick, after a new bundle:

~~~bash
b="$(ls -t ~/homelab-recovery/homelab-recovery-*.tar.gpg | head -n 1)"
findmnt /srv/usb-backup && sudo install -d -m 700 /srv/usb-backup/recovery \
  && sudo install -m 600 "$b" "$b.sha256" /srv/usb-backup/recovery/
sudo sh -c 'cd /srv/usb-backup/recovery && sync -f . && sha256sum -c *.sha256'    # OK
~~~

From your own computer:

~~~bash
scp -P 2345 'vpetukhov@<address>:homelab-recovery/*' .
sha256sum -c homelab-recovery-*.sha256
~~~

 Keep the password
somewhere else (password manager *and* paper). Never in `/tmp`: on Ubuntu it is tmpfs,
which is how the 2026-11-20 bundle was lost.

To change the homelab password to one you can remember:
`scripts/set-homelab-password.sh` (re-keys every vault file; run it in your own terminal).

## Restore on a fresh machine

**With the node installer stick** (it carries the bundle): log in after the install and
run `sudo homelab-restore`. It asks for the homelab password once and restores the SSH
identity, the vault password, the repository with full history plus the git-ignored
inventory, the WireGuard backups, Claude Code's project memory, and recreates the Ansible
virtualenv from `ansible/requirements.txt`.

Then bring back the terminal session that survives a dropped connection:

~~~bash
cd ~/Projects/homelab-infrastructure/ansible
~/homelab/.venv/bin/ansible-playbook playbooks/controller.yml
~~~

**With a stick made for another machine.** It refuses to install node4, but carries the
bundle. On any Linux machine:

~~~bash
sudo mount -o ro /dev/disk/by-id/usb-<stick>-part1 /mnt
ls -l /mnt/homelab                     # recovery.tar.gpg, homelab-restore
~~~

Copy `recovery.tar.gpg` off it and continue by hand, below. To reinstall node4 itself, build
its stick again ([installer/README.md](../../installer/README.md#build)); a new disk has a
new serial, so the old stick would refuse it anyway.

**By hand:**

~~~bash
gpg -d homelab-recovery-*.tar.gpg | tar -x -C ~/restore
cat ~/restore/stage/RESTORE.txt    # older bundles
git clone ~/restore/stage/homelab-infrastructure.bundle ~/Projects/homelab-infrastructure
git -C ~/Projects/homelab-infrastructure checkout "$(cat ~/restore/stage/BRANCH)"
tar -xf ~/restore/stage/repo-extra/worktree-and-ignored.tar -C ~/Projects/homelab-infrastructure
install -m 600 ~/restore/home/vpetukhov/.homelab_vault_pass ~/.homelab_vault_pass
cp -a ~/restore/home/vpetukhov/.ssh/. ~/.ssh/ && chmod 700 ~/.ssh && chmod 600 ~/.ssh/homelab-controller
~~~

## Verify

~~~bash
cd ~/Projects/homelab-infrastructure/ansible
~/homelab/.venv/bin/ansible homelab -m ping            # host keys are pinned: no prompts
~/homelab/.venv/bin/ansible-vault view ../inventory/group_vars/homelab/vault.yml >/dev/null && echo "vault opens"
~~~
