#!/bin/sh
# SPDX-License-Identifier: ISC
# Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

#Enable Skb Recycler explicitly
[ -e /proc/net/skb_recycler/skb_recycler_enable ] && \
	echo 1 > /proc/net/skb_recycler/skb_recycler_enable

#Set Max skb recycler buffer count: 2048 on 256M/512M profiles, 16384 otherwise
if [ -e /proc/net/skb_recycler/max_skbs ]; then
	if [ -e /proc/device-tree/MP_256 ] || \
		[ -e /proc/device-tree/MP_512 ]; then
		echo "2048" > /proc/net/skb_recycler/max_skbs
	else
		echo "16384" > /proc/net/skb_recycler/max_skbs
	fi
fi

#enable 4 cpu for ethernet rx
[ -e /proc/sys/net/edma/rps_num_cores ] && \
	echo 4 > /proc/sys/net/edma/rps_num_cores

#Configure System CPU to Max clock speed
for cpu in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
	[ -e "$cpu" ] && echo "performance" > "$cpu"
done

#Disable Generic receive offload(GRO) on interfaces
for iface in eth0 eth1 eth4 eth5 erouter0; do
	if [ -e /sys/class/net/$iface ]; then
		ethtool -K $iface gro off || \
			echo "Warning: failed to disable GRO on $iface" >&2
	fi
done

#Disable uart log
dmesg -n 1

#Offload checksum calculation
[ -e /sys/class/net/wlan0 ] && ethtool -K wlan0 tx on

#Unload qca-nss-fls to save SFE CPU cycles
grep -q '^qca_nss_fls ' /proc/modules && rmmod qca_nss_fls
