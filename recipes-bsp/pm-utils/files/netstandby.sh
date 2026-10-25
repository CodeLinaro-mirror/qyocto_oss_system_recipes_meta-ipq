#!/bin/sh

#
# Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
# SPDX-License-Identifier: ISC
#

board=$(cat /tmp/sysinfo/board_name 2>/dev/null)

ipq9574_enter_standby()
{
	# USB Power-down Sequence
	if [ -d /config/usb_gadget/g1 ]
	then
		echo "" > /config/usb_gadget/g1/UDC
	fi

	if [ -d /sys/module/dwc3_qcom ]
	then
		rmmod usb_f_qdss
		rmmod dwc3
		rmmod dwc3_qcom
		rmmod phy_qcom_qusb2
	fi
	sleep 2
}

ipq9574_exit_standby()
{
	# USB Power-UP Sequence
	if [ -e /lib/modules/$(uname -r)/kernel/drivers/usb/dwc3/dwc3-qcom.ko ]
	then
		modprobe phy-qcom-qusb2
		modprobe dwc3-qcom
		modprobe dwc3
		modprobe usb_f_qdss
	fi

	if [ -d /config/usb_gadget/g1 ]
	then
		echo "8a00000.dwc3" > /config/usb_gadget/g1/UDC
	fi
}

ipq5332_enter_standby()
{
	# USB Power-down Sequence
	if [ -d /config/usb_gadget/g1 ]
	then
		echo "" > /config/usb_gadget/g1/UDC
	fi

	if [ -d /sys/module/dwc3_qcom ]
	then
		rmmod usb_f_qdss
		rmmod dwc3
		rmmod dwc3_qcom
		rmmod phy_qca_uniphy
		rmmod phy_qca_m31
	fi
	sleep 2
}

ipq5332_exit_standby()
{
	# USB Power-UP Sequence
	if [ -e /lib/modules/$(uname -r)/kernel/drivers/usb/dwc3/dwc3-qcom.ko ]
	then
		modprobe phy-qca-uniphy
		modprobe phy-qca-m31
		modprobe dwc3-qcom
		modprobe dwc3
		modprobe usb_f_qdss
	fi

	if [ -d /config/usb_gadget/g1 ]
	then
		echo "8a00000.dwc3" > /config/usb_gadget/g1/UDC
	fi
}

ipq5424_enter_standby()
{
	# USB Power-down Sequence
	if [ -d /config/usb_gadget/g1 ]
	then
		echo "" > /config/usb_gadget/g1/UDC
	fi

	if [ -d /sys/module/dwc3_qcom ]
	then
		rmmod usb_f_qdss
		rmmod dwc3
		rmmod dwc3_qcom
		rmmod phy_qcom_qusb2
	fi
	sleep 2
}

ipq5424_exit_standby()
{
	# USB Power-UP Sequence
	if [ -e /lib/modules/$(uname -r)/kernel/drivers/usb/dwc3/dwc3-qcom.ko ]
	then
		modprobe phy-qcom-qusb2
		modprobe dwc3-qcom
		modprobe dwc3
		modprobe usb_f_qdss
	fi

	if [ -d /config/usb_gadget/g1 ]
	then
		echo "8a00000.dwc3" > /config/usb_gadget/g1/UDC
	fi
}

ipq5210_enter_standby()
{
	# USB Power-down Sequence
	if [ -d /config/usb_gadget/g1 ]
	then
		echo "" > /config/usb_gadget/g1/UDC
	fi

	if [ -d /sys/module/dwc3_qcom ]
	then
		rmmod usb_f_qdss
		rmmod dwc3
		rmmod dwc3_qcom
		rmmod phy_qcom_qusb2
	fi
	sleep 2
}

ipq5210_exit_standby()
{
	# USB Power-UP Sequence
	if [ -e /lib/modules/$(uname -r)/kernel/drivers/usb/dwc3/dwc3-qcom.ko ]
	then
		modprobe phy-qcom-qusb2
		modprobe dwc3-qcom
		modprobe dwc3
		modprobe usb_f_qdss
	fi

	if [ -d /config/usb_gadget/g1 ]
	then
		echo "8a00000.dwc3" > /config/usb_gadget/g1/UDC
	fi
}

ipq9650_enter_standby()
{
	# USB Power-down Sequence
	if [ -d /config/usb_gadget/g1 ]
	then
		echo "" > /config/usb_gadget/g1/UDC
	fi

	if [ -d /sys/module/dwc3_qcom ]
	then
		rmmod dwc3
		rmmod dwc3_qcom
		rmmod phy-qcom-usb-femto-hs
		rmmod phy-qcom-qmp-usb
	fi
	sleep 2
}

ipq9650_exit_standby()
{
	# USB Power-UP Sequence
	if [ -e /lib/modules/$(uname -r)/kernel/drivers/usb/dwc3/dwc3-qcom.ko ]
	then
		modprobe phy-qcom-usb-femto-hs
		modprobe phy-qcom-qmp-usb
		modprobe dwc3-qcom
		modprobe dwc3
	fi

	if [ -d /config/usb_gadget/g1 ]
	then
		echo "8a00000.dwc3" > /config/usb_gadget/g1/UDC
	fi
}

case "$1" in
	enter)
		case "$board" in
		qcom,ipq9574-* | ipq9574-*)
			ipq9574_enter_standby ;;
		qcom,ipq5332-* | ipq5332-*)
			ipq5332_enter_standby ;;
		qcom,ipq5424-* | ipq5424-*)
			ipq5424_enter_standby ;;
		qcom,ipq5210-* | ipq5210-*)
			ipq5210_enter_standby ;;
		qcom,ipq9650-* | ipq9650-*)
			ipq9650_enter_standby ;;
		esac ;;
	exit)
		case "$board" in
		qcom,ipq9574-* | ipq9574-*)
			ipq9574_exit_standby ;;
		qcom,ipq5332-* | ipq5332-*)
			ipq5332_exit_standby ;;
		qcom,ipq5424-* | ipq5424-*)
			ipq5424_exit_standby ;;
		qcom,ipq5210-* | ipq5210-*)
			ipq5210_exit_standby ;;
		qcom,ipq9650-* | ipq9650-*)
			ipq9650_exit_standby ;;
		esac ;;
esac
