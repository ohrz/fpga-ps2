/*
 * File       : pl-overlay.h
 * Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
 * Company    : OHRZ
 * Created    : 2026-10-24
 *
 * Building blocks of the PL device-tree overlays (firmware/targets/<board>/dts/overlay/*.dtsi),
 * included with #include "pl-overlay.h"; the overlays are run through the C preprocessor by
 * firmware/common/scripts/dtc-overlay.sh (make overlay, install-eth-ref-bundle.sh, co-simulation).
 *
 * The board overlay defines before the include:
 *   PL_CELLS  2 (ZynqMP: #address-cells/#size-cells 2) or 1 (Zynq-7000)
 *   PL_GIC    the interrupt controller: &gic where the base tree has __symbols__ (KR260),
 *             otherwise its phandle (0x05 ZCU106, 0x04 Zynq-7000 boards)
 *
 * Addresses are given as hex digits without 0x (they also form the unit address of the node).
 * Macro parameters start with _ so that they never replace a part of a property name.
 */
#ifndef PL_OVERLAY_H
#define PL_OVERLAY_H

#if PL_CELLS == 2
#define PL_REG(_a, _s)	0x0 _a 0x0 _s
#else
#define PL_REG(_a, _s)	_a _s
#endif

/* UIO name of a node (the co-simulation test and the UIO examples open the DMA by this name) */
#define UIO_NAME(_n)	linux,uio-name = _n;

/* TX shaper of eth_ring in Mbit/s (a property name with a comma cannot be a macro argument itself) */
#define TX_MAXRATE(_m)	konstantin,tx-maxrate-mbps = <_m>;

/* LED/button AXI GPIO of the *_vitis_platform_dma designs, as a UIO device */
#define KEST_GPIO(_addr)						\
	kest_gpio@_addr {						\
		compatible = "generic-uio";				\
		reg = <PL_REG(0x##_addr, 0x10000)>;			\
		status = "okay";					\
	}

/* the AXI DMA of the *_vitis_platform_dma designs, as a UIO device with its two interrupts
 * (SPI numbers); node is kest_dma or kest-dma (the boards differ), extra e.g. UIO_NAME(...) */
#define KEST_DMA(_node, _addr, _spi0, _spi1, _extra)			\
	_node@_addr {							\
		compatible = "generic-uio";				\
		reg = <PL_REG(0x##_addr, 0x10000)>;			\
		interrupt-parent = <PL_GIC>;				\
		interrupts = <0 _spi0 4>, <0 _spi1 4>;			\
		_extra							\
		status = "okay";					\
	}

/* a 10G port of the vhdl-axi-ethernet component (vhdl-components), driven by eth_ring:
 * MAC, PCS/SFP GPIO and SG DMA register blocks, DMA interrupts MM2S/S2MM (SPI), DMA address
 * bits, MAC address [xx xx xx xx xx xx]; extra: more properties (e.g. the TX shaper) */
#define ETH_RING_10G(_label, _compat, _mac, _pcs, _dma, _spi_mm2s, _spi_s2mm, _bits, _macaddr, _extra)	\
	_label: ethernet@_mac {						\
		compatible = _compat;					\
		reg = <PL_REG(0x##_mac, 0x1000)>, <PL_REG(0x##_pcs, 0x10000)>,	\
		      <PL_REG(0x##_dma, 0x1000)>;			\
		reg-names = "mac", "pcs", "dma";			\
		interrupt-parent = <PL_GIC>;				\
		interrupts = <0 _spi_mm2s 4>, <0 _spi_s2mm 4>;		\
		interrupt-names = "mm2s", "s2mm";			\
		phy-mode = "10gbase-r";					\
		konstantin,dma-addr-bits = <_bits>;			\
		local-mac-address = _macaddr;				\
		_extra							\
	}

#endif
