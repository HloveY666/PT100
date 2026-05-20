`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: top_pt100_adc_sampler_avg_offset
// Description:
//   ADC128S102 + PT100 ROM 查表顶层（带温度校准）
//   在 top_pt100_adc_sampler 基础上增加了软件可配的偏移/增益校准。
//
//   校准公式：T_cal = T_raw × CAL_GAIN / 10000 + CAL_OFFSET
//     - 纯偏移场景：CAL_GAIN = 10000，CAL_OFFSET = -ΔT × 10000
//     - 两点校准场景：解出 gain/offset 后分别填入
//
//   AVG_SHIFT = 6 ->  64 点平均
//   AVG_SHIFT = 7 -> 128 点平均
//   AVG_SHIFT = 8 -> 256 点平均
//////////////////////////////////////////////////////////////////////////////////

module top_pt100_adc_sampler_avg_offset #(
    parameter TARGET_CH   = 3'd0,
    // 100MHz 时钟下，1ms 触发一次 ADC 转换，即 1kSPS
    parameter TIMER_MAX   = 32'd100_000,
    // 均值点数选择：6=64点，7=128点，8=256点
    parameter AVG_SHIFT   = 8,
    // =========================================================================
    // 温度校准参数（定点格式：温度值 × 10000）
    // =========================================================================
    parameter signed [31:0] CAL_OFFSET_X10000 = -32'sd7000,   // 默认 -0.70°C
    parameter        [31:0] CAL_GAIN_X10000   =  32'd10000    // 默认 ×1.0
)(
    input  wire        sys_clk_p,    // 100M 差分时钟正极
    input  wire        sys_clk_n,    // 100M 差分时钟负极
    input  wire        sys_rst_n,    // 系统复位，低有效

    output wire        adc_cs_n,
    output wire        adc_sclk,
    output wire        adc_din,
    input  wire        adc_dout,

    // 校准后的温度值输出，供外部系统使用
    output wire [31:0] calib_temp_x10000
);

    // =========================================================================
    // 内部信号定义
    // =========================================================================
    wire        sys_clk;
    reg  [31:0] timer_cnt;
    reg         adc_conv_go;
    wire        adc_conv_done;
    wire [11:0] adc_data;

    reg  [11:0] valid_pt100_data;

    // ROM 输出：温度值，放大 10000 倍
    wire [31:0] exact_temp_x10000;

    // =========================================================================
    // 均值滤波相关信号
    // =========================================================================
    localparam SUM_WIDTH = 12 + AVG_SHIFT;

    reg  [SUM_WIDTH-1:0] avg_sum;
    reg  [AVG_SHIFT-1:0] avg_cnt;
    reg                  avg_update_pulse;

    wire [SUM_WIDTH-1:0] avg_sum_with_new;
    wire [SUM_WIDTH-1:0] avg_sum_rounded;
    wire [11:0]          avg_data_next;

    assign avg_sum_with_new = avg_sum + {{(SUM_WIDTH-12){1'b0}}, adc_data};

    assign avg_sum_rounded  = avg_sum_with_new + {{(SUM_WIDTH-AVG_SHIFT){1'b0}}, 1'b1, {(AVG_SHIFT-1){1'b0}}};
    assign avg_data_next    = avg_sum_rounded >> AVG_SHIFT;

    // =========================================================================
    // 温度校准
    //   T_cal = T_raw × gain / 10000 + offset
    //   所有值均为温度 × 10000 的定点格式
    // =========================================================================
    wire signed [63:0] calib_intermediate;
    assign calib_intermediate = $signed({1'b0, exact_temp_x10000})
                              * $signed({1'b0, CAL_GAIN_X10000});
    assign calib_temp_x10000 = calib_intermediate / 32'sd10000 + CAL_OFFSET_X10000;

    // =========================================================================
    // 差分时钟输入缓冲
    // =========================================================================
    IBUFDS #(
        .DIFF_TERM("FALSE"),
        .IBUF_LOW_PWR("TRUE")
    ) u_ibufds_sys_clk (
        .O  (sys_clk),
        .I  (sys_clk_p),
        .IB (sys_clk_n)
    );

    // =========================================================================
    // 定时触发 ADC 转换：当前为 1ms 一次，即 1kSPS
    // =========================================================================
    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            timer_cnt   <= 32'd0;
            adc_conv_go <= 1'b0;
        end else begin
            if (timer_cnt >= (TIMER_MAX - 1)) begin
                timer_cnt   <= 32'd0;
                adc_conv_go <= 1'b1;
            end else begin
                timer_cnt   <= timer_cnt + 1'b1;
                adc_conv_go <= 1'b0;
            end
        end
    end

    // =========================================================================
    // ADC128S102 驱动模块
    // =========================================================================
    adc128s102 #(
        .CLOCK_FREQ (100_000_000),
        .SCLK_FREQ  (12_500_000)
    ) u_adc128s102_driver (
        .Clk        (sys_clk),
        .Reset_n    (sys_rst_n),
        .Conv_Go    (adc_conv_go),
        .Addr       (TARGET_CH),
        .Conv_Done  (adc_conv_done),
        .Data       (adc_data),
        .ADC_SCLK   (adc_sclk),
        .ADC_CS_N   (adc_cs_n),
        .ADC_DIN    (adc_din),
        .ADC_DOUT   (adc_dout)
    );

    // =========================================================================
    // 64/128/256 点均值滤波
    // =========================================================================
    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            avg_sum          <= {SUM_WIDTH{1'b0}};
            avg_cnt          <= {AVG_SHIFT{1'b0}};
            valid_pt100_data <= 12'd0;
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
    // probe0：均值结果更新脉冲
    // probe1：均值滤波后的 ADC 码值
    // probe2：ROM 原始温度值（放大 10000 倍）
    // probe3：校准后的温度值（放大 10000 倍）
    // 校准时对比 probe2/probe3 确定 offset 值，校准完成后去掉 probe2 即可
    // =========================================================================
    ila_0 u_ila_0 (
        .clk    (sys_clk),
        .probe0 (avg_update_pulse),		//均值更新脉冲
        .probe1 (valid_pt100_data),		//均值滤波后的ADC码值
        .probe2 (exact_temp_x10000),	//ROM原始温度（×10000）
        .probe3 (calib_temp_x10000)		//校准后温度（×10000）
    );

    // =========================================================================
    // PT100 温度查表 ROM
    // =========================================================================
    blk_mem_gen_0 u_pt100_rom (
        .clka   (sys_clk),
        .ena    (1'b1),
        .addra  (valid_pt100_data),
        .douta  (exact_temp_x10000)
    );

endmodule
