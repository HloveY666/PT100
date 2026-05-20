//////////////////////////////////////////////////////////////////////////////////
// Module Name : ad7606C_top
// Description :
//   AD7606C 16-bit ADC SPI 串行模式 + PT100 ROM temperature lookup
//   Architecture follows ADS128S102 version:
//     ADC driver → moving average filter → ROM lookup → calibration → output
//
//   AD7606C driver handles timing internally (Go=1, Speed_Set controls rate).
//   Top module only reacts to Conv_Done, feeds data into averaging pipeline.
//
//   AVG_SHIFT = 6 ->  64 point average
//   AVG_SHIFT = 7 -> 128 point average
//   AVG_SHIFT = 8 -> 256 point average
//
//   ROM: 32768 entries x 32-bit, address = avg_data[14:0] (positive half only)
//////////////////////////////////////////////////////////////////////////////////

module ad7606C_top #(
    // 100MHz clock, sampling period = (ADC_SPEED_SET + 1) / 100MHz
    //   99   → 1MSPS
    //   9999 → 10kSPS
    parameter [24:0] ADC_SPEED_SET = 25'd99,   // 1MSPS
    // 均值点数选择：6=64点，7=128点，8=256点
    parameter        AVG_SHIFT     = 6    // 64 点平均，15.6kHz 刷新
    // 分段温度校准 — 三段 gain/offset 覆盖全温区，误差 < 0.3°C
)(
    // 系统
    input  wire         sys_clk_50M,
    input  wire         sys_reset_n,

    // AD7606C SPI 接口（仅 5 根）
    output wire         ad7606_cs_n,
    output wire         ad7606_sclk,
    input  wire         ad7606_busy,
    input  wire         ad7606_dout,
    output wire         ad7606_convst
);

    // =========================================================================
    // 内部信号
    // =========================================================================
    wire        clk_100M;
    wire        pll_locked;
    wire        reset_n;
    wire        adc_conv_done;
    wire [15:0] adc_data;

    reg  [15:0] valid_pt100_data;

    // ROM 输出：温度值 ×10000
    wire [31:0] exact_temp_x10000;

    // 校准后的温度（内部信号，ILA 观测）
    wire [31:0] calib_temp_x10000;
    wire        temp_valid;

    // =========================================================================
    // 均值滤波相关信号
    // =========================================================================
    localparam SUM_WIDTH = 16 + AVG_SHIFT;

    reg  [SUM_WIDTH-1:0] avg_sum;
    reg  [AVG_SHIFT-1:0] avg_cnt;
    reg                  avg_update_pulse;

    wire [SUM_WIDTH-1:0] avg_sum_with_new;
    wire [SUM_WIDTH-1:0] avg_sum_rounded;
    wire [15:0]          avg_data_next;

    assign avg_sum_with_new = avg_sum + {{(SUM_WIDTH-16){1'b0}}, adc_data};

    // 四舍五入
    assign avg_sum_rounded  = avg_sum_with_new + {{(SUM_WIDTH-AVG_SHIFT){1'b0}}, 1'b1, {(AVG_SHIFT-1){1'b0}}};
    assign avg_data_next    = avg_sum_rounded >> AVG_SHIFT;

    // =========================================================================
    // 分段温度校准（误差 < 0.3°C）
    //   T_cal = T_raw × gain / 10000 + offset
    //   根据 ROM 原始温度自动选择三组参数
    // =========================================================================
    localparam signed [31:0] GAIN_LO   =  32'd9921;
    localparam signed [31:0] OFFSET_LO = -32'sd7167;
    localparam signed [31:0] GAIN_MID  = 32'd10189;
    localparam signed [31:0] OFFSET_MID = -32'sd16765;
    localparam signed [31:0] GAIN_HI   = 32'd10549;
    localparam signed [31:0] OFFSET_HI = -32'sd38693;

    localparam [31:0] THR_LO = 32'd300000;  //  0~30°C 段
    localparam [31:0] THR_HI = 32'd650000;  // 30~65°C 段, >65°C 为高温段

    wire signed [31:0] cal_gain;
    wire signed [31:0] cal_offset;

    assign cal_gain   = (exact_temp_x10000 < THR_LO) ? GAIN_LO   :
                        (exact_temp_x10000 < THR_HI) ? GAIN_MID  :
                                                       GAIN_HI;

    assign cal_offset = (exact_temp_x10000 < THR_LO) ? OFFSET_LO :
                        (exact_temp_x10000 < THR_HI) ? OFFSET_MID :
                                                       OFFSET_HI;

    wire signed [63:0] calib_intermediate;
    assign calib_intermediate = $signed({1'b0, exact_temp_x10000})
                              * $signed({1'b0, cal_gain});
    assign calib_temp_x10000 = $signed(calib_intermediate) / 32'sd10000 + cal_offset;

    assign temp_valid = avg_update_pulse;

    // 系统复位 + PLL 锁定后释放
    assign reset_n = sys_reset_n && pll_locked;

    // =========================================================================
    // PLL / MMCM — 50MHz → 100MHz
    // =========================================================================
    clk_wiz_0 clk_gen (
        .clk_in1   (sys_clk_50M),
        .clk_out1  (clk_100M),
        .reset     (!sys_reset_n),   // PLL reset 高有效，需取反
        .locked    (pll_locked)
    );

    // =========================================================================
    // AD7606C SPI 驱动模块
    //   Go = 1'b1 → 持续使能，驱动内部 timer 控制采样率
    //   SCLK = 100MHz / (2 × SCLK_DIV) = 25MHz
    // =========================================================================
    ad7606C_driver #(
        .SCLK_DIV(2)
    ) u_ad7606C_driver (
        .Clk            (clk_100M),
        .Reset_n        (reset_n),
        .Go             (1'b1),
        .Speed_Set      (ADC_SPEED_SET),

        .ad7606_cs_n    (ad7606_cs_n),
        .ad7606_sclk    (ad7606_sclk),
        .ad7606_busy    (ad7606_busy),
        .ad7606_dout    (ad7606_dout),
        .ad7606_convst  (ad7606_convst),

        .Conv_Done      (adc_conv_done),
        .adc_data       (adc_data)
    );

    // =========================================================================
    // 均值滤波（64/128/256 点）
    //   每来一次 adc_conv_done，累加一个 16-bit ADC 码值。
    //   累满 2^AVG_SHIFT 个点后，计算平均值并锁存到 valid_pt100_data。
    // =========================================================================
    always @(posedge clk_100M or negedge reset_n) begin
        if (!reset_n) begin
            avg_sum          <= {SUM_WIDTH{1'b0}};
            avg_cnt          <= {AVG_SHIFT{1'b0}};
            valid_pt100_data <= 16'd0;
            avg_update_pulse <= 1'b0;
        end else begin
            avg_update_pulse <= 1'b0;

            if (adc_conv_done) begin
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
    // ILA 调试
    //   probe0: 均值更新脉冲
    //   probe1: 均值滤波后的 ADC 码值 (16-bit)
    //   probe2: ROM 原始温度值 ×10000
    //   probe3: 校准后温度值 ×10000
    // =========================================================================
    ila_0 u_ila_0 (
        .clk    (clk_100M),
        .probe0 (avg_update_pulse),
        .probe1 (valid_pt100_data),
        .probe2 (exact_temp_x10000),
        .probe3 (calib_temp_x10000)
    );

    // =========================================================================
    // PT100 温度查表 ROM
    //   addra[14:0] — 32768 条数据，仅正半轴（PT100 桥路电压恒为正）
    //   douta[31:0] — T × 10000 定点格式
    // =========================================================================
    blk_mem_gen_0 u_pt100_rom (
        .clka   (clk_100M),
        .ena    (1'b1),
        .addra  (valid_pt100_data[14:0]),
        .douta  (exact_temp_x10000)
    );

endmodule
