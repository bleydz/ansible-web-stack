# A container that behaves like a small VM: systemd as PID 1 and SSH, nothing else.
# Lab use only. The SSH host keys are made at build time, so every host shares them.
FROM ubuntu:24.04

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      dbus openssh-server python3 sudo systemd systemd-sysv \
 && rm -rf /var/lib/apt/lists/*

# These act on the real machine's console, modules and kernel settings, which a privileged
# container could reach.
RUN systemctl mask getty.target console-getty.service systemd-modules-load.service systemd-sysctl.service

RUN useradd --create-home --shell /bin/bash ops \
 && echo 'ops ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/ops \
 && install -d -m 0700 -o ops -g ops /home/ops/.ssh

HEALTHCHECK --interval=2s --timeout=2s --retries=30 CMD systemctl is-active --quiet ssh.socket

STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
