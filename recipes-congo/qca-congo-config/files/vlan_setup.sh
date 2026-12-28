#!/bin/sh
# SPDX-License-Identifier: ISC
# Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

# IPQ5424 VLAN21 testbed setup + modular DUT (Marina, RDK-B) helper in one file.
# Copy it to the DUT and the PC as needed.
#
# Testbed - run the section for the node you are on:  sh vlan_setup.sh dut|pc|check|down
#
# LAN PC (Ubuntu)                      DUT IPQ5424 RDK-B                                   RefAP (QCA)              iperf3 server
#  enp2s0    192.168.1.100 ── untagged ─ eth1 (10G) ─┬─ brlan0 192.168.1.1
#  enp2s0.21 192.168.46.10 ── tag 21  ── eth1.21 ────┴─ br21 192.168.46.1 ═NAT═ wlan0 192.168.20.213 ~~ 6 GHz ch37 EHT320 ~~ br-lan 192.168.20.20 ── 192.168.20.215 (10G)
#
# untagged (brlan0): policy table 100 + MASQUERADE out wlan0 too (route_up 0), so RefAP/server need no return route
# VLAN21  (br21)   : policy table 121 + MASQUERADE out wlan0 (route_up/fw_up below)
# All of it is runtime only (lost on reboot).
#
#   dut                         on the DUT: vlan_up + route_up (+NAT) for untagged (vid 0) and VLAN $VID, fw_up, flush ECM
#   pc                          on the LAN PC: enp2s0.$VID + source-based routes
#   check                       on the PC: ping/MTU matrix
#   down                        VLAN only (DUT or PC); untagged routes stay. Full revert with checks: vlan_revert_all.sh
#
# DUT sub-commands (each is an idempotent step). Assumes wlan0 (STA) is already associated with an IP and default route.
# VLAN ids / gateways / interface names are arguments or env.
#
#   vlan_up <vid> <gw>          $TRUNK.<vid> + br<vid> with <gw>/24;  vid 0 = untagged: the existing RDK LAN (owner of <gw>, e.g. 192.168.1.1) is used as is
#   vlan_down <vid>
#   route_up <vid> <uplink-if>  policy route + NAT + FORWARD for br<vid> out <uplink-if> (routed VLAN)
#   route_down <vid>
#   l2_up <vid> / l2_down <vid> bridged-only VLAN: no NAT, not routed out
#   fw_up <vid> / fw_down <vid> INPUT accept DHCP + ICMP on br<vid>
#   sap_up [vid] [gw]           SAP mode: bridge $TRUNK.<vid> + $SAP_IF in br<vid> (default 22, 192.168.51.1/24), RDK DHCP pool, firewall hook
#   sap_down [vid]
#   status | stop               stop = undo everything
# Env: TRUNK(eth1) STA_IF(wlan0) SAP_IF(wlan1)   Runtime only (the DHCP pool/firewall hook are re-applied by sysevent until reboot).

# ---- testbed constants (edit here if the lab addressing changes) ----
VID=21                  # VLAN id used for the tagged test path
VGW=192.168.46.1        # br21 (DUT): gateway of the VLAN subnet
PCV=192.168.46.10       # enp2s0.21 (PC): PC address inside the VLAN; iperf3 -B $PCV selects this path
STA=192.168.20.213      # wlan0 (DUT): STA address on the RefAP LAN (DHCP lease)
STA_NET=192.168.20.0/24 # RefAP LAN = on-link subnet behind wlan0 (RefAP + iperf3 server)
LGW=192.168.1.1         # brlan0 (DUT): untagged LAN gateway
SERVER=192.168.20.215   # iperf3 server
SAP_VID=22              # SAP mode: VLAN id bridged with the SAP interface
SAP_GW=192.168.51.1     # SAP mode: br22 address (DHCP gateway for the STAs on the SAP)
SAP_START=192.168.51.100  # SAP mode: DHCP pool
SAP_END=192.168.51.200
SAP_LEASE=43200

