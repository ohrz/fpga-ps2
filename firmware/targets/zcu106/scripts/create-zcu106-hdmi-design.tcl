# Generator for zcu106_hdmi: ZCU106 on-board HDMI 2.0 input and output (HDMI 2.0 Tx/Rx subsystem 3.2 +
# Video PHY Controller 2.2, 3 GTH lanes of quad 223), after the AMD example design for the ZCU106.
#
# Usage (cwd = firmware/build/zcu106/<ver>/hw):
#   vivado -mode batch -source create-zcu106-hdmi-design.tcl -tclargs <name> <xdc> <out.tcl> [vcu]
#   vivado -mode batch -source create-zcu106-hdmi-design.tcl -tclargs <name> <rm-clocks.xdc|-> <out-dir> rm <rp-stub.v> <make_rm_top.py> <glue.v> <jobs>
#
# Data path: HDMI RX SS -> frame buffer write -> DDR -> frame buffer read -> HDMI TX SS.
# The PS controls everything over AXI-Lite (HPM0_FPD) and the HDMI_CTL I2C bus (AXI IIC: Si5324, DP159, TMDS181).
#
# Variant "vcu" (zcu106_hdmi_vcu): HDMI RX SS -> VPSS (scaler only: RGB/4:4:4/4:2:2 -> 4:2:0, scaling) -> frame buffer
# write (NV12/NV16 added) -> DDR -> VCU encoder (H.264/H.265; ENC0/ENC1 on HP2/HP3, MCU on HPC0). The VCU PLL
# reference (33.333 MHz) comes from a clocking wizard on pl_clk0; VPSS and VCU resets are GPIO outputs 4 and 5.
#
# Variant "rm": the vcu design as a reconfigurable module (RM) of a framegrabber shell (ZCU106 as a
# PCIe framegrabber over XRT, a separate project, not part of this repository). No PS block: the RM block design has the RP
# boundary of the shell kit instead (rp_clk_ps0 = pl_clk0 100 MHz, rp_clk_ps1 = pl_clk1 300 MHz with their resets,
# M_AXI_PS = HPM0 window 0xA0000000 + 256 MiB, S_AXI_HP0..3 and S_AXI_HPC0 128 bit at 300 MHz, rp_irq_ps[7:0] =
# pl_ps_irq0), same register map and interrupts as zcu106_hdmi_vcu. The HDMI_CTL/DDC buses come out as _i/_o/_t
# signals: the shell owns the bank-87 IOBUFs (pass-through), ../rm/zcu106_hdmi_rm_glue.v connects them, the GT
# quad 223 pins, the reference clocks and the LVDS pairs to the RP module ports. The VCU MCU (32 bit) reaches the
# 128-bit HPC0 through a SmartConnect. The PS ports do not decode addresses in the shell (decoupler and register
# slice only): the frame buffers reach all of the PS DDR (CMA). Output: <out-dir>/<name>.dcp (out-of-context
# synthesis of module zcu_fg_rp, make_rm_top.py of the shell kit).
# rm with FX_KERNEL=<kernel> and FX_IP_REPO=<dir> (environment, ../rm/fx/build-fx.sh): an effect CU for the host
# (framegrabber shell), control on M_AXI_HOST (rp_clk_host, BAR0 0x1000000 = CU 0 of fg_package.py), memory
# through the HP0 SmartConnect (second slave port, crosses from rp_clk_host to 300 MHz) to the PS DDR.
# rm with FX_STREAM_IP=<dir> (IP of fx_stream): the stream effect between VPSS and frame buffer write (video clock),
# its registers on M_AXI_HOST through a SmartConnect (rp_clk_host -> 300 MHz), BAR0 0x1000000 (0x1010000 together
# with FX_KERNEL); FX_STREAM_TX=1 adds a second instance fx_tx between the frame buffer read and the HDMI TX (its
# registers after those of fx_stream). Every RM has register slices between the HP0/HP1 SmartConnects and the
# boundary.
lassign $argv name xdc out_tcl variant stub_v make_rm_top glue_v jobs
set rm [expr {$variant eq "rm"}]
set vcu [expr {$variant eq "vcu" || $rm}]
set fx [expr {$rm && [info exists ::env(FX_KERNEL)] && $::env(FX_KERNEL) ne ""}]
set fxs [expr {$rm && [info exists ::env(FX_STREAM_IP)] && $::env(FX_STREAM_IP) ne ""}]
set fxtx [expr {$fxs && [info exists ::env(FX_STREAM_TX)] && $::env(FX_STREAM_TX) eq "1"}]
set host_win [expr {$fx || $fxs}]
if {$rm} { file mkdir $out_tcl }

set part xczu7ev-ffvc1156-2-e
file delete -force $name
create_project $name ./$name -part $part
set_property board_part xilinx.com:zcu106:part0:2.6 [current_project]
if {$host_win} {
  set repos {}
  if {$fx} { lappend repos [file normalize $::env(FX_IP_REPO)] }
  if {$fxs} { lappend repos [file normalize $::env(FX_STREAM_IP)] }
  set_property ip_repo_paths $repos [current_project]
  update_ip_catalog
}
if {!$rm} {
  add_files -fileset constrs_1 -norecurse $xdc
} elseif {$xdc ne "-"} {
  # rm: clocks of the RM (GT reference clocks at the PHY's IBUFDS_GTE4) in the checkpoint, ahead of the IP
  # constraints that refer to them (impl_rm.tcl reads the RM's own XDC only after the RM checkpoint)
  add_files -fileset constrs_1 -norecurse $xdc
  set_property USED_IN_SYNTHESIS false [get_files $xdc]
  set_property PROCESSING_ORDER EARLY [get_files $xdc]
}

# rm: make_rm_top.py instantiates the wrapper as rm_wrapper
create_bd_design [expr {$rm ? "rm" : "design_1"}]

proc ip {vlnv name {props {}}} {
  set c [create_bd_cell -type ip -vlnv $vlnv $name]
  if {[llength $props]} { set_property -dict $props $c }
  return $c
}

