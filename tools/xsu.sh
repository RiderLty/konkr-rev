#!/usr/bin/env bash
# 以 root 执行一条命令（经厂商 xsud 后门）。用法: tools/xsu.sh 'lsmod | grep tc_mcu'
source "$(dirname "$0")/lib.sh"
xsu "$*"