# ---- environment / state ----
TRUNK=${TRUNK:-eth1}        # DUT wired port that carries untagged + tagged traffic from the PC
STA_IF=${STA_IF:-wlan0}     # DUT Wi-Fi STA interface = uplink
SAP_IF=${SAP_IF:-wlan1}     # DUT Wi-Fi SAP interface bridged with $TRUNK.<vid> in SAP mode (VLAN22_AP)
RUN=/run/wifinet            # runtime state dir (root-only tmpfs, gone on reboot)
VLANS=$RUN/vlans            # lines: "<vid> <gw>", the vlans this script has brought up; also tells down() it runs on the DUT
# iptables INPUT accepts for a VLAN bridge, one "<proto> <match...>" per line (read by fw_up/fw_down)
FW_IN="udp -m udp --dport 67
icmp"

# ---- helpers ----
brn() {   # bridge of a vlan id; 0 = untagged -> the existing interface that holds the LAN gateway address
	if [ "$1" = 0 ]; then ip -o -4 addr show | awk -v g="$(gw_of 0)/" 'index($4,g)==1{print $2; exit}'; else echo br$1; fi
}
log() { echo "[wifinet] $*"; }
have_if() { [ -d /sys/class/net/$1 ]; }                                     # does interface $1 exist?
gw_of() { awk -v v="$1" '$1==v{print $2}' $VLANS 2>/dev/null; }             # gateway recorded for vlan id $1
net24() { echo "${1%.*}.0/24"; }                                            # 192.168.46.1 -> 192.168.46.0/24
unrule() { while ip rule del from $1 table $2 2>/dev/null; do :; done; }   # all copies, incl. duplicates from earlier runs

vlan_up() {   # $1 vid (0 = untagged: the existing RDK LAN bridge that owns <gw> is used as is, nothing is created or changed)  $2 gw
	[ -n "$2" ] || { log "usage: vlan_up <vid> <gw>"; return 1; }
	if [ "$1" = 0 ]; then
		grep -v "^0 " $VLANS > $VLANS.tmp 2>/dev/null; echo "0 $2" >> $VLANS.tmp; mv $VLANS.tmp $VLANS
		b=$(brn 0)
		[ -n "$b" ] || { log "ERROR: no interface has $2 (untagged LAN gateway)"; return 1; }
		log "untagged LAN: $b $2 (existing, not touched)"
		return 0
	fi
	# tagged VLAN: eth1.<vid> (802.1Q sub-interface) enslaved to a new bridge br<vid> that holds the gateway address
	ip link set $TRUNK up
	have_if $TRUNK.$1 || ip link add link $TRUNK name $TRUNK.$1 type vlan id $1
	have_if br$1 || brctl addbr br$1
	brctl stp br$1 off                          # no loops here; STP would only delay forwarding
	brctl addif br$1 $TRUNK.$1 2>/dev/null      # already a member on re-runs: ignore the error
	ip addr flush dev br$1                      # replace, not add: keeps re-runs idempotent
	ip addr add $2/24 dev br$1
	ip link set $TRUNK.$1 up
	ip link set br$1 up
	# record the vlan (replace any old line) so route_up/fw_up/stop_all can look up its gateway
	grep -v "^$1 " $VLANS > $VLANS.tmp 2>/dev/null; echo "$1 $2" >> $VLANS.tmp; mv $VLANS.tmp $VLANS
	log "br$1 $2/24 <- $TRUNK.$1"
}