# ---------------------------------------------------------------- processing system (rm: RP boundary ports)
if {!$rm} {
  set ps [ip xilinx.com:ip:zynq_ultra_ps_e:3.5 zynq_ps]
  apply_bd_automation -rule xilinx.com:bd_rule:zynq_ultra_ps_e -config {apply_board_preset 1} $ps
  set_property -dict [list \
    CONFIG.PSU__USE__M_AXI_GP0 1 CONFIG.PSU__USE__M_AXI_GP1 0 CONFIG.PSU__USE__M_AXI_GP2 0 \
    CONFIG.PSU__USE__S_AXI_GP2 1 CONFIG.PSU__USE__S_AXI_GP3 1 \
    CONFIG.PSU__SAXIGP2__DATA_WIDTH 128 CONFIG.PSU__SAXIGP3__DATA_WIDTH 128 \
    CONFIG.PSU__USE__IRQ0 1 \
    CONFIG.PSU__FPGA_PL0_ENABLE 1 CONFIG.PSU__FPGA_PL1_ENABLE 1 \
    CONFIG.PSU__CRL_APB__PL0_REF_CTRL__FREQMHZ 100 CONFIG.PSU__CRL_APB__PL1_REF_CTRL__FREQMHZ 300 \
  ] $ps
  if {$vcu} {
    # HP2/HP3 for the encoder ports, HPC0 for the VCU MCU
    set_property -dict [list CONFIG.PSU__USE__S_AXI_GP4 1 CONFIG.PSU__USE__S_AXI_GP5 1 CONFIG.PSU__USE__S_AXI_GP0 1 \
      CONFIG.PSU__SAXIGP4__DATA_WIDTH 128 CONFIG.PSU__SAXIGP5__DATA_WIDTH 128 CONFIG.PSU__SAXIGP0__DATA_WIDTH 32] $ps
  }
  set clk0 [get_bd_pins zynq_ps/pl_clk0]
  set clk1 [get_bd_pins zynq_ps/pl_clk1]
  set ps_lite [get_bd_intf_pins zynq_ps/M_AXI_HPM0_FPD]
  set ps_irq [get_bd_pins zynq_ps/pl_ps_irq0]
  foreach {k v} {hp0 S_AXI_HP0_FPD hp1 S_AXI_HP1_FPD hp2 S_AXI_HP2_FPD hp3 S_AXI_HP3_FPD hpc0 S_AXI_HPC0_FPD} {
    set hp($k) [get_bd_intf_pins -quiet zynq_ps/$v]
  }
} else {
  # RP boundary of the shell kit (names, widths and clocks as zcu_fg_rp_stub.v / rm_test.tcl of the shell kit)
  set ps_lite [create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:aximm_rtl:1.0 M_AXI_PS]
  set_property -dict [list CONFIG.PROTOCOL AXI4LITE CONFIG.ADDR_WIDTH 32 CONFIG.DATA_WIDTH 32 \
    CONFIG.HAS_PROT 1 CONFIG.FREQ_HZ 100000000] $ps_lite
  # HP0/HP1 (frame buffers, 64-bit addresses) and HPC0 (32-bit VCU MCU) behind a SmartConnect that adapts them to
  # the boundary (49-bit addresses, 128 bit, as rm_test.tcl of the shell kit). The VCU encoder ports (44 bit, 128 bit) go
  # to HP2/HP3 directly: the VCU sits in clock region X0Y0 between the PS and the static, with a single CLB column
  # of the RP next to it, and fabric logic on its 300-MHz ports does not meet timing (the shell registers the
  # ports on its side).
  foreach {k v} {hp2 S_AXI_HP2 hp3 S_AXI_HP3} {
    set hp($k) [create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 $v]
    # as vcu/M_AXI_ENC0/1 (the ID width follows the VCU; narrower address and ID than the stub: make_rm_top.py
    # fills them up)
    set_property -dict [list CONFIG.PROTOCOL AXI4 CONFIG.ADDR_WIDTH 44 CONFIG.DATA_WIDTH 128 \
      CONFIG.HAS_BURST 1 CONFIG.HAS_LOCK 1 CONFIG.HAS_QOS 1 CONFIG.HAS_REGION 1 CONFIG.HAS_CACHE 1 \
      CONFIG.HAS_PROT 1 CONFIG.FREQ_HZ 300000000] $hp($k)
  }
  foreach {k v} {hp0 S_AXI_HP0 hp1 S_AXI_HP1 hpc0 S_AXI_HPC0} {
    set p [create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 $v]
    # ID and USER widths follow the SmartConnect (narrower than the stub: make_rm_top.py fills them up)
    set_property -dict [list CONFIG.PROTOCOL AXI4 CONFIG.ADDR_WIDTH 49 CONFIG.DATA_WIDTH 128 \
      CONFIG.HAS_LOCK 1 CONFIG.HAS_QOS 1 CONFIG.HAS_REGION 0 CONFIG.HAS_CACHE 1 CONFIG.HAS_PROT 1 \
      CONFIG.FREQ_HZ 300000000] $p
    # hpc0: the VCU MCU port runs on rp_clk_ps0 (100 MHz, see the VCU), the SmartConnect crosses to 300 MHz
    # hp0 with an effect CU: its memory port is the second slave (rp_clk_host)
    ip xilinx.com:ip:smartconnect:1.0 ${k}_sc [list CONFIG.NUM_SI [expr {$k eq "hp0" && $fx ? 2 : 1}] CONFIG.NUM_MI 1 \
      CONFIG.NUM_CLKS [expr {$k eq "hpc0" || ($k eq "hp0" && $fx) ? 2 : 1}]]
    if {$k in {hp0 hp1}} {
      # register slice at the RP boundary: the boundary paths to the shell's register slices start and end in
      # registers (a SmartConnect FIFO behind the partition pin missed by 0.16 ns with fx_stream on kit 2i, the
      # test RM of the shell kit by 0.45 ns on HP3 with kit 2j: depends on the placement, so in every RM)
      ip xilinx.com:ip:axi_register_slice:2.1 ${k}_rs [list CONFIG.REG_AW 1 CONFIG.REG_AR 1 CONFIG.REG_W 1 \
        CONFIG.REG_R 1 CONFIG.REG_B 1]
      connect_bd_intf_net [get_bd_intf_pins ${k}_sc/M00_AXI] [get_bd_intf_pins ${k}_rs/S_AXI]
      connect_bd_intf_net [get_bd_intf_pins ${k}_rs/M_AXI] $p
    } else {
      connect_bd_intf_net [get_bd_intf_pins ${k}_sc/M00_AXI] $p
    }
    set hp($k) [get_bd_intf_pins ${k}_sc/S00_AXI]
  }
  foreach {n freq busifs} {ps0 100000000 M_AXI_PS ps1 300000000 S_AXI_HP0:S_AXI_HP1:S_AXI_HP2:S_AXI_HP3:S_AXI_HPC0} {
    set c [create_bd_port -dir I -type clk -freq_hz $freq rp_clk_$n]
    set r [create_bd_port -dir I -type rst rp_clk_${n}_resetn]
    set_property CONFIG.POLARITY ACTIVE_LOW $r
    set_property CONFIG.ASSOCIATED_BUSIF $busifs $c
    set_property CONFIG.ASSOCIATED_RESET rp_clk_${n}_resetn $c
  }
  set clk0 [get_bd_ports rp_clk_ps0]
  set clk1 [get_bd_ports rp_clk_ps1]
  set ps_irq [create_bd_port -dir O -from 7 -to 0 -type intr rp_irq_ps]
  if {$host_win} {
    set host [create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:aximm_rtl:1.0 M_AXI_HOST]
    set_property -dict [list CONFIG.PROTOCOL AXI4LITE CONFIG.ADDR_WIDTH 32 CONFIG.DATA_WIDTH 32 \
      CONFIG.HAS_PROT 1 CONFIG.FREQ_HZ 125000000] $host
    set c [create_bd_port -dir I -type clk -freq_hz 125000000 rp_clk_host]
    set r [create_bd_port -dir I -type rst rp_clk_host_resetn]
    set_property CONFIG.POLARITY ACTIVE_LOW $r
    set_property CONFIG.ASSOCIATED_BUSIF M_AXI_HOST $c
    set_property CONFIG.ASSOCIATED_RESET rp_clk_host_resetn $c
  }
}

