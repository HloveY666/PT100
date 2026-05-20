/////////////////////////////////////////////////////////////////////////////////
// Company       : 芯路恒科技
// Web           : http://www.corecourse.cn
//
// Module Name   : ad7606C_top
// Description   : AD7606C 8通道16位ADC数据采集顶层模块（精简版，无以太网）
//                 时钟使用板载50MHz晶振，经PLL产生100MHz供ADC驱动模块使用
//                 Speed_Set 控制采样频率，默认 9999（约 10kSPS @100MHz）
//
// Dependencies  : AD7606C-16 BSTZ
/////////////////////////////////////////////////////////////////////////////////

module ad7606C_top(
    // 系统信号
    input  wire         sys_clk_50M,    // 板载50MHz时钟
    input  wire         sys_reset_n,    // 系统复位，低有效

    // AD7606C 并行接口
    output wire         ad7606_cs_n,    // 片选，低有效
    output wire         ad7606_rd_n,    // 读使能，低有效
    input  wire         ad7606_busy,    // 忙信号
    input  wire [15:0]  ad7606_db,      // 16位并行数据总线
    output wire [2:0]   ad7606_os,      // 过采样引脚
    output wire         ad7606_reset,   // ADC复位
    output wire         ad7606_convst,  // 转换开始

    // 采集状态
    output wire         conv_done,      // 一次8通道转换完成
    output wire         conv_active,    // 正在转换中

    // 通道1数据输出（仅CH1）
    output wire         ch1_valid,      // CH1数据有效（data_flag[0]）
    output wire [15:0]  ch1_data        // 通道1的16-bit ADC数据
);

    //===============================================================
    // 采样频率设定
    // 采样周期 = (Speed_Set + 1) / Clk频率
    // 默认 9999 @100MHz → 采样率 ≈ 10kSPS
    // 设为 99 @100MHz → 采样率 ≈ 1MSPS（AD7606C最大额定值）
    //===============================================================
    parameter [24:0] ADC_SPEED_SET = 25'd99;   // 1MSPS @100MHz

    wire clk_100M;
    wire pll_locked;
    wire reset_n;
    wire [7:0] data_flag_int;        // 8通道data_flag，只用bit0

    // 系统复位 + PLL锁定后释放
    assign reset_n = sys_reset_n && pll_locked;

    // 仅提取CH1有效标志
    assign ch1_valid = data_flag_int[0];

    //===============================================================
    // PLL / MMCM — 50MHz → 100MHz
    // ACX720 板载 50MHz 晶振，经 PLL 倍频至 100MHz 驱动 ADC
    //===============================================================
    clk_wiz_0 clk_gen (
        .clk_in1   (sys_clk_50M),
        .clk_out1  (clk_100M),      // 100MHz
        .reset    (sys_reset_n),
        .locked    (pll_locked)
    );

    //===============================================================
    // AD7606C 驱动模块
    //===============================================================
    ad7606C_driver u_ad7606C_driver (
        .Clk             (clk_100M),
        .Reset_n         (reset_n),
        .Go              (1'b1),            // 持续使能，由 trig 控制实际启动
        .Speed_Set       (ADC_SPEED_SET),

        .trig            (),
        .convst_o        (),
        .Conv_Done       (conv_done),
        .Conv            (conv_active),

        // AD7606C 硬件接口
        .ad7606_cs_n_o   (ad7606_cs_n),
        .ad7606_rd_n_o   (ad7606_rd_n),
        .ad7606_busy_i   (ad7606_busy),
        .ad7606_db_i     (ad7606_db),
        .ad7606_os_o     (ad7606_os),
        .ad7606_reset_o  (ad7606_reset),
        .ad7606_convst_o (ad7606_convst),

        // 只取CH1
        .data_flag       (data_flag_int),
        .data_mult_ch    (),
        .data1           (ch1_data),
        .data2           (),
        .data3           (),
        .data4           (),
        .data5           (),
        .data6           (),
        .data7           (),
        .data8           ()
    );

endmodule
