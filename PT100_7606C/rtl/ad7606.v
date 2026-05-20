`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name:    ad7606
// Description:    AD7606 单通道驱动 (Conv_Go/Conv_Done 握手接口)
//                 仿照 adc128s102.v 框架, 用于 PT100 温度采集系统
//////////////////////////////////////////////////////////////////////////////////
module ad7606 #(
    parameter CLOCK_FREQ = 100_000_000,          // 系统时钟频率 (Hz)
    parameter POR_CYCLES = 65535                 // 上电复位周期数
)(
    input  wire        Clk,
    input  wire        Reset_n,

    // 用户接口 (握手协议)
    input  wire        Conv_Go,                  // 启动转换 (单周期脉冲)
    output reg         Conv_Done,                // 转换完成 (单周期脉冲)
    output reg  [15:0] Data,                     // 16-bit ADC 转换结果

    // AD7606 硬件接口
    output reg         ADC_CONVST,               // 转换启动 (低有效)
    input  wire        ADC_BUSY,                 // 忙标志 (高=转换中)
    output reg         ADC_CS_N,                 // 片选 (低有效)
    output reg         ADC_RD_N,                 // 读信号 (低有效)
    input  wire [15:0] ADC_DB,                   // 16-bit 并行数据总线
    output reg         ADC_RESET,                // 复位 (高有效)
    output wire [2:0]  ADC_OS                    // 过采样选择
);

    assign ADC_OS = 3'b000;                      // 无过采样

    // FSM 状态编码
    localparam IDLE      = 3'd0;
    localparam AD_CONV   = 3'd1;
    localparam WAIT_BUSY = 3'd2;
    localparam READ_DATA = 3'd3;
    localparam READ_DONE = 3'd4;

    reg [15:0] por_cnt;
    reg [2:0]  state;
    reg [7:0]  timer;

    wire por_done;

    // =========================================================================
    // 上电复位计数器
    // =========================================================================
    always @(posedge Clk or negedge Reset_n) begin
        if (!Reset_n) begin
            por_cnt   <= 16'd0;
            ADC_RESET <= 1'b1;
        end else if (por_cnt < POR_CYCLES) begin
            por_cnt   <= por_cnt + 1'b1;
            ADC_RESET <= 1'b1;
        end else begin
            ADC_RESET <= 1'b0;
        end
    end

    assign por_done = (por_cnt >= POR_CYCLES);

    // =========================================================================
    // FSM 主控
    // =========================================================================
    always @(posedge Clk or negedge Reset_n) begin
        if (!Reset_n) begin
            state      <= IDLE;
            timer      <= 8'd0;
            Conv_Done  <= 1'b0;
            Data       <= 16'd0;
            ADC_CONVST <= 1'b1;
            ADC_CS_N   <= 1'b1;
            ADC_RD_N   <= 1'b1;
        end else if (!por_done) begin
            state      <= IDLE;
            timer      <= 8'd0;
            Conv_Done  <= 1'b0;
            Data       <= 16'd0;
            ADC_CONVST <= 1'b1;
            ADC_CS_N   <= 1'b1;
            ADC_RD_N   <= 1'b1;
        end else begin
            Conv_Done <= 1'b0;                   // 默认清零脉冲

            case (state)

                IDLE: begin
                    ADC_CONVST <= 1'b1;
                    ADC_CS_N   <= 1'b1;
                    ADC_RD_N   <= 1'b1;
                    if (Conv_Go) begin
                        state      <= AD_CONV;
                        timer      <= 8'd0;
                        ADC_CONVST <= 1'b0;      // 拉低 CONVST, 启动转换
                    end
                end

                AD_CONV: begin
                    if (timer == 8'd2) begin     // CONVST 低脉冲 30ns (3×10ns)
                        ADC_CONVST <= 1'b1;      // 释放 CONVST
                        state      <= WAIT_BUSY;
                        timer      <= 8'd0;
                    end else begin
                        timer <= timer + 1'b1;
                    end
                end

                WAIT_BUSY: begin
                    if (!ADC_BUSY) begin         // BUSY 下降沿 = 转换完成
                        state    <= READ_DATA;
                        ADC_CS_N <= 1'b0;        // 拉低 CS
                        timer    <= 8'd0;
                    end
                end

                READ_DATA: begin
                    if (timer == 8'd0) begin
                        ADC_RD_N <= 1'b0;        // 拉低 RD
                        timer    <= 8'd1;
                    end else if (timer == 8'd3) begin
                        ADC_RD_N <= 1'b1;        // 释放 RD
                        Data     <= ADC_DB;       // 锁存数据
                        timer    <= 8'd0;
                        state    <= READ_DONE;
                    end else begin
                        timer <= timer + 1'b1;
                    end
                end

                READ_DONE: begin
                    ADC_CS_N  <= 1'b1;
                    Conv_Done <= 1'b1;
                    state     <= IDLE;
                end

                default: state <= IDLE;

            endcase
        end
    end

endmodule
