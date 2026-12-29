#!/bin/sh
set -eu

# 对应 appnode-ccenter Node.Agent.Install 传入的参数与环境变量：
#   环境变量: INIT_SWAPFILE=1, INSTALL_APPS="sitemgr", INSTALL_PKGS="nginx-stable,php56(...),pureftpd,mysql57"
#   命令行:   -override=1 -version=<ver> -network=<tcp|unix> -bind-ip=<ip> -bind-port=<port>
#             -tls-enabled=<0|1> -bind-domain-name=<domain> -sign-key=<key>
override=0
agent_version=""
agent_network=""
agent_ip_addr=""
agent_port=""
tls_enabled=""
agent_domain_name=""
agent_sign_key=""

for arg in "$@"; do
  case "$arg" in
    -) ;;
    -override=*) override="${arg#*=}" ;;
    -version=*) agent_version="${arg#*=}" ;;
    -network=*) agent_network="${arg#*=}" ;;
    -bind-ip=*) agent_ip_addr="${arg#*=}" ;;
    -bind-port=*) agent_port="${arg#*=}" ;;
    -tls-enabled=*) tls_enabled="${arg#*=}" ;;
    -bind-domain-name=*) agent_domain_name="${arg#*=}" ;;
    -sign-key=*) agent_sign_key="${arg#*=}" ;;
    *)
      echo "WARN: ignoring unknown option: $arg" >&2
      ;;
  esac
done

case "$agent_network" in
  ""|tcp|unix) ;;
  *)
    echo "ERROR: invalid -network value: $agent_network (expected tcp or unix)" >&2
    exit 1
    ;;
esac

case "$tls_enabled" in
  ""|0|1) ;;
  *)
    echo "ERROR: invalid -tls-enabled value: $tls_enabled (expected 0 or 1)" >&2
    exit 1
    ;;
esac

if [ -n "$agent_version" ]; then
  echo "WARN: -version=$agent_version requested; EL10 repo installs the latest available agent package." >&2
fi

if [ "${INIT_SWAPFILE:-0}" = "1" ]; then
  mem_kb=0
  swap_kb=0
  while read -r key val _; do
    case "$key" in
      MemTotal:) mem_kb="$val" ;;
      SwapTotal:) swap_kb="$val" ;;
    esac
  done < /proc/meminfo

  # 与面板提示保持一致：仅在物理内存 <= 2 GiB 且无现有 swap 时启用文件虚拟内存
  if [ "$mem_kb" -gt 0 ] && [ "$mem_kb" -le 2097152 ] && [ "$swap_kb" -eq 0 ]; then
    swap_file="/mnt/appnode.swap"
    if [ ! -f "$swap_file" ]; then
      echo ">> Creating swapfile at $swap_file (2048M)"
      if ! fallocate -l 2048M "$swap_file" 2>/dev/null; then
        dd if=/dev/zero of="$swap_file" bs=1M count=2048 status=none || rm -f "$swap_file"
      fi
    fi
    if [ -f "$swap_file" ]; then
      chmod 600 "$swap_file"
      if mkswap "$swap_file" >/dev/null 2>&1 && swapon "$swap_file" >/dev/null 2>&1; then
        if ! grep -qF "$swap_file" /etc/fstab 2>/dev/null; then
          printf '%s swap swap defaults 0 0\n' "$swap_file" >> /etc/fstab
        fi
        echo ">> Swapfile enabled: $swap_file"
      else
        echo "WARN: failed to enable swapfile $swap_file; skipping." >&2
        rm -f "$swap_file"
      fi
    fi
  fi
fi

install_script="$(curl -fsSL https://appnode.cooluc.com/appnode-install.sh)"
ONLY_AGENT=1 bash -c "$install_script"

config_changed=0
if [ -n "$agent_network" ]; then
  appnode agent config agent_network "$agent_network" >/dev/null 2>&1
  config_changed=1
fi
if [ "$agent_network" != "unix" ]; then
  if [ -n "$agent_ip_addr" ]; then
    appnode agent config agent_ip_addr "$agent_ip_addr" >/dev/null 2>&1
    config_changed=1
  fi
  if [ -n "$agent_port" ]; then
    appnode agent config agent_port "$agent_port" >/dev/null 2>&1
    config_changed=1
  fi
  if [ -n "$agent_domain_name" ]; then
    appnode agent config agent_domain_name "$agent_domain_name" >/dev/null 2>&1
    config_changed=1
  fi
