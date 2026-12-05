#-----------------------------------------------------------------------------
# zcu106_hdmi.xdc: ZCU106 on-board HDMI 2.0 input and output (zcu106_hdmi)
# Pins from UG1244 table 3-29 and zcu106_rev1.0_20180210.xdc; GTH lanes of quad 223 are placed by the
# Video PHY Controller (CHANNEL_SITE X0Y0), their package pins need no constraint here.
#-----------------------------------------------------------------------------

### GT reference clocks (quad 223); the PHY retunes its PLLs for the pixel clock, 297 MHz is its nominal value
# MGTREFCLK0: Si5324 output = HDMI TX reference
set_property PACKAGE_PIN AD8 [get_ports hdmi_si5324_out_p]
create_clock -name tx_mgt_refclk -period 3.367 [get_ports hdmi_si5324_out_p]
# MGTREFCLK1: TMDS clock of the HDMI input
set_property PACKAGE_PIN AC10 [get_ports hdmi_rx_clk_p]
create_clock -name rx_mgt_refclk -period 3.367 [get_ports hdmi_rx_clk_p]

### TMDS clock lane of the HDMI output (DP159 IN_CLK, from the PL) and recovered RX clock (Si5324 CKIN1)
set_property PACKAGE_PIN G21 [get_ports hdmi_tx_lvds_out_p]
set_property IOSTANDARD LVDS [get_ports hdmi_tx_lvds_out_p]
set_property PACKAGE_PIN G14 [get_ports hdmi_rec_clock_p]
set_property IOSTANDARD LVDS [get_ports hdmi_rec_clock_p]

### HDMI sideband, bank 87 (3.3 V)
set_property PACKAGE_PIN N11 [get_ports {hdmi_tx_en[0]}]
set_property PACKAGE_PIN N13 [get_ports hdmi_tx_hpd]
set_property PACKAGE_PIN M10 [get_ports hdmi_rx_hpd]
set_property PACKAGE_PIN M8  [get_ports hdmi_rx_pwr_det]
set_property PACKAGE_PIN H8  [get_ports {hdmi_si5324_rst[0]}]
set_property PACKAGE_PIN G8  [get_ports hdmi_si5324_lol]
# DDC of the HDMI output (source side) and input (sink side)
set_property PACKAGE_PIN N8  [get_ports hdmi_tx_ddc_scl_io]
set_property PACKAGE_PIN N9  [get_ports hdmi_tx_ddc_sda_io]
set_property PACKAGE_PIN M9  [get_ports hdmi_rx_ddc_scl_io]
set_property PACKAGE_PIN M11 [get_ports hdmi_rx_ddc_sda_io]
# HDMI_CTL I2C: Si5324 (U108), DP159 (U94), TMDS181 (U19), EEPROM (U109)
set_property PACKAGE_PIN N12 [get_ports hdmi_ctl_iic_scl_io]
set_property PACKAGE_PIN P12 [get_ports hdmi_ctl_iic_sda_io]
set_property IOSTANDARD LVCMOS33 [get_ports {{hdmi_tx_en[0]} hdmi_tx_hpd hdmi_rx_hpd hdmi_rx_pwr_det {hdmi_si5324_rst[0]} hdmi_si5324_lol \
  hdmi_tx_ddc_scl_io hdmi_tx_ddc_sda_io hdmi_rx_ddc_scl_io hdmi_rx_ddc_sda_io hdmi_ctl_iic_scl_io hdmi_ctl_iic_sda_io}]
set_property PULLUP true [get_ports {hdmi_tx_ddc_scl_io hdmi_tx_ddc_sda_io hdmi_rx_ddc_scl_io hdmi_rx_ddc_sda_io hdmi_ctl_iic_scl_io hdmi_ctl_iic_sda_io}]

### Slow control signals are asynchronous to the video clocks
set_false_path -from [get_ports {hdmi_tx_hpd hdmi_rx_pwr_det hdmi_si5324_lol}]
set_false_path -to [get_ports {{hdmi_tx_en[0]} hdmi_rx_hpd {hdmi_si5324_rst[0]}}]
