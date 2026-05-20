/////////////////////////////////////////////////////////////////////////////////
// Module Name   : ad7606C_driver
// Description   : AD7606C SPI 串行驱动（单通道，仅 CH1）
//                 CONVST → BUSY → CS↓ → 16×SCLK 读 DOUT_A → CS↑
//
//                 SCLK = Clk / (2 × SCLK_DIV)
//                   100MHz / 4 = 25MHz SCLK（SCLK_DIV=2，默认）
//
// Dependencies  : AD7606C-16 BSTZ 芯片，PAR/SER_SEL 接 GND（串行模式）
//                 DB7 作为 DOUT_A 输出通道1数据
/////////////////////////////////////////////////////////////////////////////////

module ad7606C_driver #(
    parameter SCLK_DIV = 2   // SCLK 半周期 = SCLK_DIV 个 Clk 周期
)(
    // 系统
    input  wire         Clk,
    input  wire         Reset_n,
    input  wire         Go,
    input  wire [24:0]  Speed_Set,

    // AD7606C 硬件接口（SPI 模式）
    output reg          ad7606_cs_n,
    output reg          ad7606_sclk,
    input  wire         ad7606_busy,
    input  wire         ad7606_dout,     // DB7 = DOUT_A，串行数据
    output reg          ad7606_convst,

    // 输出
    output reg          Conv_Done,
    output reg  [15:0]  adc_data
);

    // 硬件固定电平（不引出到顶层端口）：
    //   OS[2:0] 接 GND，无过采样
    //   RESET   接 VCC，不复位

    // =========================================================================
    // 采样率定时器
    // =========================================================================
    reg [24:0] cnt;
    wire       trig;

    always @(posedge Clk or negedge Reset_n)
        if (!Reset_n)
            cnt <= 0;
        else if (cnt >= Speed_Set)
            cnt <= 0;
        else
            cnt <= cnt + 1'b1;

    assign trig = cnt == Speed_Set;

    // =========================================================================
    // BUSY 同步 + 边沿检测
    // =========================================================================
    reg [1:0] busy_r;
    always @(posedge Clk)
        busy_r <= {busy_r[0], ad7606_busy};

    wire busy_fall = (busy_r == 2'b10);

    // =========================================================================
    // 主状态机
    // =========================================================================
    parameter CONVST_WAIT = 4  ; // CONVST 低脉冲宽度（周期数），≥3 即 ≥30ns

    localparam IDLE       = 3'd0;
    localparam CONVST_L   = 3'd1;
    localparam WAIT_BUSY  = 3'd2;
    localparam SPI_START  = 3'd3;   // CS↓, SCLK=0, 准备读
    localparam SPI_RISE   = 3'd4;   // SCLK↑，读取 1 bit
    localparam SPI_FALL   = 3'd5;   // SCLK↓，准备下一位
    localparam DONE       = 3'd6;

    reg [2:0] state;
    reg [2:0] convst_cnt;
    reg [3:0] bit_cnt;      // 已捕获位数 (1~16)
    reg [15:0] shift_reg;
    reg [3:0] clk_cnt;      // SCLK 半周期计数 (0 ~ SCLK_DIV-1)

    always @(posedge Clk or negedge Reset_n)
        if (!Reset_n) begin
            state          <= IDLE;
            ad7606_convst  <= 1'b1;
            ad7606_cs_n    <= 1'b1;
            ad7606_sclk    <= 1'b0;
            Conv_Done      <= 1'b0;
            adc_data       <= 16'd0;
            bit_cnt        <= 4'd0;
            shift_reg      <= 16'd0;
            clk_cnt        <= 4'd0;
            convst_cnt     <= 3'd0;
        end else begin
            case (state)

                // ----- 等待触发 -----
                IDLE: begin
                    Conv_Done     <= 1'b0;
                    ad7606_cs_n   <= 1'b1;
                    ad7606_sclk   <= 1'b0;
                    if (Go && trig) begin
                        state         <= CONVST_L;
                        ad7606_convst <= 1'b0;
                        convst_cnt    <= 3'd0;
                    end else
                        ad7606_convst <= 1'b1;
                end

                // ----- CONVST 拉低 ≥CONVST_WAIT 周期 -----
                CONVST_L: begin
                    if (convst_cnt < CONVST_WAIT - 1)
                        convst_cnt <= convst_cnt + 1'b1;
                    else begin
                        state         <= WAIT_BUSY;
                        ad7606_convst <= 1'b1;
                    end
                end

                // ----- 等待 BUSY 下降沿 -----
                WAIT_BUSY: begin
                    if (busy_fall) begin
                        state       <= SPI_START;
                        ad7606_cs_n <= 1'b0;
                        ad7606_sclk <= 1'b0;
                        bit_cnt     <= 4'd0;
                        shift_reg   <= 16'd0;
                        clk_cnt     <= 4'd0;
                    end
                end

                // ----- CS↓，等待 DOUT 稳定后开始 SCLK -----
                SPI_START: begin
                    if (clk_cnt < 1)          // CS↓ 后延迟 2 周期
                        clk_cnt <= clk_cnt + 1'b1;
                    else begin
                        clk_cnt <= 4'd0;
                        state   <= SPI_RISE;
                    end
                end

                // ----- SCLK↑ 并读 1 bit -----
                SPI_RISE: begin
                    ad7606_sclk <= 1'b1;
                    if (clk_cnt < SCLK_DIV - 1)
                        clk_cnt <= clk_cnt + 1'b1;
                    else begin
                        clk_cnt <= 4'd0;
                        // SCLK 上升沿采样 DOUT，MSB 优先
                        shift_reg <= {shift_reg[14:0], ad7606_dout};
                        state     <= SPI_FALL;
                    end
                end

                // ----- SCLK↓，准备下一位 -----
                SPI_FALL: begin
                    ad7606_sclk <= 1'b0;
                    if (clk_cnt < SCLK_DIV - 1) begin
                        clk_cnt <= clk_cnt + 1'b1;
                    end else begin
                        clk_cnt <= 4'd0;
                        bit_cnt <= bit_cnt + 1'b1;
                        if (bit_cnt < 4'd15)    // 还需读下一 bit
                            state <= SPI_RISE;
                        else begin              // 16 bits 已读完
                            adc_data <= {shift_reg[14:0], ad7606_dout};
                            state    <= DONE;
                        end
                    end
                end

                // ----- 读完成 -----
                DONE: begin
                    ad7606_cs_n <= 1'b1;
                    ad7606_sclk <= 1'b0;
                    Conv_Done   <= 1'b1;
                    state       <= IDLE;
                end

                default: state <= IDLE;

            endcase
        end

endmodule