# ---------------------------------------------------------------- resets, constants
set rst100 [ip xilinx.com:ip:proc_sys_reset:5.0 rst100]
set rst300 [ip xilinx.com:ip:proc_sys_reset:5.0 rst300]
connect_bd_net $clk0 [get_bd_pins rst100/slowest_sync_clk]
connect_bd_net $clk1 [get_bd_pins rst300/slowest_sync_clk]
if {!$rm} {
  connect_bd_net [get_bd_pins zynq_ps/pl_resetn0] [get_bd_pins rst100/ext_reset_in] [get_bd_pins rst300/ext_reset_in]
} else {
  connect_bd_net [get_bd_ports rp_clk_ps0_resetn] [get_bd_pins rst100/ext_reset_in]
  connect_bd_net [get_bd_ports rp_clk_ps1_resetn] [get_bd_pins rst300/ext_reset_in]
}
set vcc [ip xilinx.com:ip:xlconstant:1.1 vcc [list CONFIG.CONST_VAL 1 CONFIG.CONST_WIDTH 1]]
set gnd [ip xilinx.com:ip:xlconstant:1.1 gnd [list CONFIG.CONST_VAL 0 CONFIG.CONST_WIDTH 1]]

# ---------------------------------------------------------------- Video PHY Controller (GTH quad 223)
# TX reference: MGTREFCLK0 (Si5324 output), RX reference: MGTREFCLK1 (TMDS clock of the HDMI input)
set phy [ip xilinx.com:ip:vid_phy_controller:2.2 hdmi_phy [list \
  CONFIG.CHANNEL_SITE X0Y0 CONFIG.C_INPUT_PIXELS_PER_CLOCK 4 CONFIG.C_INT_HDMI_VER_CMPTBLE 3 \
  CONFIG.C_NIDRU false CONFIG.C_RX_PLL_SELECTION 0 CONFIG.C_RX_REFCLK_SEL 1 CONFIG.C_Rx_Protocol HDMI \
  CONFIG.C_TX_PLL_SELECTION 6 CONFIG.C_TX_REFCLK_SEL 0 CONFIG.C_Tx_Protocol HDMI \
  CONFIG.C_Txrefclk_Rdy_Invert true]]

# ---------------------------------------------------------------- HDMI subsystems (AXI4-Stream video, 4 pixels/clock)
set ssprops [list CONFIG.C_ADDR_WIDTH 10 CONFIG.C_HDMI_FAST_SWITCH true CONFIG.C_HDMI_VERSION 3 \
  CONFIG.C_HPD_INVERT false CONFIG.C_INCLUDE_HDCP_1_4 false CONFIG.C_INCLUDE_HDCP_2_2 false \
  CONFIG.C_INCLUDE_LOW_RESO_VID true CONFIG.C_INCLUDE_YUV420_SUP true CONFIG.C_INPUT_PIXELS_PER_CLOCK 4 \
  CONFIG.C_MAX_BITS_PER_COMPONENT 8 CONFIG.C_VALIDATION_ENABLE false CONFIG.C_VID_INTERFACE 0]
set tx [ip xilinx.com:ip:v_hdmi_tx_ss:3.2 hdmi_tx [concat $ssprops [list CONFIG.C_HYSTERESIS_LEVEL 12 CONFIG.C_VIDEO_MASK_ENABLE 1]]]
set rx [ip xilinx.com:ip:v_hdmi_rx_ss:3.2 hdmi_rx [concat $ssprops [list CONFIG.C_CD_INVERT true CONFIG.C_EDID_RAM_SIZE 256]]]

# ---------------------------------------------------------------- frame buffers
set fbfmt [list CONFIG.SAMPLES_PER_CLOCK 4 CONFIG.MAX_COLS 3840 CONFIG.MAX_ROWS 2160 CONFIG.MAX_DATA_WIDTH 8 \
  CONFIG.AXIMM_DATA_WIDTH 128 CONFIG.AXIMM_ADDR_WIDTH 64 CONFIG.HAS_RGB8 1 CONFIG.HAS_BGR8 1 CONFIG.HAS_RGBX8 1 CONFIG.HAS_BGRX8 1 \
  CONFIG.HAS_YUYV8 1 CONFIG.HAS_UYVY8 1 CONFIG.HAS_YUVX8 1 CONFIG.HAS_YUV8 1]
