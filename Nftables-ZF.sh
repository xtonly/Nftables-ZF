#!/bin/bash

# Nftables 端口转发管理工具
# 确保以 root 权限运行
if [ "$(id -u)" -ne 0 ]; then
  echo "请以 root 权限运行此脚本 (例如: sudo $0)"
  exit 1
fi

# 检查 nftables 是否安装
if ! command -v nft &> /dev/null; then
  echo "未找到 'nft' 命令。请先安装 nftables。"
  echo "例如: sudo apt update && sudo apt install nftables (Debian/Ubuntu)"
  echo "或:   sudo dnf install nftables (Fedora/RHEL)"
  exit 1
fi

# 启用 IP 转发
enable_ip_forwarding() {
  echo "正在启用 IP 转发..."
  sysctl -w net.ipv4.ip_forward=1
  # 永久生效 (取消注释 /etc/sysctl.conf 中的相关行)
  sed -i -e 's/^#net.ipv4.ip_forward=1/net.ipv4.ip_forward=1/' /etc/sysctl.conf
  echo "IP 转发已启用。"
}

# 初始化 Nftables 链
init_nftables() {
  # 检查 'inet nat' 表是否存在
  nft list table inet nat &>/dev/null
  if [ $? -ne 0 ]; then
    echo "未检测到 'inet nat' 表，正在进行首次初始化..."
    
    # 1. 创建 nat 表
    nft add table inet nat
    
    # 2. 创建 prerouting 和 postrouting 链 (NAT 必须)
    nft add chain inet nat prerouting { type nat hook prerouting priority -100 \; }
    nft add chain inet nat postrouting { type nat hook postrouting priority 100 \; }
    
    # 3. 创建用于存放 DNAT 规则的自定义链
    nft add chain inet nat custom_dnat
    
    # 4. 将 prerouting 流量跳转到自定义链
    nft add rule inet nat prerouting jump custom_dnat
    
    # 5. 设置 SNAT (Masquerade)
    echo -n "请输入您的主出口网卡 (例如 eth0, ens3): "
    read main_iface
    if [ -z "$main_iface" ]; then
      echo "错误：必须指定主出口网卡。"
      exit 1
    fi
    nft add rule inet nat postrouting oif $main_iface masquerade
    
    echo "Nftables 初始化完成。"
  else
    echo "'inet nat' 表已存在，跳过初始化。"
  fi
}

# 1. 添加端口转发
add_forward_rule() {
  echo "--- 添加端口转发 ---"
  read -p "协议 (tcp/udp): " proto
  read -p "本地监听端口: " lport
  read -p "目标 IP: " dip
  read -p "目标端口 (留空则同本地端口): " dport
  
  if [ -z "$dport" ]; then
    dport=$lport
  fi
  
  # 验证输入
  if [ -z "$proto" ] || [ -z "$lport" ] || [ -z "$dip" ]; then
    echo "错误：协议、本地端口和目标 IP 不能为空。"
    return
  fi
  
  # 添加 DNAT 规则
  nft add rule inet nat custom_dnat $proto dport $lport dnat to $dip:$dport
  
  echo "规则已添加: $proto $lport -> $dip:$dport"
}

# 2. 查看转发规则
view_forward_rules() {
  echo "--- DNAT 规则 (custom_dnat 链) ---"
  nft -a list chain inet nat custom_dnat
  echo "-------------------------------------"
  echo "--- SNAT 规则 (postrouting 链) ---"
  nft -a list chain inet nat postrouting
  echo "-------------------------------------"
}

# 3. 删除转发规则
delete_forward_rule() {
  echo "--- 删除转发规则 ---"
  echo "当前 DNAT 规则 (来自 'custom_dnat' 链):"
  nft -a list chain inet nat custom_dnat
  echo "--------------------------"
  read -p "请输入要删除的规则句柄 (handle number): " handle
  
  if [ -z "$handle" ]; then
    echo "操作已取消。"
    return
  fi
  
  nft delete rule inet nat custom_dnat handle $handle
  if [ $? -eq 0 ]; then
    echo "句柄 $handle 已删除。"
  else
    echo "错误：删除句柄 $handle 失败。"
  fi
}

# 4. 清空所有规则
clear_all_rules() {
  echo "--- 清空所有规则 ---"
  read -p "警告：这将清空 'custom_dnat' 链中的所有转发规则，是否继续? (y/n): " confirm
  if [ "$confirm" == "y" ]; then
    nft flush chain inet nat custom_dnat
    echo "'custom_dnat' 链中的所有规则已清空。"
  else
    echo "操作已取消。"
  fi
}

# 5. 导出规则备份
export_rules() {
  echo "--- 导出规则备份 ---"
  read -p "输入备份文件名 (默认: nft_backup.conf): " backup_file
  [ -z "$backup_file" ] && backup_file="nft_backup.conf"
  
  nft list ruleset > "$backup_file"
  echo "规则已导出到: $(pwd)/$backup_file"
}

# 6. 导入规则备份
import_rules() {
  echo "--- 导入规则备份 ---"
  read -p "输入要导入的备份文件名: " backup_file
  
  if [ -f "$backup_file" ]; then
    read -p "警告：这将使用文件内容覆盖当前规则集，是否继续? (y/n): " confirm
    if [ "$confirm" == "y" ]; then
      nft -f "$backup_file"
      echo "规则已从 $backup_file 导入。"
    else
      echo "操作已取消。"
    fi
  else
    echo "错误：文件 '$backup_file' 未找到。"
  fi
}

# 7. 系统信息
show_system_info() {
  echo "--- 系统信息 ---"
  echo "内核: $(uname -a)"
  echo "----------------"
  echo "IP 地址:"
  ip -4 a | grep inet
  echo "----------------"
  echo "IP 转发状态:"
  sysctl net.ipv4.ip_forward
  echo "----------------"
}

# 主菜单
main_menu() {
  clear
  echo "======================================"
  echo "  NFTables 端口转发管理工具"
  echo "======================================"
  echo " 1. 添加端口转发"
  echo " 2. 查看转发规则"
  echo " 3. 删除转发规则"
  echo " 4. 清空所有规则"
  echo " 5. 导出规则备份"
  echo " 6. 导入规则备份"
  echo " 7. 系统信息"
  echo " 0. 退出"
  echo "--------------------------------------"
  read -p "请输入选项 [0-7]: " choice
}

# --- 脚本主程序 ---
enable_ip_forwarding
init_nftables

while true; do
  main_menu
  case $choice in
    1) add_forward_rule ;;
    2) view_forward_rules ;;
    3) delete_forward_rule ;;
    4) clear_all_rules ;;
    5) export_rules ;;
    6) import_rules ;;
    7) show_system_info ;;
    0) break ;;
    *) echo "无效选项，请重试。" ;;
  esac
  echo
  read -p "按 Enter 键返回菜单..."
done

echo "退出脚本。"
