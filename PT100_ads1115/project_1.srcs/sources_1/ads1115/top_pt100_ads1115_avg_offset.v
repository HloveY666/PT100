`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: top_pt100_ads1115_avg_offset
// Description:
//   ADS1115 + PT100 ROM 查表顶层（带温度校准）
//   将 ADS1115 I2C 驱动、均值滤波、ROM 查表、温度校准串接为完整采集链路。
//
//   校准公式：T_cal = T_raw × CAL_GAIN / 10000 + CAL_OFFSET
//     - 纯偏移场景：CAL_GAIN = 10000，CAL_OFFSET = -ΔT × 10000
//     - 两点校准场景：解出 gain/offset 后分别填入
//
//   AVG_SHIFT = 6 →  64 点平均
//   AVG_SHIFT = 7 → 128 点平均
//   AVG_SHIFT = 8 → 256 点平均
//
//   ROM 深度 32768，地址为 avg_data[14:0]，覆盖单端正电压 0 ~ +6.144V
//////////////////////////////////////////////////////////////////////////////////

module top_pt100_ads1115_avg_offset #(
    // =========================================================================
    // 系统参数
    // =========================================================================
    parameter CLK_FREQ = 50_000_000,          // 系统时钟频率 (Hz)，须为 500kHz 偶数倍
    // =========================================================================
    // 均值滤波参数
    // =========================================================================
    parameter AVG_SHIFT = 6,                   // 均值点数：6=64, 7=128, 8=256
    // =========================================================================
    // 温度校准参数（定点格式：温度值 × 10000）
    // =========================================================================
    parameter signed [31:0] CAL_OFFSET_X10000 = -32'sd7000,   // 默认 -0.70°C
    parameter        [31:0] CAL_GAIN_X10000   =  32'd10000,   // 默认 ×1.0
    // =========================================================================
    // ADS1115 配置参数
    // =========================================================================
    parameter [6:0] SLAVE_ADDR  = 7'h48,       // I2C 从机地址
    parameter [2:0] DATA_RATE   = 3'b111,      // 采样率 (111=860SPS)
    parameter [2:0] FSR_GAIN    = 3'b000,      // 量程 (000=±6.144V)
    parameter       CH_MOD_SEL  = 1'b0,        // 0=单通道  1=多通道扫描
    parameter       DIF_SIG_SEL = 1'b1         // 1=单端    0=差分
)(
    input  wire        sys_clk,                // 系统时钟
    input  wire        sys_rst_n,              // 复位，低有效

    inout  wire        i2c_sda,                // I2C 数据线
    output wire        i2c_scl                 // I2C 时钟线
);

    // =========================================================================
    // 时钟分频：sys_clk → clk_500kHz
    // =========================================================================
    localparam CLK_DIV    = CLK_FREQ / 500_000;
    localparam CLK_DIV_CNT = (CLK_DIV / 2) - 1;

    reg [15:0] clk_div_cnt;
    reg        clk_500khz;

    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            clk_div_cnt <= 8'd0;
            clk_500khz  <= 1'b0;
        end else if (clk_div_cnt == CLK_DIV_CNT) begin
            clk_div_cnt <= 8'd0;
            clk_500khz  <= ~clk_500khz;
        end else begin
            clk_div_cnt <= clk_div_cnt + 1'b1;
        end
    end

    // =========================================================================
    // ADS1115 I2C 驱动
    // =========================================================================
    wire        i2c_error;            // I2C 错误标志（内部信号，ILA 可观察）
    wire        adc_samp_sig;         // 500kHz 域
    wire [15:0] adc_ch1_data;

    ads1115_drive #(
        .SLAVE_ADDR  (SLAVE_ADDR),
        .DATA_RATE   (DATA_RATE),
        .FSR_GAIN    (FSR_GAIN),
        .CH_MOD_SEL  (CH_MOD_SEL),
        .DIF_SIG_SEL (DIF_SIG_SEL)
    ) u_ads1115_drive (
        .sys_clk     (clk_500khz),
        .sys_rst     (sys_rst_n),
        .ale_rdy     (1'b0),
        .addr_o      (),
        .i2c_scl     (i2c_scl),
        .i2c_sda     (i2c_sda),
        .ad_ch1_o    (adc_ch1_data),
        .ad_ch2_o    (),
        .ad_ch3_o    (),
        .ad_ch4_o    (),
        .i2c_error_o (i2c_error),
        .samp_sig_o  (adc_samp_sig)
    );

    // =========================================================================
    // CDC：samp_sig 从 500kHz 域同步到 sys_clk 域
    // ad_ch1_data 在 samp_sig 有效时已稳定，直接采样
    // =========================================================================
    reg samp_sig_sync1;
    reg samp_sig_sync2;
    reg samp_sig_sync3;

    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            samp_sig_sync1 <= 1'b0;
            samp_sig_sync2 <= 1'b0;
            samp_sig_sync3 <= 1'b0;
        end else begin
            samp_sig_sync1 <= adc_samp_sig;
            samp_sig_sync2 <= samp_sig_sync1;
            samp_sig_sync3 <= samp_sig_sync2;
        end
    end

    wire samp_sig_rise;
    assign samp_sig_rise = samp_sig_sync2 && !samp_sig_sync3;

    // 在同步后的脉冲沿捕获 ADC 数据
    reg [15:0] adc_data_raw;

    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n)
            adc_data_raw <= 16'd0;
        else if (samp_sig_rise)
            adc_data_raw <= adc_ch1_data;
    end

    // =========================================================================
    // 均值滤波
    // =========================================================================
    localparam SUM_WIDTH = 16 + AVG_SHIFT;

    reg  [SUM_WIDTH-1:0] avg_sum;
    reg  [AVG_SHIFT-1:0] avg_cnt;
    reg  [15:0]          valid_pt100_data;
    reg                  avg_update_pulse;

    wire [SUM_WIDTH-1:0] avg_sum_with_new;
    wire [SUM_WIDTH-1:0] avg_sum_rounded;
    wire [15:0]          avg_data_next;

    assign avg_sum_with_new = avg_sum + {{(SUM_WIDTH-16){1'b0}}, adc_data_raw};

    // 四舍五入：加 0.5 LSB 再截断
    assign avg_sum_rounded = avg_sum_with_new
                           + {{(SUM_WIDTH-AVG_SHIFT){1'b0}}, 1'b1, {(AVG_SHIFT-1){1'b0}}};

    assign avg_data_next   = avg_sum_rounded >> AVG_SHIFT;

    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            avg_sum          <= {SUM_WIDTH{1'b0}};
            avg_cnt          <= {AVG_SHIFT{1'b0}};
            valid_pt100_data <= 16'd0;
            avg_update_pulse <= 1'b0;
        end else begin
            avg_update_pulse <= 1'b0;

            if (samp_sig_rise) begin
                if (avg_cnt == {AVG_SHIFT{1'b1}}) begin
                    valid_pt100_data <= avg_data_next;
                    avg_sum          <= {SUM_WIDTH{1'b0}};
                    avg_cnt          <= {AVG_SHIFT{1'b0}};
                    avg_update_pulse <= 1'b1;
                end else begin
                    avg_sum <= avg_sum_with_new;
                    avg_cnt <= avg_cnt + 1'b1;
                end
            end
        end
    end

    // =========================================================================
    // ROM 地址饱和保护：bit15=1（负数/溢出）时钳位到 0，防止越界
    // =========================================================================
    wire [14:0] rom_addr;
    assign rom_addr = valid_pt100_data[15] ? 15'd0 : valid_pt100_data[14:0];

    // =========================================================================
    // PT100 温度查表 ROM
    // =========================================================================
    wire [31:0] exact_temp_x10000;

    blk_mem_gen_0 u_pt100_rom (
        .clka   (sys_clk),
        .ena    (1'b1),
        .addra  (rom_addr),
        .douta  (exact_temp_x10000)
    );

    // =========================================================================
    // 温度校准
    //   T_cal = T_raw × gain / 10000 + offset
    //   所有值均为温度 × 10000 的定点格式
    // =========================================================================
    wire [31:0] calib_temp_x10000;

    wire signed [63:0] calib_intermediate;
    assign calib_intermediate = $signed({1'b0, exact_temp_x10000})
                              * $signed({1'b0, CAL_GAIN_X10000});
    assign calib_temp_x10000 = calib_intermediate / 32'sd10000 + CAL_OFFSET_X10000;

    // =========================================================================
    // ILA 调试
    // probe0：samp_sig 同步后上升沿（新数据到达）
    // probe1：原始 ADC 数据（CDC 同步后）
    // probe2：均值更新脉冲（每 256 个采样点一次）
    // probe3：均值滤波后的 ADC 码值（ROM 地址输入）
    // probe4：ROM 原始温度值（×10000）
    // probe5：校准后的温度值（×10000）
    // =========================================================================
    ila_0 u_ila_0 (
        .clk    (sys_clk),
        .probe0 (samp_sig_rise),
        .probe1 (adc_data_raw),
        .probe2 (avg_update_pulse),
        .probe3 (valid_pt100_data),
        .probe4 (exact_temp_x10000),
        .probe5 (calib_temp_x10000)
    );

endmodule