# semi-planar NV16/NV12 for the encoder
if {$vcu} { lappend fbfmt CONFIG.HAS_Y_UV8 1 CONFIG.HAS_Y_UV8_420 1 }
set fbwr [ip xilinx.com:ip:v_frmbuf_wr:3.0 frmbuf_wr $fbfmt]
set fbrd [ip xilinx.com:ip:v_frmbuf_rd:3.0 frmbuf_rd $fbfmt]

# ---------------------------------------------------------------- HDMI_CTL I2C and control GPIO
set iic [ip xilinx.com:ip:axi_iic:2.1 hdmi_ctl_iic_ip [list CONFIG.IIC_FREQ_KHZ 100]]
# outputs: 0 HDMI_TX_EN, 1 HDMI_SI5324_RST (high = device enabled), 2 frmbuf_rd reset_n, 3 frmbuf_wr reset_n
#          (vcu: 4 VPSS aresetn_ctrl, 5 vcu_resetn)
# inputs:  0 HDMI_RX_PWR_DET, 1 HDMI_TX_HPD, 2 HDMI_SI5324_LOL
set gpio_w [expr {$vcu ? 6 : 4}]
set gpio [ip xilinx.com:ip:axi_gpio:2.0 hdmi_ctrl_gpio [list \
  CONFIG.C_GPIO_WIDTH $gpio_w CONFIG.C_ALL_OUTPUTS 1 CONFIG.C_DOUT_DEFAULT [format 0x%08X [expr {(1 << $gpio_w) - 1}]] \
  CONFIG.C_IS_DUAL 1 CONFIG.C_GPIO2_WIDTH 3 CONFIG.C_ALL_INPUTS_2 1]]
proc slice1 {name bit} { return [ip xilinx.com:ip:xlslice:1.0 $name [list CONFIG.DIN_WIDTH $::gpio_w CONFIG.DIN_FROM $bit CONFIG.DIN_TO $bit CONFIG.DOUT_WIDTH 1]] }
set slices {s_tx_en 0 s_si_rst 1 s_fbrd_rst 2 s_fbwr_rst 3}
if {$vcu} { lappend slices s_vpss_rst 4 s_vcu_rst 5 }
foreach {n b} $slices {
  connect_bd_net [get_bd_pins hdmi_ctrl_gpio/gpio_io_o] [get_bd_pins [slice1 $n $b]/Din]
}
set cat_in [ip xilinx.com:ip:xlconcat:2.1 cat_gpio_in [list CONFIG.NUM_PORTS 3]]
connect_bd_net [get_bd_pins cat_gpio_in/dout] [get_bd_pins hdmi_ctrl_gpio/gpio2_io_i]

# ---------------------------------------------------------------- external ports
create_bd_port -dir I hdmi_si5324_out_p            ;# MGTREFCLK0 (Si5324 output, TX reference)
create_bd_port -dir I hdmi_si5324_out_n
create_bd_port -dir I hdmi_rx_clk_p                ;# MGTREFCLK1 (TMDS clock of the HDMI input)
create_bd_port -dir I hdmi_rx_clk_n
create_bd_port -dir I -from 2 -to 0 hdmi_rx_data_p
create_bd_port -dir I -from 2 -to 0 hdmi_rx_data_n
create_bd_port -dir O -from 2 -to 0 hdmi_tx_data_p
create_bd_port -dir O -from 2 -to 0 hdmi_tx_data_n
create_bd_port -dir O hdmi_tx_lvds_out_p           ;# TMDS clock lane of the DP159
create_bd_port -dir O hdmi_tx_lvds_out_n
create_bd_port -dir O hdmi_rec_clock_p             ;# RX TMDS clock to the Si5324 (clock recovery)
create_bd_port -dir O hdmi_rec_clock_n
create_bd_port -dir O hdmi_tx_en
create_bd_port -dir I hdmi_tx_hpd
create_bd_port -dir O hdmi_rx_hpd
create_bd_port -dir I hdmi_rx_pwr_det
create_bd_port -dir O hdmi_si5324_rst
create_bd_port -dir I hdmi_si5324_lol
if {!$rm} {
  create_bd_intf_port -mode Master -vlnv xilinx.com:interface:iic_rtl:1.0 hdmi_ctl_iic
  create_bd_intf_port -mode Master -vlnv xilinx.com:interface:iic_rtl:1.0 hdmi_tx_ddc
  create_bd_intf_port -mode Master -vlnv xilinx.com:interface:iic_rtl:1.0 hdmi_rx_ddc
}

# ---------------------------------------------------------------- PHY wiring
connect_bd_net [get_bd_ports hdmi_si5324_out_p] [get_bd_pins hdmi_phy/mgtrefclk0_pad_p_in]
connect_bd_net [get_bd_ports hdmi_si5324_out_n] [get_bd_pins hdmi_phy/mgtrefclk0_pad_n_in]
connect_bd_net [get_bd_ports hdmi_rx_clk_p] [get_bd_pins hdmi_phy/mgtrefclk1_pad_p_in]
connect_bd_net [get_bd_ports hdmi_rx_clk_n] [get_bd_pins hdmi_phy/mgtrefclk1_pad_n_in]
connect_bd_net [get_bd_ports hdmi_rx_data_p] [get_bd_pins hdmi_phy/phy_rxp_in]
connect_bd_net [get_bd_ports hdmi_rx_data_n] [get_bd_pins hdmi_phy/phy_rxn_in]
connect_bd_net [get_bd_pins hdmi_phy/phy_txp_out] [get_bd_ports hdmi_tx_data_p]
connect_bd_net [get_bd_pins hdmi_phy/phy_txn_out] [get_bd_ports hdmi_tx_data_n]
connect_bd_net [get_bd_pins hdmi_phy/tx_tmds_clk_p] [get_bd_ports hdmi_tx_lvds_out_p]
connect_bd_net [get_bd_pins hdmi_phy/tx_tmds_clk_n] [get_bd_ports hdmi_tx_lvds_out_n]
connect_bd_net [get_bd_pins hdmi_phy/rx_tmds_clk_p] [get_bd_ports hdmi_rec_clock_p]
connect_bd_net [get_bd_pins hdmi_phy/rx_tmds_clk_n] [get_bd_ports hdmi_rec_clock_n]
connect_bd_net [get_bd_ports hdmi_si5324_lol] [get_bd_pins hdmi_phy/tx_refclk_rdy] [get_bd_pins cat_gpio_in/In2]
connect_bd_net [get_bd_ports hdmi_rx_pwr_det] [get_bd_pins hdmi_rx/cable_detect] [get_bd_pins cat_gpio_in/In0]
connect_bd_net [get_bd_ports hdmi_tx_hpd] [get_bd_pins hdmi_tx/hpd] [get_bd_pins cat_gpio_in/In1]
connect_bd_net [get_bd_pins hdmi_rx/hpd] [get_bd_ports hdmi_rx_hpd]
connect_bd_net [get_bd_pins s_tx_en/Dout] [get_bd_ports hdmi_tx_en]
connect_bd_net [get_bd_pins s_si_rst/Dout] [get_bd_ports hdmi_si5324_rst]