vlan_down() {   # $1 vid: delete br<vid> and <trunk>.<vid> and forget the vlan (vid 0: only forget it)
	if [ "$1" = 0 ]; then       # existing LAN: nothing to remove
		grep -v "^0 " $VLANS > $VLANS.tmp 2>/dev/null; mv $VLANS.tmp $VLANS 2>/dev/null
		return 0
	fi
	have_if br$1 && { ip link set br$1 down; brctl delbr br$1; }
	have_if $TRUNK.$1 && ip link del $TRUNK.$1
	grep -v "^$1 " $VLANS > $VLANS.tmp 2>/dev/null; mv $VLANS.tmp $VLANS 2>/dev/null
	return 0
}

route_up() {   # $1 vid  $2 uplink. Source-based routing: traffic FROM the vlan subnet uses its own table (100+vid) out the uplink, with NAT
	gw=$(gw_of $1); [ -n "$gw" ] || { log "vlan $1 not up"; return 1; }
	b=$(brn $1); [ -n "$b" ] || { log "ERROR: no bridge for vlan $1"; return 1; }
	s=$(net24 $gw); t=$((100+$1)); up=$2; nh=$(cat $RUN/$up.gw 2>/dev/null)
	# take the real gateway from the main-table default route
	[ -n "$nh" ] || { nh=$(ip route show default dev $up 2>/dev/null | awk '{print $3; exit}'); [ -n "$nh" ] && echo $nh > $RUN/$up.gw; }
	echo $up > $RUN/uplink.$1                  # remembered so route_down removes the same NAT/FORWARD rules
	echo 1 > /proc/sys/net/ipv4/ip_forward
	ip route flush table $t 2>/dev/null        # rebuild the table from scratch on every run
	have_if $up || { log "WARN: $up missing - $s has no uplink"; return 1; }
	ip route add $s dev $b table $t            # replies to the vlan hosts go back out the bridge
	# uplink on-link subnet: without it hosts on the uplink LAN go via $nh, which hairpin-routes them (slow path, ~2G TCP cap)
	for r in $(ip -4 route show dev $up proto kernel scope link | awk '{print $1}'); do ip route replace $r dev $up table $t; done
	if [ -n "$nh" ]; then ip route add default via $nh dev $up table $t
	else ip route add unreachable default table $t; log "no default gateway on $up: only its on-link subnets are reachable (enough for the RefAP LAN)"; fi
	unrule $s $t
	ip rule add from $s table $t pref $t       # selector: packets sourced from the vlan subnet -> table $t
	# NAT so the RefAP/server see the DUT's wlan0 address and need no return route. -C checks first, so re-runs add no duplicates
	iptables -t nat -C POSTROUTING -s $s -o $up -j MASQUERADE 2>/dev/null \
		|| iptables -t nat -A POSTROUTING -s $s -o $up -j MASQUERADE
	# FORWARD: allow vlan -> uplink, and the return traffic of established flows
	iptables -C FORWARD -s $s -o $up -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -s $s -o $up -j ACCEPT
	iptables -C FORWARD -d $s -i $up -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null \
		|| iptables -I FORWARD 1 -d $s -i $up -m state --state ESTABLISHED,RELATED -j ACCEPT
	ip route flush cache 2>/dev/null
	log "$s -> table $t -> $up ${nh:+via $nh}"
}

_unroute() {   # $1 subnet $2 table $3 uplink: exact inverse of route_up (rule, table, NAT, FORWARD)
	unrule $1 $2
	ip route flush table $2 2>/dev/null
	iptables -t nat -D POSTROUTING -s $1 -o $3 -j MASQUERADE 2>/dev/null
	iptables -D FORWARD -s $1 -o $3 -j ACCEPT 2>/dev/null
	iptables -D FORWARD -d $1 -i $3 -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null
}

route_down() {   # $1 vid: undo route_up (uplink name comes from $RUN/uplink.<vid>, default $STA_IF)
	gw=$(gw_of $1); up=$(cat $RUN/uplink.$1 2>/dev/null); up=${up:-$STA_IF}
	[ -n "$gw" ] && _unroute $(net24 $gw) $((100+$1)) $up
	rm -f $RUN/uplink.$1; return 0
}

