FROM ubuntu:24.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq systemd systemd-sysv dbus-user-session sudo curl ca-certificates git jq openssh-client >/dev/null \
 && { userdel -r ubuntu 2>/dev/null; useradd -m -u 1000 -s /bin/bash dev && echo "dev ALL=(ALL) NOPASSWD:ALL" >/etc/sudoers.d/dev; }