connect_bd_intf_net [get_bd_intf_pins hdmi_phy/vid_phy_status_sb_tx] [get_bd_intf_pins hdmi_tx/SB_STATUS_IN]
connect_bd_intf_net [get_bd_intf_pins hdmi_phy/vid_phy_status_sb_rx] [get_bd_intf_pins hdmi_rx/SB_STATUS_IN]
foreach i {0 1 2} {
  connect_bd_intf_net [get_bd_intf_pins hdmi_tx/LINK_DATA${i}_OUT] [get_bd_intf_pins hdmi_phy/vid_phy_tx_axi4s_ch$i]
  connect_bd_intf_net [get_bd_intf_pins hdmi_phy/vid_phy_rx_axi4s_ch$i] [get_bd_intf_pins hdmi_rx/LINK_DATA${i}_IN]
}
connect_bd_net [get_bd_pins hdmi_phy/txoutclk] [get_bd_pins hdmi_phy/vid_phy_tx_axi4s_aclk] [get_bd_pins hdmi_tx/link_clk]
connect_bd_net [get_bd_pins hdmi_phy/rxoutclk] [get_bd_pins hdmi_phy/vid_phy_rx_axi4s_aclk] [get_bd_pins hdmi_rx/link_clk]
connect_bd_net [get_bd_pins hdmi_phy/tx_video_clk] [get_bd_pins hdmi_tx/video_clk]
connect_bd_net [get_bd_pins hdmi_phy/rx_video_clk] [get_bd_pins hdmi_rx/video_clk]
connect_bd_net [get_bd_pins vcc/dout] [get_bd_pins hdmi_phy/vid_phy_tx_axi4s_aresetn] [get_bd_pins hdmi_phy/vid_phy_rx_axi4s_aresetn]
connect_bd_net [get_bd_pins hdmi_rx/fid] [get_bd_pins hdmi_tx/fid]
if {!$rm} {
  connect_bd_intf_net [get_bd_intf_pins hdmi_tx/DDC_OUT] [get_bd_intf_ports hdmi_tx_ddc]
  connect_bd_intf_net [get_bd_intf_pins hdmi_rx/DDC_OUT] [get_bd_intf_ports hdmi_rx_ddc]
  connect_bd_intf_net [get_bd_intf_pins hdmi_ctl_iic_ip/IIC] [get_bd_intf_ports hdmi_ctl_iic]
} else {
  # the shell owns the IOBUFs: <bus>_scl_i/_o/_t, <bus>_sda_i/_o/_t (../rm/zcu106_hdmi_rm_glue.v)
  foreach {bus intf} {hdmi_tx_ddc hdmi_tx/DDC_OUT hdmi_rx_ddc hdmi_rx/DDC_OUT hdmi_ctl_iic hdmi_ctl_iic_ip/IIC} {
    foreach pin [get_bd_pins -of_objects [get_bd_intf_pins $intf]] {
      if {![regexp {(scl|sda)_(i|o|t)$} [get_property NAME $pin] -> line dir]} { error "IIC pin $pin" }
      set port [create_bd_port -dir [expr {$dir eq "i" ? "I" : "O"}] ${bus}_${line}_$dir]
      connect_bd_net $port $pin
    }
  }
}

# video path
if {$vcu} {
  # VPSS scaler only: colour space conversion and chroma resampling to 4:2:0 (NV12 for the encoder), scaling
  ip xilinx.com:ip:v_proc_ss:2.3 vpss [list CONFIG.C_TOPOLOGY 0 CONFIG.C_SAMPLES_PER_CLK 4 CONFIG.C_MAX_DATA_WIDTH 8 \
    CONFIG.C_ENABLE_CSC true CONFIG.C_COLORSPACE_SUPPORT 0 CONFIG.C_MAX_COLS 3840 CONFIG.C_MAX_ROWS 2160]
  connect_bd_intf_net [get_bd_intf_pins hdmi_rx/VIDEO_OUT] [get_bd_intf_pins vpss/s_axis]
  if {$fxs} {
    # stream effect in the capture path (luma of the VPSS output, registers from the host)
    create_bd_cell -type ip -vlnv [get_ipdefs -filter "NAME == fx_stream"] fx_stream
    connect_bd_intf_net [get_bd_intf_pins vpss/m_axis] [get_bd_intf_pins fx_stream/s_axis]
    connect_bd_intf_net [get_bd_intf_pins fx_stream/m_axis] [get_bd_intf_pins frmbuf_wr/s_axis_video]
  } else {
    connect_bd_intf_net [get_bd_intf_pins vpss/m_axis] [get_bd_intf_pins frmbuf_wr/s_axis_video]
  }
} else {
  connect_bd_intf_net [get_bd_intf_pins hdmi_rx/VIDEO_OUT] [get_bd_intf_pins frmbuf_wr/s_axis_video]
}
if {$fxtx} {
  # stream effect in the output path (RGB from the frame buffer read: fmt 2, every component)
  create_bd_cell -type ip -vlnv [get_ipdefs -filter "NAME == fx_stream"] fx_tx
  connect_bd_intf_net [get_bd_intf_pins frmbuf_rd/m_axis_video] [get_bd_intf_pins fx_tx/s_axis]
  connect_bd_intf_net [get_bd_intf_pins fx_tx/m_axis] [get_bd_intf_pins hdmi_tx/VIDEO_IN]
} else {
  connect_bd_intf_net [get_bd_intf_pins frmbuf_rd/m_axis_video] [get_bd_intf_pins hdmi_tx/VIDEO_IN]
}
connect_bd_intf_net [get_bd_intf_pins frmbuf_wr/m_axi_mm_video] $hp(hp0)
connect_bd_intf_net [get_bd_intf_pins frmbuf_rd/m_axi_mm_video] $hp(hp1)

