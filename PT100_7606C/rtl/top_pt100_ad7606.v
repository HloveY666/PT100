`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: top_pt100_ad7606
// Description:
//   AD7606 + PT100 ROM 查表顶层（带温度校准）
//   仿照 top_pt100_adc_sample_avg_offset.v 框架，将 ADC 驱动从 ADS128S102
//   替换为 AD7606 (16-bit 并行接口)。
//
//   校准公式：T_cal = T_raw * CAL_GAIN / 10000 + CAL_OFFSET
//     - 纯偏移场景：CAL_GAIN = 10000，CAL_OFFSET = -ΔT * 10000
//     - 两点校准场景：解出 gain/offset 后分别填入
//
//   AVG_SHIFT = 6 ->  64 点平均
//   AVG_SHIFT = 7 -> 128 点平均
//   AVG_SHIFT = 8 -> 256 点平均
//////////////////////////////////////////////////////////////////////////////////

module top_pt100_ad7606 #(
    // 定时器最大值: 100MHz / 100_000 = 1kHz 采样率
    parameter TIMER_MAX   = 32'd100_000,
    // 均值点数选择：6=64点，7=128点，8=256点
    parameter AVG_SHIFT   = 8,
    // =========================================================================
    // 温度校准参数（定点格式：温度值 * 10000）
    // =========================================================================
    parameter signed [31:0] CAL_OFFSET_X10000 = -32'sd7000,   // 默认 -0.70°C
    parameter        [31:0] CAL_GAIN_X10000   =  32'd10000    // 默认 *1.0
)(
    input  wire        sys_clk,                  // 系统时钟 (默认 100MHz)
    input  wire        sys_rst_n,                // 系统复位，低有效

    // AD7606 硬件接口
    output wire        adc_convst,               // 转换启动 (低有效)
    input  wire        adc_busy,                 // 忙标志
    output wire        adc_cs_n,                 // 片选 (低有效)
    output wire        adc_rd_n,                 // 读信号 (低有效)
    input  wire [15:0] adc_db,                   // 16-bit 并行数据总线
    output wire        adc_reset,                // 复位 (高有效)
    output wire [2:0]  adc_os,                   // 过采样选择

    // 温度输出 (温度值 * 10000，供外部系统使用)
    output wire [31:0] calib_temp_x10000,
    output wire        temp_valid                // 温度值更新脉冲
);

    // =========================================================================
    // 内部信号定义
    // =========================================================================
    reg  [31:0] timer_cnt;
    reg         adc_conv_go;
    wire        adc_conv_done;
    wire [15:0] adc_data;

    // ROM 地址保护：负电压不应用于 PT100 电桥，钳位到 0
    wire [15:0] rom_addr;
    assign rom_addr = adc_data[15] ? 16'd0 : adc_data;

    // 均值滤波后的 ADC 码值
    reg  [15:0] valid_pt100_data;

    // ROM 输出：温度值，放大 10000 倍
    wire [31:0] exact_temp_x10000;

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

    // 四舍五入：平均值 = (sum + N/2) / N
    assign avg_sum_rounded  = avg_sum_with_new
                            + {{(SUM_WIDTH-AVG_SHIFT){1'b0}}, 1'b1, {(AVG_SHIFT-1){1'b0}}};
    assign avg_data_next    = avg_sum_rounded >> AVG_SHIFT;

    // =========================================================================
    // 温度校准
    //   T_cal = T_raw * gain / 10000 + offset
    //   所有值均为温度 * 10000 的定点格式
    // =========================================================================
    wire signed [63:0] calib_intermediate;
    assign calib_intermediate = $signed({1'b0, exact_temp_x10000})
                              * $signed({1'b0, CAL_GAIN_X10000});
    assign calib_temp_x10000 = calib_intermediate / 32'sd10000 + CAL_OFFSET_X10000;
    assign temp_valid = avg_update_pulse;

    // =========================================================================
    // 定时触发 ADC 转换：TIMER_MAX 周期一次
    // 100MHz / 100_000 = 1ms，即 1kSPS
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
    // AD7606 驱动模块 (单通道)
    // =========================================================================
    ad7606 #(
        .CLOCK_FREQ(100_000_000)
    ) u_ad7606 (
        .Clk        (sys_clk),
        .Reset_n    (sys_rst_n),
        .Conv_Go    (adc_conv_go),
        .Conv_Done  (adc_conv_done),
        .Data       (adc_data),
        .ADC_CONVST (adc_convst),
        .ADC_BUSY   (adc_busy),
        .ADC_CS_N   (adc_cs_n),
        .ADC_RD_N   (adc_rd_n),
        .ADC_DB     (adc_db),
        .ADC_RESET  (adc_reset),
        .ADC_OS     (adc_os)
    );

    // =========================================================================
    // 64/128/256 点均值滤波
    //
    // 工作方式：
    //   adc_conv_done 每来一次，累加一个 16-bit ADC 原始码值。
    //   累满 2^AVG_SHIFT 个点后，计算平均值并锁存到 valid_pt100_data。
    //   valid_pt100_data 作为 ROM 地址，因此 ROM 查表使用的是滤波后的 ADC 码值。
    // =========================================================================
    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            avg_sum          <= {SUM_WIDTH{1'b0}};
            avg_cnt          <= {AVG_SHIFT{1'b0}};
            valid_pt100_data <= 16'd0;
            avg_update_pulse <= 1'b0;
        end else begin
            avg_update_pulse <= 1'b0;

            if (adc_conv_done) begin
                // avg_cnt 全 1 时，说明本次 adc_data 是这一组平均的最后一个样本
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
    // ILA 调试 (可按需使能或移除)
    // probe0：均值结果更新脉冲
    // probe1：均值滤波后的 ADC 码值 (ROM 地址)
    // probe2：ROM 原始温度值（放大 10000 倍）
    // probe3：校准后的温度值（放大 10000 倍）
    // =========================================================================
    ila_0 u_ila_0 (
        .clk    (sys_clk),
        .probe0 (avg_update_pulse),
        .probe1 (valid_pt100_data),
        .probe2 (exact_temp_x10000),
        .probe3 (calib_temp_x10000)
    );

    // =========================================================================
    // PT100 温度查表 ROM
    // addra 使用均值滤波后的 ADC 码值
    // ROM 深度 65536 (16-bit 地址), 数据宽度 32-bit
    // =========================================================================
    blk_mem_gen_0 u_pt100_rom (
        .clka   (sys_clk),
        .ena    (1'b1),
        .addra  (valid_pt100_data),
        .douta  (exact_temp_x10000)
    );

endmodule