l2_up() {   # bridged VLAN: allow bridged frames, keep subnet from being routed out
	gw=$(gw_of $1); [ -n "$gw" ] || { log "vlan $1 not up"; return 1; }
	b=$(brn $1); [ -n "$b" ] || { log "ERROR: no bridge for vlan $1"; return 1; }
	t=$((100+$1)); s=$(net24 $gw)
	iptables -C FORWARD -i $b -o $b -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i $b -o $b -j ACCEPT
	ip route flush table $t 2>/dev/null
	ip route add $s dev $b table $t
	ip route add unreachable default table $t
	unrule $s $t
	ip rule add from $s table $t pref $t
	log "$s bridged in $b, no NAT"
}

l2_down() {
	gw=$(gw_of $1); iptables -D FORWARD -i $(brn $1) -o $(brn $1) -j ACCEPT 2>/dev/null
	[ -n "$gw" ] && { unrule $(net24 $gw) $((100+$1)); ip route flush table $((100+$1)) 2>/dev/null; }
	return 0
}

sap_up() {   # $1 vid (default $SAP_VID) $2 gw (default $SAP_GW): L2 bridge br<vid> = $TRUNK.<vid> + $SAP_IF, RDK dnsmasq pool, persistent INPUT accept. Idempotent
	v=${1:-$SAP_VID}; g=${2:-$SAP_GW}; b=br$v; hook=/nvram/br${v}_fw_hook.sh
	vlan_up $v $g || return 1
	if have_if $SAP_IF; then
		[ -d /sys/class/net/$b/brif/$SAP_IF ] || brctl addif $b $SAP_IF
		ip link set $SAP_IF up
	else
		log "WARN: $SAP_IF missing - start the SAP first, then re-run sap_up"
	fi
	# RDK regenerates dnsmasq.conf from sysevent pools: register $b as extra pool $v so it survives the regeneration
	p="$(sysevent get dhcp_server_current_pools)"
	echo "$p" | grep -qx "$v" || sysevent set dhcp_server_current_pools "$p
$v"
	sysevent set dhcp_server_${v}_enabled TRUE
	sysevent set dhcp_server_${v}_ipv4inst $v
	sysevent set dhcp_server_${v}_startaddr $SAP_START
	sysevent set dhcp_server_${v}_endaddr $SAP_END
	sysevent set dhcp_server_${v}_subnet 255.255.255.0
	sysevent set dhcp_server_${v}_leasetime $SAP_LEASE
	sysevent set ipv4_${v}-ifname $b
	sysevent set ipv4_${v}-status up
	sysevent set dhcp_server-restart
	# RDK firewall restart wipes iptables: a sysevent callback re-adds the accept after each restart
	printf '#!/bin/sh\nexport PATH=/usr/sbin:/usr/bin:/sbin:/bin\niptables -C INPUT -i %s -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -i %s -j ACCEPT\n' $b $b > $hook
	chmod +x $hook
	[ -s $RUN/sap.$v ] && sysevent rm_async $(cat $RUN/sap.$v) 2>/dev/null   # drop the callback of an earlier run: one callback per vlan
	sysevent async firewall-status $hook > $RUN/sap.$v     # async id, needed by sap_down; the file also marks the vlan as SAP for stop_all
	$hook
	# bridged SAP <-> wired traffic must pass FORWARD too (bridge-nf-call-iptables, RDK FORWARD policy)
	iptables -C FORWARD -i $b -o $b -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i $b -o $b -j ACCEPT
	echo 1 > /sys/kernel/debug/ecm/ecm_db/defunct_all 2>/dev/null
	log "SAP: $b $g/24 <- $TRUNK.$v + $SAP_IF, DHCP $SAP_START-$SAP_END"
}