# ---------------------------------------------------------------- VCU (encoder only)
if {$vcu} {
  # input frequency as the PS really generates it (99.99 MHz), otherwise validation fails
  set f0 [format %.6f [expr {[get_property CONFIG.FREQ_HZ $clk0] / 1e6}]]
  # rm: rp_clk_ps0 is a global clock of the shell, a BUFG on it inside the RP violates the DFX clock rules
  ip xilinx.com:ip:clk_wiz:6.0 vcu_pll_ref [list CONFIG.PRIM_IN_FREQ $f0 \
    CONFIG.PRIM_SOURCE [expr {$rm ? "No_buffer" : "Global_buffer"}] \
    CONFIG.CLKOUT1_REQUESTED_OUT_FREQ 33.333 CONFIG.USE_LOCKED false CONFIG.USE_RESET false]
  ip xilinx.com:ip:vcu:1.2 vcu [list CONFIG.ENABLE_ENCODER TRUE CONFIG.ENABLE_DECODER FALSE \
    CONFIG.AXI_ENC_CLK 300 CONFIG.AXI_MCU_CLK [expr {$rm ? 100 : 300}] CONFIG.PLL_CLK 33.333]
  connect_bd_net $clk0 [get_bd_pins vcu_pll_ref/clk_in1]
  connect_bd_net [get_bd_pins vcu_pll_ref/clk_out1] [get_bd_pins vcu/pll_ref_clk]
  connect_bd_intf_net [get_bd_intf_pins vcu/M_AXI_ENC0] $hp(hp2)
  connect_bd_intf_net [get_bd_intf_pins vcu/M_AXI_ENC1] $hp(hp3)
  connect_bd_intf_net [get_bd_intf_pins vcu/M_AXI_MCU] $hp(hpc0)
  connect_bd_net [get_bd_pins s_vcu_rst/Dout] [get_bd_pins vcu/vcu_resetn]
  connect_bd_net [get_bd_pins s_vpss_rst/Dout] [get_bd_pins vpss/aresetn_ctrl]
}

# ---------------------------------------------------------------- AXI-Lite (HPM0) and clocks
set lite {hdmi_phy/vid_phy_axi4lite hdmi_rx/S_AXI_CPU_IN hdmi_tx/S_AXI_CPU_IN frmbuf_wr/s_axi_CTRL frmbuf_rd/s_axi_CTRL hdmi_ctl_iic_ip/S_AXI hdmi_ctrl_gpio/S_AXI}
if {$vcu} { lappend lite vpss/s_axi_ctrl vcu/S_AXI_LITE }
set sc [ip xilinx.com:ip:smartconnect:1.0 axi_lite_sc [list CONFIG.NUM_SI 1 CONFIG.NUM_MI [llength $lite] CONFIG.NUM_CLKS 2]]
connect_bd_intf_net $ps_lite [get_bd_intf_pins axi_lite_sc/S00_AXI]
set mi 0
foreach {pin} $lite {
  connect_bd_intf_net [get_bd_intf_pins axi_lite_sc/M[format %02d $mi]_AXI] [get_bd_intf_pins $pin]
  incr mi
}
# clk100: AXI-Lite, DRP, sideband, subsystem control; clk300: video stream and frame buffers
# PS port clocks (none in rm: the shell clocks its side of the boundary)
set ps_aclk0 [expr {$rm ? {} : [get_bd_pins zynq_ps/maxihpm0_fpd_aclk]}]
set ps_aclk1 [expr {$rm ? {} : [list [get_bd_pins zynq_ps/saxihp0_fpd_aclk] [get_bd_pins zynq_ps/saxihp1_fpd_aclk]]}]
connect_bd_net $clk0 {*}$ps_aclk0 [get_bd_pins axi_lite_sc/aclk] \
  [get_bd_pins hdmi_phy/vid_phy_axi4lite_aclk] [get_bd_pins hdmi_phy/vid_phy_sb_aclk] [get_bd_pins hdmi_phy/drpclk] \
  [get_bd_pins hdmi_rx/s_axi_cpu_aclk] [get_bd_pins hdmi_tx/s_axi_cpu_aclk] \
  [get_bd_pins hdmi_ctl_iic_ip/s_axi_aclk] [get_bd_pins hdmi_ctrl_gpio/s_axi_aclk]
connect_bd_net $clk1 [get_bd_pins axi_lite_sc/aclk1] {*}$ps_aclk1 \
  [get_bd_pins frmbuf_wr/ap_clk] [get_bd_pins frmbuf_rd/ap_clk] \
  [get_bd_pins hdmi_rx/s_axis_video_aclk] [get_bd_pins hdmi_tx/s_axis_video_aclk]
connect_bd_net [get_bd_pins rst100/peripheral_aresetn] [get_bd_pins axi_lite_sc/aresetn] \
  [get_bd_pins hdmi_phy/vid_phy_axi4lite_aresetn] [get_bd_pins hdmi_phy/vid_phy_sb_aresetn] \
  [get_bd_pins hdmi_rx/s_axi_cpu_aresetn] [get_bd_pins hdmi_tx/s_axi_cpu_aresetn] \
  [get_bd_pins hdmi_ctl_iic_ip/s_axi_aresetn] [get_bd_pins hdmi_ctrl_gpio/s_axi_aresetn]
