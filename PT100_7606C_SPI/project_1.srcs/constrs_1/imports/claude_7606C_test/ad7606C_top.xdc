# =============================================================================
# ad7606C_top 引脚约束
# 板卡：正点原子 启明星 ZYNQ7020 (xc7z020clg400-2)
# 接口：AD7606C SPI 串行模式
# =============================================================================

# ------------------------ 系统时钟 & 复位 ------------------------
set_property PACKAGE_PIN U18     [get_ports sys_clk_50M]
set_property IOSTANDARD LVCMOS33 [get_ports sys_clk_50M]

set_property PACKAGE_PIN N16     [get_ports sys_reset_n]
set_property IOSTANDARD LVCMOS33 [get_ports sys_reset_n]

# ------------------------ AD7606C SPI 接口 ------------------------
# 用户选定 J3 引脚，均为 Bank 34，LVCMOS33

# SPI 片选（低有效）
set_property PACKAGE_PIN N18     [get_ports ad7606_cs_n]
set_property IOSTANDARD LVCMOS33 [get_ports ad7606_cs_n]

# SPI 时钟（25MHz）
set_property PACKAGE_PIN P19     [get_ports ad7606_sclk]
set_property IOSTANDARD LVCMOS33 [get_ports ad7606_sclk]

# SPI 数据输入（DB7 = DOUT_A）
set_property PACKAGE_PIN T20     [get_ports ad7606_dout]
set_property IOSTANDARD LVCMOS33 [get_ports ad7606_dout]

# ADC 忙信号（输入）
set_property PACKAGE_PIN U20     [get_ports ad7606_busy]
set_property IOSTANDARD LVCMOS33 [get_ports ad7606_busy]

# 转换启动（输出）
set_property PACKAGE_PIN N17     [get_ports ad7606_convst]
set_property IOSTANDARD LVCMOS33 [get_ports ad7606_convst]

# =============================================================================
# 备用 GPIO 列表（如上述引脚冲突，可以从这里替换）
#
# Bank 34 可用引脚（LVCMOS33）：
#   T11 (B34_L1_P)    T10 (B34_L1_N)    T12 (B34_L2_P)
#   V12 (B34_L4_P)    W13 (B34_L4_N)    Y18 (B34_L17_P)
#   Y19 (B34_L17_N)   N17 (B34_L23_P)   P18 (B34_L23_N)
#   P15 (B34_L24_P)   P16 (B34_L24_N)
#
# Bank 35 可用引脚（LVCMOS33）：
#   G14 (B35_IO0)     J15 (B35_IO25)    C20 (B35_L1_P)
#   B20 (B35_L1_N)
# =============================================================================

# ------------------------ 时序约束 ------------------------
create_clock -period 20.000 -name sys_clk [get_ports sys_clk_50M]

# AD7606C SPI 相关路径不做严格约束（< 1MSPS 采样，时序极为宽松）
set_false_path -to [get_ports ad7606_dout]
set_false_path -to [get_ports ad7606_busy]