sap_down() {   # $1 vid (default $SAP_VID): undo sap_up
	v=${1:-$SAP_VID}; b=br$v; hook=/nvram/br${v}_fw_hook.sh
	iptables -D INPUT -i $b -j ACCEPT 2>/dev/null
	iptables -D FORWARD -i $b -o $b -j ACCEPT 2>/dev/null
	[ -s $RUN/sap.$v ] && sysevent rm_async $(cat $RUN/sap.$v) 2>/dev/null
	rm -f $hook $RUN/sap.$v
	sysevent set dhcp_server_${v}_enabled FALSE
	sysevent set ipv4_${v}-status down
	p="$(sysevent get dhcp_server_current_pools | grep -vx "$v")"
	sysevent set dhcp_server_current_pools "$p"
	sysevent set dhcp_server-restart
	have_if $SAP_IF && brctl delif $b $SAP_IF 2>/dev/null
	vlan_down $v
	log "SAP: br$v removed"
}

fw_up() {   # $1 vid: open INPUT for DHCP + ICMP on br<vid> (the RDK default INPUT policy drops them); vid 0 needs nothing, RDK already allows brlan0
	if [ "$1" != 0 ]; then
		echo "$FW_IN" | while read proto rest; do
			iptables -C INPUT -i $(brn $1) -p $proto $rest -j ACCEPT 2>/dev/null \
				|| iptables -I INPUT 1 -i $(brn $1) -p $proto $rest -j ACCEPT
		done
	fi
	iptables -C INPUT -i $STA_IF -p icmp -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -i $STA_IF -p icmp -j ACCEPT   # ping (latency test) from the RefAP to the STA address
	log "INPUT: allow DHCP + ICMP on $(brn $1) and ICMP on $STA_IF"
}

fw_down() {   # $1 vid: remove the INPUT accepts added by fw_up
	[ "$1" != 0 ] && echo "$FW_IN" | while read proto rest; do
		iptables -D INPUT -i $(brn $1) -p $proto $rest -j ACCEPT 2>/dev/null
	done
	iptables -D INPUT -i $STA_IF -p icmp -j ACCEPT 2>/dev/null
	return 0
}

stop_all() {   # undo every vlan listed in $VLANS (routes, bridged rules, firewall, interfaces), then drop the state dir. Leaves wlan0 alone
	for vid in $(awk '{print $1}' $VLANS 2>/dev/null); do
		[ -e $RUN/sap.$vid ] && sap_down $vid
		route_down $vid; l2_down $vid; fw_down $vid; vlan_down $vid
	done
	rm -rf $RUN
	log "stopped"
}

status() {   # read-only overview: bridges, addresses, policy rules, STA association, NAT rules
	brctl show
	ip -br addr | grep -E "br[0-9]+|$TRUNK\.|$STA_IF"
	ip rule | grep -E "lookup 1[0-9][0-9]"
	wpa_cli_fig -p /var/run/wpa_supplicant -i $STA_IF status 2>/dev/null | grep -E "ssid|wpa_state|freq"
	iptables -t nat -S POSTROUTING | grep MASQ
	return 0
}

# ---- testbed sections ----

dut() {   # run on the DUT: bring up the untagged + tagged paths, both NATed out the STA
	rc=0
	{ vlan_up 0 $LGW && route_up 0 $STA_IF; } || rc=1     # untagged: existing brlan0, only NAT/policy route is added
	if vlan_up $VID $VGW; then
		route_up $VID $STA_IF || rc=1   # table 121 gets the on-link $STA_NET; a default via the $STA_IF gateway is added only if wlan0 has one (the lab STA has none)
		fw_up $VID
	else
		rc=1
	fi
	echo 1 > /sys/kernel/debug/ecm/ecm_db/defunct_all 2>/dev/null   # flush ECM/SFE accelerated flows so they are re-learned with the new routes
	ip route show table $((100+VID))  # must list "$STA_NET dev $STA_IF" - without it traffic to $SERVER hairpins via the RefAP (~2G TCP)
	# the RDK firewall reload (minutes after boot) drops the iptables rules; before each test:
	# iptables -w 10 -t nat -C POSTROUTING -s ${VGW%.*}.0/24 -o $STA_IF -j MASQUERADE || { sh $0 route_up $VID $STA_IF; sh $0 fw_up $VID; }
	return $rc
}