connect_bd_net [get_bd_pins rst300/peripheral_aresetn] [get_bd_pins hdmi_rx/s_axis_video_aresetn] [get_bd_pins hdmi_tx/s_axis_video_aresetn]
if {$rm} {
  foreach k {hp0 hp1 hpc0} {
    connect_bd_net [expr {$k eq "hpc0" ? $clk0 : $clk1}] [get_bd_pins ${k}_sc/aclk]
    connect_bd_net [get_bd_pins rst300/peripheral_aresetn] [get_bd_pins ${k}_sc/aresetn]
    if {$k in {hp0 hp1}} {
      connect_bd_net $clk1 [get_bd_pins ${k}_rs/aclk]
      connect_bd_net [get_bd_pins rst300/peripheral_aresetn] [get_bd_pins ${k}_rs/aresetn]
    }
  }
  connect_bd_net $clk1 [get_bd_pins hpc0_sc/aclk1]
}
if {$host_win} {
  set clk_host [get_bd_ports rp_clk_host]
  set rst_host [ip xilinx.com:ip:proc_sys_reset:5.0 rst_host]
  connect_bd_net $clk_host [get_bd_pins rst_host/slowest_sync_clk]
  connect_bd_net [get_bd_ports rp_clk_host_resetn] [get_bd_pins rst_host/ext_reset_in]
  # register slaves of the host window in BAR0 order (0x1000000 + n * 0x10000)
  set host_slaves {}
  if {$fx} { lappend host_slaves fx_cu/s_axi_control }
  if {$fxs} { lappend host_slaves fx_stream/s_axi_control }
  if {$fxtx} { lappend host_slaves fx_tx/s_axi_control }
}
if {$fxs} {
  # a SmartConnect spreads M_AXI_HOST (rp_clk_host) over the slaves, fx_stream on the video clock (aclk1)
  ip xilinx.com:ip:smartconnect:1.0 host_sc [list CONFIG.NUM_SI 1 CONFIG.NUM_MI [llength $host_slaves] CONFIG.NUM_CLKS 2]
  connect_bd_intf_net [get_bd_intf_ports M_AXI_HOST] [get_bd_intf_pins host_sc/S00_AXI]
  set i 0
  foreach sl $host_slaves {
    connect_bd_intf_net [get_bd_intf_pins host_sc/[format M%02d_AXI $i]] [get_bd_intf_pins $sl]
    incr i
  }
  connect_bd_net $clk_host [get_bd_pins host_sc/aclk]
  connect_bd_net $clk1 [get_bd_pins host_sc/aclk1] [get_bd_pins fx_stream/ap_clk]
  if {$fxtx} { connect_bd_net $clk1 [get_bd_pins fx_tx/ap_clk] }
  connect_bd_net [get_bd_pins rst_host/peripheral_aresetn] [get_bd_pins host_sc/aresetn]
}
if {$fx} {
  # effect CU on the host clock: control from M_AXI_HOST, memory through hp0_sc (S01, aclk1 = host clock)
  set cu [create_bd_cell -type ip -vlnv [get_ipdefs -filter "NAME == $::env(FX_KERNEL)"] fx_cu]
  if {!$fxs} { connect_bd_intf_net [get_bd_intf_ports M_AXI_HOST] [get_bd_intf_pins fx_cu/s_axi_control] }
  connect_bd_intf_net [get_bd_intf_pins fx_cu/m_axi_gmem] [get_bd_intf_pins hp0_sc/S01_AXI]
  connect_bd_net $clk_host [get_bd_pins fx_cu/ap_clk] [get_bd_pins hp0_sc/aclk1]
  connect_bd_net [get_bd_pins rst_host/peripheral_aresetn] [get_bd_pins fx_cu/ap_rst_n]
}
if {$vcu} {
  # rm: the MCU port on 100 MHz (low bandwidth; far from the VCU in the RP, see the HP ports)
  set mcu100 {}; set mcu300 {}
  if {$rm} { lappend mcu100 [get_bd_pins vcu/m_axi_mcu_aclk] } else { lappend mcu300 [get_bd_pins vcu/m_axi_mcu_aclk] }
  connect_bd_net $clk0 [get_bd_pins vpss/aclk_ctrl] [get_bd_pins vcu/s_axi_lite_aclk] {*}$mcu100
  connect_bd_net $clk1 [get_bd_pins vpss/aclk_axis] \
    [get_bd_pins vcu/m_axi_enc_aclk] {*}$mcu300
  if {!$rm} {
    connect_bd_net $clk1 [get_bd_pins zynq_ps/saxihp2_fpd_aclk] [get_bd_pins zynq_ps/saxihp3_fpd_aclk] [get_bd_pins zynq_ps/saxihpc0_fpd_aclk]
  }
  # the decoder is disabled, its AXI clock pin still exists
  if {[llength [get_bd_pins -quiet vcu/m_axi_dec_aclk]]} { connect_bd_net $clk1 [get_bd_pins vcu/m_axi_dec_aclk] }
}
# audio is not used: park the audio stream clocks and resets on the control domain
connect_bd_net $clk0 [get_bd_pins hdmi_tx/s_axis_audio_aclk] [get_bd_pins hdmi_rx/s_axis_audio_aclk]
connect_bd_net [get_bd_pins rst100/peripheral_aresetn] [get_bd_pins hdmi_tx/s_axis_audio_aresetn] [get_bd_pins hdmi_rx/s_axis_audio_aresetn]
# frame buffer resets come from the control GPIO (the xilinx-frmbuf driver requires a reset-gpio)
connect_bd_net [get_bd_pins s_fbrd_rst/Dout] [get_bd_pins frmbuf_rd/ap_rst_n]
connect_bd_net [get_bd_pins s_fbwr_rst/Dout] [get_bd_pins frmbuf_wr/ap_rst_n]
# the stream effect resets with the video clock only: its registers (set by the host) must survive the stream
# restarts, in which the capture driver resets the frame buffer write; it resynchronises on TUSER itself
if {$fxs} { connect_bd_net [get_bd_pins rst300/peripheral_aresetn] [get_bd_pins fx_stream/ap_rst_n] }
if {$fxtx} { connect_bd_net [get_bd_pins rst300/peripheral_aresetn] [get_bd_pins fx_tx/ap_rst_n] }