fi
if [ "$tls_enabled" = "1" ]; then
  appnode agent config agent_protocol https >/dev/null 2>&1
  config_changed=1
elif [ "$tls_enabled" = "0" ]; then
  appnode agent config agent_protocol http >/dev/null 2>&1
  config_changed=1
fi
if [ -n "$agent_sign_key" ]; then
  appnode agent config agent_sign_key "$agent_sign_key" >/dev/null 2>&1
  config_changed=1
fi
if [ "$config_changed" -eq 1 ] || [ "$override" = "1" ]; then
  appnode agent restart
fi

rpm_pkgs=""
append_pkg() {
  case " $rpm_pkgs " in
    *" $1 "*) ;;
    *) rpm_pkgs="${rpm_pkgs:+$rpm_pkgs }$1" ;;
  esac
}

if [ -n "${INSTALL_APPS:-}" ]; then
  rest="$INSTALL_APPS"
  while [ -n "$rest" ]; do
    item="${rest%%,*}"
    if [ "$item" = "$rest" ]; then
      rest=""
    else
      rest="${rest#*,}"
    fi
    [ -z "$item" ] && continue
    case "$item" in
      sitemgr)
        append_pkg appnode-app-sitemgr
        ;;
      *)
        append_pkg "appnode-app-$item"
        ;;
    esac
  done
fi

if [ -n "${INSTALL_PKGS:-}" ]; then
  rest="$INSTALL_PKGS"
  while [ -n "$rest" ]; do
    item="${rest%%,*}"
    if [ "$item" = "$rest" ]; then
      rest=""
    else
      rest="${rest#*,}"
    fi
    [ -z "$item" ] && continue

    loaders=""
    case "$item" in
      *\(*\))
        loaders="${item#*(}"
        loaders="${loaders%)}"
        item="${item%%(*}"
        ;;
    esac

    case "$item" in
      nginx-stable)
        append_pkg appnode-app-nginx
        append_pkg appnode-nginx-stable
        ;;
      nginx-mainline)
        append_pkg appnode-app-nginx
        append_pkg appnode-nginx-mainline
        ;;
      php56|php74|php82|php83|php84|php85)
        append_pkg appnode-app-php
        append_pkg "appnode-${item}-runtime"
        append_pkg "appnode-${item}-php"
        append_pkg "appnode-${item}-php-cli"
        append_pkg "appnode-${item}-php-common"
        append_pkg "appnode-${item}-php-fpm"
        ;;
      php*)
        echo "WARN: $item is not available in the EL10 repository; skipping." >&2
        ;;
      mysql57)
        append_pkg appnode-app-mysqld
        append_pkg appnode-mysql57
        append_pkg appnode-mysql57-server
        append_pkg appnode-mysql57-errmsg
        ;;
      mariadb104|mariadb130)
        append_pkg appnode-app-mysqld
        append_pkg "appnode-${item}-client"
        append_pkg "appnode-${item}-server"
        ;;
      alisql56)
        append_pkg appnode-app-mysqld
        append_pkg appnode-alisql56
        append_pkg appnode-alisql56-server
        ;;
      mysql*|mariadb*|alisql*)
        echo "WARN: $item is not available in the EL10 repository; skipping." >&2
        ;;
      pureftpd)
        append_pkg appnode-app-pureftpd
        append_pkg appnode-pure-ftpd
        append_pkg pureftpd-assets
        ;;
      *)
        echo "WARN: unknown package code in INSTALL_PKGS: $item; skipping." >&2
        ;;
    esac

    if [ -n "$loaders" ]; then
      echo "WARN: PHP encryption module(s) '$loaders' for $item are not available in the EL10 repository; skipping." >&2
    fi
  done
fi

if [ -n "$rpm_pkgs" ]; then
  echo ">> Installing selected apps/packages: $rpm_pkgs"
  # shellcheck disable=SC2086
  dnf install -y $rpm_pkgs
fi