pc() {   # run on the LAN PC: add the tagged interface and the routes for both paths
	ip link show enp2s0.$VID >/dev/null 2>&1 || ip link add link enp2s0 name enp2s0.$VID type vlan id $VID
	ip addr replace $PCV/24 dev enp2s0.$VID
	ip link set enp2s0.$VID up
	# both paths share the destination, so source-based: VLAN21 when bound to $PCV, untagged otherwise
	ip route replace $STA_NET via 192.168.1.1 dev enp2s0                 # untagged (DHCP default 192.168.1.10 is another device)
	ip rule show | grep -q "from $PCV lookup $((100+VID))" || ip rule add from $PCV lookup $((100+VID)) pref $((100+VID))
	ip route replace $STA_NET via $VGW dev enp2s0.$VID table $((100+VID))  # VLAN21: iperf3 -B $PCV
}

check() {   # on the PC: reachability of DUT / STA / RefAP / server on both paths (-I selects the source = path), then a DF 1500 MTU probe
	for d in 192.168.1.1 $STA 192.168.20.20 $SERVER; do ping -c 2 -W 1 $d | tail -1 | sed "s#^#untagged $d: #"; done
	for d in $VGW $STA 192.168.20.20 $SERVER; do ping -c 2 -W 1 -I $PCV $d | tail -1 | sed "s#^#vlan$VID $d: #"; done
	ping -c 2 -M do -s 1472 -I $PCV $SERVER | tail -1 | sed "s#^#vlan$VID DF 1500: #"
	echo "iperf3 -c $SERVER -B $PCV -R -P 8 -t 20 -O 2    # VLAN21 DL;  -B 192.168.1.100 for untagged"
}

down() {   # VLAN + untagged NAT/policy route (PC: VLAN only). Full revert with checks: vlan_revert_all.sh
	if have_if br$VID || [ -s $VLANS ]; then   # DUT ($VLANS is only written by dut/vlan_up: still DUT after br$VID is gone)
		fw_down $VID; route_down $VID; vlan_down $VID; route_down 0; vlan_down 0
		rm -f $RUN/*.gw              # cached uplink gateways: re-read from the default route on the next route_up
	else                      # PC
		ip rule del from $PCV lookup $((100+VID)) 2>/dev/null; ip route flush table $((100+VID)) 2>/dev/null
		ip link del enp2s0.$VID 2>/dev/null
	fi
}

# ---- entry point: first argument selects the section or DUT sub-command; the rest is passed to it ----
# the helpers keep root-owned state files in $RUN: refuse a symlink or a dir owned by someone else
init_run() {
	umask 077
	export PATH=/sbin:/usr/sbin:/bin:/usr/bin:$PATH
	[ -L "$RUN" ] && { echo "refusing symlink $RUN" >&2; exit 1; }
	mkdir -p -m 700 "$RUN" && [ -O "$RUN" ] || { echo "bad state dir $RUN" >&2; exit 1; }
}
cmd=${1:-}; [ $# -gt 0 ] && shift
case "$cmd" in
pc|check) $cmd ;;
dut|down) init_run; $cmd ;;
vlan_up|vlan_down|route_up|route_down|l2_up|l2_down|fw_up|fw_down|sap_up|sap_down|status)
	init_run; $cmd "$@" ;;
stop) init_run; stop_all ;;
*) echo "usage: $0 dut|pc|check|down | vlan_up|vlan_down|route_up|route_down|l2_up|l2_down|fw_up|fw_down|sap_up|sap_down|status|stop"; exit 1 ;;
esac