# ---------------------------------------------------------------- interrupts
set irq [ip xilinx.com:ip:xlconcat:2.1 irq_cat [list CONFIG.NUM_PORTS [expr {$rm ? 8 : $vcu ? 7 : 6}]]]
# rm: rp_irq_ps is 8 bit wide, bit 7 unused
if {$rm} { connect_bd_net [get_bd_pins gnd/dout] [get_bd_pins irq_cat/In7] }
if {$vcu} { connect_bd_net [get_bd_pins vcu/vcu_host_interrupt] [get_bd_pins irq_cat/In6] }
connect_bd_net [get_bd_pins hdmi_phy/irq] [get_bd_pins irq_cat/In0]
connect_bd_net [get_bd_pins hdmi_rx/irq] [get_bd_pins irq_cat/In1]
connect_bd_net [get_bd_pins hdmi_tx/irq] [get_bd_pins irq_cat/In2]
connect_bd_net [get_bd_pins frmbuf_wr/interrupt] [get_bd_pins irq_cat/In3]
connect_bd_net [get_bd_pins frmbuf_rd/interrupt] [get_bd_pins irq_cat/In4]
connect_bd_net [get_bd_pins hdmi_ctl_iic_ip/iic2intc_irpt] [get_bd_pins irq_cat/In5]
connect_bd_net [get_bd_pins irq_cat/dout] $ps_irq

# ---------------------------------------------------------------- addresses
assign_bd_address

# fixed register map (HPM0_FPD window 0xA0000000; rm: the same window behind M_AXI_PS)
set ps_space [expr {$rm ? [get_bd_addr_spaces M_AXI_PS] : [get_bd_addr_spaces zynq_ps/Data]}]
set map {
  hdmi_phy/vid_phy_axi4lite/Reg 0x00000
  hdmi_rx/S_AXI_CPU_IN/Reg 0x10000
  hdmi_tx/S_AXI_CPU_IN/Reg 0x20000
  frmbuf_wr/s_axi_CTRL/Reg 0x40000
  frmbuf_rd/s_axi_CTRL/Reg 0x50000
  hdmi_ctl_iic_ip/S_AXI/Reg 0x60000
  hdmi_ctrl_gpio/S_AXI/Reg 0x70000
}
if {$vcu} { lappend map vpss/s_axi_ctrl/Reg 0x80000 vcu/S_AXI_LITE/Reg 0x100000 }
foreach {seg off} $map {
  set s [get_bd_addr_segs -quiet $seg]
  # slave segment names differ between IPs: fall back to the segment of the interface
  if {![llength $s]} { set s [get_bd_addr_segs -of_objects [get_bd_intf_pins [file dirname $seg]]] }
  assign_bd_address -offset [expr {0xA0000000 + $off}] -range [get_property RANGE [lindex [get_bd_addr_segs -of_objects $ps_space -filter "NAME =~ *[lindex [split $seg /] 0]_*"] 0]] \
    -target_address_space $ps_space $s -force
}
if {$rm} {
  # masters on the PS ports: low 4 GiB (the shell passes every address to the PS)
  foreach {intf port} {frmbuf_wr/m_axi_mm_video S_AXI_HP0 frmbuf_rd/m_axi_mm_video S_AXI_HP1
                       vcu/M_AXI_ENC0 S_AXI_HP2 vcu/M_AXI_ENC1 S_AXI_HP3 vcu/M_AXI_MCU S_AXI_HPC0} {
    assign_bd_address -offset 0x0 -range 4G -target_address_space [get_bd_addr_spaces -of_objects [get_bd_intf_pins $intf]] \
      [get_bd_addr_segs $port/Reg] -force
  }
}
if {$host_win} {
  # CU n of the host window at AXI 0xC1000000 + n * 0x10000 = BAR0 0x1000000 + n * 0x10000 (rm_test.tcl of the shell kit)
  set i 0
  foreach sl $host_slaves {
    assign_bd_address -offset [expr {0xC1000000 + $i * 0x10000}] -range 64K -target_address_space \
      [get_bd_addr_spaces M_AXI_HOST] [get_bd_addr_segs -of_objects [get_bd_intf_pins $sl]] -force
    incr i
  }
}
if {$fx} {
  # memory of the effect CU: low 4 GiB on HP0
  assign_bd_address -offset 0x0 -range 4G -target_address_space [get_bd_addr_spaces -of_objects [get_bd_intf_pins fx_cu/m_axi_gmem]] \
    [get_bd_addr_segs S_AXI_HP0/Reg] -force
}
validate_bd_design
save_bd_design
if {$rm} {
  # out-of-context synthesis of the RM top zcu_fg_rp (as rm_test.tcl of the shell kit)
  set out_dir [file normalize $out_tcl]
  set bd_file [get_files rm.bd]
  generate_target all $bd_file
  set wrapper [make_wrapper -files $bd_file -top -force]
  set rm_top [file join $out_dir zcu_fg_rp_$name.v]
  exec -ignorestderr python3 $make_rm_top $stub_v $wrapper $glue_v $rm_top
  add_files -norecurse [list $wrapper $rm_top]
  set_property top zcu_fg_rp [current_fileset]
  set_property -name {STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS} -value {-mode out_of_context} -objects [get_runs synth_1]
  update_compile_order -fileset sources_1
  launch_runs synth_1 -jobs $jobs
  wait_on_run synth_1
  if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    error "RM synthesis failed: [get_property STATUS [get_runs synth_1]]"
  }
  open_run synth_1
  report_utilization -file [file join $out_dir ${name}_synth_utilization.rpt]
  write_checkpoint -force [file join $out_dir $name.dcp]
  puts "ZCU_FG_RM_SYNTH=[file join $out_dir $name.dcp]"
  close_project
  return
}
add_files -norecurse [make_wrapper -files [get_files design_1.bd] -top]
set_property top design_1_wrapper [current_fileset]
update_compile_order -fileset sources_1

foreach s [get_bd_addr_segs -of_objects [get_bd_addr_spaces zynq_ps/Data] *] { puts "SEG [get_property NAME $s] offset=[get_property OFFSET $s] range=[get_property RANGE $s]" }
write_project_tcl -force -paths_relative_to [pwd] $out_tcl
set fh [open $out_tcl r]; set txt [read $fh]; close $fh
set txt [string map [list "set origin_dir \"[pwd]\"" "set origin_dir \".\""] $txt]
set fh [open $out_tcl w]; puts -nonewline $fh $txt; close $fh
close_project
