module ads1115_drive #(
    parameter SLAVE_ADDR  = 7'b1001000 ,
    parameter DATA_RATE   = 3'b111     ,
    parameter FSR_GAIN    = 3'b000     ,
    parameter CH_MOD_SEL  = 1'b1       ,
    parameter DIF_SIG_SEL = 1'b1
)(
    input   wire          sys_clk     , // 5MHz输入
    input   wire          sys_rst     ,
    input   wire          ale_rdy     ,
    output  wire          addr_o      ,
    output  wire          i2c_scl     ,
    inout   wire          i2c_sda     ,
    output  wire  [15:0]  ad_ch1_o    ,
    output  wire  [15:0]  ad_ch2_o    ,
    output  wire  [15:0]  ad_ch3_o    ,
    output  wire  [15:0]  ad_ch4_o    ,
    output  wire          i2c_error_o ,
    output  wire          samp_sig_o  
);

localparam delay_10ms  = ( 500_000 / 100     ) - 1;
localparam delay_100us = ( 500_000 / 10_000  ) - 1;
localparam delay_10us  = ( 500_000 / 100_000 ) - 1;
localparam delay_1ms   = ( 500_000 / 1_000   ) - 1;

localparam IDLE       = 2'b00;
localparam WRITE_DATA = 2'b01;
localparam READ_DATA  = 2'b10;
localparam I2C_ERROR  = 2'b11;

//地址寄存器一共八位，就后面是配置用的
localparam CONV_REG   = 2'b00;  // 转换寄存器，数据寄存器只能读
localparam CONF_REG   = 2'b01;  // 配置寄存器
localparam LOW_REG    = 2'b10;  // 低阈值寄存器
localparam HIGH_REG   = 2'b10;  // 高阈值寄存器 

localparam MUX_AIN0_AIN1 = 3'b000; // 输入通道配置0 差分IN0 - IN1
localparam MUX_AIN0_AIN3 = 3'b001; // 输入通道配置1 差分IN0 - IN3
localparam MUX_AIN1_AIN3 = 3'b010; // 输入通道配置2 差分IN1 - IN3
localparam MUX_AIN2_AIN3 = 3'b011; // 输入通道配置3 差分IN2 - IN3
localparam MUX_AIN0_GND  = 3'b100; // 输入通道配置4 单通道IN0
localparam MUX_AIN1_GND  = 3'b101; // 输入通道配置5 单通道IN1
localparam MUX_AIN2_GND  = 3'b110; // 输入通道配置6 单通道IN2
localparam MUX_AIN3_GND  = 3'b111; // 输入通道配置7 单通道IN3

localparam WRITE_CMD  = 1'b0 ;  // 写命令
localparam READ_CMD   = 1'b1 ;  // 读命令

reg [16:0]  samp_count ;
reg         samp_sig   ;
reg [16:0]  samp_cnt   ;
reg  [1:0]  curr_state ;
reg  [1:0]  next_state ;

reg  [1:0]  mux_ch_reg ;

reg  [15:0] send_data  ;
reg  [15:0] i2c_data   ;
reg         send_dat_sel;

reg         i2c_error_r ;
                       
wire        in_data    ;
reg         i2c_sda_o  ;
reg         i2c_scl_r  ;
                       
reg  [3:0]  i2c_state  ;
reg         santai_sel ;
reg  [12:0] delay_cnt  ;
reg   [4:0] data_cnt   ;

reg  [15:0] rece_data ;
reg  [15:0] data_ch1  ;
reg  [15:0] data_ch2  ;
reg  [15:0] data_ch3  ;
reg  [15:0] data_ch4  ;

// 采样率计数译码器
always@( * )begin
    case( DATA_RATE )
        3'd0 : samp_count = 17'd99999; // 5Hz
        3'd1 : samp_count = 17'd49999; // 10Hz
        3'd2 : samp_count = 17'd19999; // 25Hz
        3'd3 : samp_count = 17'd9999;  // 50Hz
        3'd4 : samp_count = 17'd3999;  // 125Hz
        3'd5 : samp_count = 17'd1999;  // 250Hz
        3'd6 : samp_count = 17'd1249;  // 400Hz
        3'd7 : samp_count = 17'd624;   // 800Hz
        default : samp_count = 17'd624;
    endcase
end

assign i2c_sda = santai_sel ? i2c_sda_o : 1'bz;
assign in_data = i2c_sda;

always@( * )begin
    case( send_dat_sel )
        1'b0 : i2c_data = {SLAVE_ADDR,WRITE_CMD,6'd0,CONF_REG};  // 地址选取
        1'b1 : i2c_data = {1'b1,DIF_SIG_SEL,mux_ch_reg,FSR_GAIN,1'b1,DATA_RATE,1'b0,1'b0,1'b0,2'b11};  // 配置采样率和输入范围数据
        default : i2c_data = 16'd0;
    endcase
end

//======================================================================
// 状态寄存器段（第一段）
//======================================================================
always@( posedge sys_clk or negedge sys_rst )
begin
    if( !sys_rst )begin
        curr_state <= IDLE;
    end
    else begin
        curr_state <= next_state;
    end
end

//======================================================================
// 状态转移逻辑段（第二段：组合逻辑）
//======================================================================
always@( * )begin
    case( curr_state )
        2'd0 : next_state = ( delay_cnt == delay_10ms ) ? WRITE_DATA : IDLE;  // 空闲
        2'd1 : begin  // 写寄存器
            if( i2c_error_r )begin
                next_state = I2C_ERROR;
            end
            else begin
                next_state = ( ( i2c_state == 4'd15 ) && ( delay_cnt == delay_100us ) ) ? READ_DATA : WRITE_DATA;
            end
        end
        2'd2 : next_state  = ( ( i2c_state == 4'd15 ) && samp_sig ) ? WRITE_DATA : READ_DATA;  // 读数据
        2'd3 : next_state = IDLE;  // I2C无响应
        default:;
    endcase
end

//======================================================================
// 输出逻辑段（第三段：时序逻辑）
//======================================================================
always@( posedge sys_clk or negedge sys_rst )
begin
    if( !sys_rst )begin
        santai_sel   <= 1'b0;
        i2c_sda_o    <= 1'b1;
        i2c_scl_r    <= 1'b1;
        i2c_error_r  <= 1'b0;
        rece_data    <= 16'b0;
        send_data    <= 16'd0;
        mux_ch_reg   <= 2'd0;
        data_cnt     <= 5'd0;
        delay_cnt    <= 13'd0;
        send_dat_sel <= 1'b0;
        i2c_state    <= 4'd0;
    end
    else begin
        case( curr_state )
            IDLE : begin
                i2c_scl_r    <= 1'b1;
                i2c_sda_o    <= 1'b1;
                i2c_state    <= 4'd0;
                data_cnt     <= 5'd0;
                santai_sel   <= 1'b1;
                mux_ch_reg   <= 2'd0;
                rece_data    <= 16'b0;
                send_data    <= 16'd0;
                send_dat_sel <= 1'b0; 
                if( delay_cnt == delay_10ms )begin
                    delay_cnt  <= 13'd0;
                end
                else begin
                    delay_cnt  <= delay_cnt + 1'b1;
                end
            end
            WRITE_DATA : begin  // 写数据
                case( i2c_state )
                    4'd0 : begin  // 更新初值
                        send_dat_sel <= 1'b0;
                        i2c_scl_r  <= 1'b1;
                        i2c_sda_o  <= 1'b1;
                        data_cnt   <= 5'd0;
                        santai_sel <= 1'b1;
                        i2c_state  <= 4'd1;
                    end
                    4'd1 : begin  // I2C启动
                        i2c_scl_r  <= 1'b1;
                        i2c_sda_o  <= 1'b0;
                        send_data  <= i2c_data;
                        i2c_state  <= 4'd2;
                    end
                    // 写从机地址
                    4'd2 : begin
                        i2c_scl_r  <= 1'b0;
                        i2c_state  <= 4'd3;
                    end
                    4'd3 : begin
                        if( data_cnt == 5'd8 )begin
                            santai_sel <= 1'b0;
                            i2c_sda_o  <= 1'b0;
                        end
                        else begin
                            i2c_sda_o  <= send_data[15];
                            send_data  <= {send_data[14:0],1'b0};
                        end
                        i2c_state  <= 4'd4;
                    end
                    4'd4 : begin
                        i2c_scl_r  <= 1'b1;
                        i2c_state  <= 4'd5;
                    end
                    4'd5 : begin
                        i2c_scl_r  <= 1'b0;
                        if( data_cnt == 5'd8 )begin  // 等待地址响应
                            data_cnt <= in_data ? 5'd8 : 5'd0;
                            i2c_error_r <= in_data ? 1'b1  : 1'b0;
                            i2c_state   <= in_data ? 4'd0  : 4'd6;
                        end
                        else begin
                            data_cnt  <= data_cnt + 1'b1;
                            i2c_state <= 4'd3;
                        end
                    end
                    // 写寄存器地址
                    4'd6 : begin
                        i2c_scl_r  <= 1'b0;
                        if( data_cnt == 5'd8 )begin
                            santai_sel <= 1'b0;
                            i2c_sda_o  <= 1'b0;
                        end
                        else begin
                            santai_sel <= 1'b1;
                            i2c_sda_o  <= send_data[15];
                            send_data  <= {send_data[14:0],1'b0};
                        end
                        i2c_state  <= 4'd7;
                    end
                    4'd7 : begin
                        i2c_scl_r  <= 1'b1;
                        i2c_state  <= 4'd8;
                    end
                    4'd8 : begin
                        i2c_scl_r  <= 1'b0;
                        if( data_cnt == 5'd8 )begin  // 应答信号判断
                            data_cnt <= in_data ? 5'd8 : 5'd0;
                            i2c_error_r  <= in_data ? 1'b1 : 1'b0;
                            send_dat_sel <= in_data ? 1'b0 : 1'b1;
                            i2c_state    <= in_data ? 4'd0 : 4'd9;
                        end
                        else begin
                            data_cnt  <= data_cnt + 1'b1;
                            i2c_state <= 4'd6;
                        end
                    end
                    // 写入寄存器数据
                    4'd9 : begin
                        send_data <= i2c_data;
                        if( delay_cnt == delay_10us )begin // 延时10us延时写入数据
                            delay_cnt <= 13'd0;
                            i2c_state <= 4'd10;
                        end
                        else begin
                            delay_cnt <= delay_cnt + 1'b1;
                            i2c_state <= 4'd9;
                        end
                    end
                    4'd10 : begin
                        if( ( data_cnt == 5'd8 ) || ( data_cnt == 5'd17 ) )begin
                            i2c_sda_o  <= 1'b0;
                            santai_sel <= 1'b0;
                        end
                        else begin
                            santai_sel <= 1'b1;
                            i2c_sda_o  <= send_data[15];
                            send_data  <= {send_data[14:0],1'b0};
                        end
                        i2c_state <= 4'd11;
                    end
                    4'd11 : begin
                        i2c_scl_r  <= 1'b1;
                        i2c_state  <= 4'd12;
                    end
                    4'd12 : begin
                        i2c_scl_r  <= 1'b0;
                        if( data_cnt == 5'd17 )begin  // 判断地址数据是否一级写入
                            data_cnt <= in_data ? 5'd0 : 5'd17; 
                            i2c_error_r <= in_data ? 1'b1  : 1'b0;
                            i2c_state   <= in_data ? 4'd12 : 4'd13;
                        end
                        else if( data_cnt == 5'd8 )begin // 等待应答
                            data_cnt <= in_data ? 5'd8 : 5'd9; 
                            i2c_error_r <= in_data ? 1'b1  : 1'b0;
                            i2c_state   <= in_data ? 4'd13 : 4'd10;
                        end
                        else begin
                            data_cnt  <= data_cnt + 1'b1;
                            i2c_state <= 4'd10;
                        end
                    end
                    // 数据写入完成，停止I2C
                    4'd13 : begin
                        santai_sel <= 1'b1;
                        i2c_scl_r  <= 1'b0;
                        i2c_sda_o  <= 1'b0;
                        i2c_state  <= 4'd14;
                    end
                    4'd14 : begin
                        i2c_scl_r <= 1'b1;
                        i2c_sda_o <= 1'b0;
                        i2c_state <= 4'd15;
                    end
                    4'd15 : begin  // 结束I2C
                        i2c_scl_r <= 1'b1;
                        i2c_sda_o <= 1'b1;
                        if( delay_cnt == delay_100us )begin
                            delay_cnt <= 13'd0;
                            i2c_state <= 4'd0;
                        end
                        else begin
                            delay_cnt <= delay_cnt + 1'b1;
                            i2c_state <= 4'd15;
                        end
                    end
                    default : i2c_state <= 4'd0;
                endcase
            end
            READ_DATA : begin  // 读数据
                case( i2c_state )
                    4'd0 : begin  // 更新初值
                        i2c_scl_r  <= 1'b1;
                        i2c_sda_o  <= 1'b1;
                        data_cnt   <= 5'd0;
                        santai_sel <= 1'b1;
                        i2c_state  <= 4'd1;
                    end
                    4'd1 : begin  // I2C启动
                        i2c_scl_r  <= 1'b1;
                        i2c_sda_o  <= 1'b0;
                        send_data  <= {SLAVE_ADDR,WRITE_CMD,6'd0,CONV_REG};
                        i2c_state  <= 4'd2;
                    end
                    4'd2 : begin
                        i2c_scl_r  <= 1'b0;
                        i2c_state  <= 4'd3;
                    end
                    4'd3 : begin
                        if( ( data_cnt == 5'd8 ) || ( data_cnt == 5'd17 ) )begin 
                            i2c_sda_o  <= 1'b0;
                            santai_sel <= 1'b0;
                        end
                        else begin
                            i2c_sda_o  <= send_data[15];
                            santai_sel <= 1'b1;
                            send_data  <= {send_data[14:0],1'b0};
                        end
                        i2c_state  <= 4'd4;
                    end
                    4'd4 : begin
                        i2c_scl_r  <= 1'b1;
                        i2c_state  <= 4'd5;
                    end
                    4'd5 : begin
                        i2c_scl_r  <= 1'b0;
                        if( data_cnt == 5'd17 )begin  // 等待应答
                            data_cnt <= in_data ? 5'd17 : 5'd0;
                            i2c_error_r <= in_data ? 1'b1 : 1'b0;
                            santai_sel  <= in_data ? 1'b0 : 1'b1;
                            i2c_state   <= in_data ? 4'd5 : 4'd6;
                        end
                        else if( data_cnt == 5'd8 )begin // 等待应答
                            data_cnt <= in_data ? 5'd8 : 5'd9; 
                            i2c_error_r <= in_data ? 1'b1 : 1'b0;
                            i2c_state   <= in_data ? 4'd5 : 4'd3;
                        end
                        else begin
                            data_cnt  <= data_cnt + 1'b1;
                            i2c_state <= 4'd3;
                        end
                    end
                    4'd6 : begin
                        i2c_scl_r <= 1'b1;
                        i2c_sda_o <= 1'b0;
                        i2c_state <= 4'd7;
                    end
                    4'd7 : begin  // 结束I2C
                        i2c_scl_r <= 1'b1;
                        i2c_sda_o <= 1'b1;
                        if( delay_cnt == delay_10us )begin
                            delay_cnt <= 13'd0;
                            i2c_state <= 4'd8;
                        end
                        else begin
                            delay_cnt <= delay_cnt + 1'b1;
                            i2c_state <= 4'd7;
                        end
                    end
                    // 正式开始读数据
                    4'd8 : begin  // I2C启动
                        i2c_scl_r  <= 1'b1;
                        i2c_sda_o  <= 1'b0;
                        santai_sel <= 1'b1;
                        send_data  <= {SLAVE_ADDR,READ_CMD,8'd0};
                        i2c_state  <= 4'd9;
                    end
                    4'd9 : begin
                        i2c_scl_r  <= 1'b0;
                        i2c_state  <= 4'd10;
                    end
                    4'd10 : begin
                        i2c_scl_r  <= 1'b0;
                        if( data_cnt <= 5'd8 )begin
                            if( data_cnt == 5'd8 )begin 
                                i2c_sda_o  <= 1'b0;
                                santai_sel <= 1'b0;
                            end
                            else begin
                                i2c_sda_o  <= send_data[15];
                                send_data  <= {send_data[14:0],1'b0};
                            end
                        end
                        else if( ( data_cnt == 5'd17 ) || ( data_cnt == 5'd26 ) )begin
                            santai_sel <= 1'b1;
                            i2c_sda_o  <= 1'b0;  // 主机应答0
                        end
                        else begin
                            santai_sel <= 1'b0;
                        end
                        i2c_state  <= 4'd11;
                    end
                    4'd11 : begin
                        i2c_scl_r  <= 1'b1;
                        i2c_state  <= 4'd12;
                    end
                    4'd12 : begin
                        i2c_scl_r  <= 1'b0;
                        if( data_cnt == 5'd26 )begin
                            data_cnt  <= 5'd0;
                            i2c_state <= 4'd13;
                        end
                        else if( data_cnt == 5'd8 )begin
                            data_cnt  <= in_data ? 5'd8  : 5'd9; 
                            i2c_state <= in_data ? 4'd12 : 4'd10;
                        end
                        else begin
                            if( (data_cnt >= 5'd9 ) && ( data_cnt != 5'd17) )begin
                                rece_data <= { rece_data[14:0],in_data };
                            end
                            else begin
                                rece_data <= rece_data;
                            end
                            data_cnt  <= data_cnt + 1'b1;
                            i2c_state <= 4'd10;
                        end
                    end
                    // 数据读取完成，停止I2C
                    4'd13 : begin
                        i2c_scl_r  <= 1'b0;
                        i2c_sda_o  <= 1'b0;
                        i2c_state  <= 4'd14;
                    end
                    4'd14 : begin  // 停止I2C
                        i2c_scl_r  <= 1'b1;
                        i2c_sda_o  <= 1'b0;
                        i2c_state  <= 4'd15; 
                    end
                    4'd15 : begin
                        i2c_scl_r  <= 1'b1;
                        i2c_sda_o  <= 1'b1;
                        mux_ch_reg <= ( CH_MOD_SEL & samp_sig ) ? ( mux_ch_reg + 1'b1 ) : mux_ch_reg ; // 切换通道
                        i2c_state  <= samp_sig   ? 4'd0 : 4'd15;
                    end
                    default : i2c_state <= 4'd0;
                endcase
            end
            I2C_ERROR : i2c_error_r <= 1'b0;
            default : i2c_state <= 4'd0;
        endcase
    end
end

// 采样率计数器
always@( posedge sys_clk or negedge sys_rst )
begin
    if( !sys_rst )begin
        samp_sig <= 1'b0;
        samp_cnt <= 17'd0;
    end
    else if( samp_cnt == samp_count )begin
        if( ( curr_state == READ_DATA ) && ( i2c_state == 4'd15 ) )begin
            samp_sig <= 1'b1;
            samp_cnt <= 17'd0;
        end
        else begin
            samp_sig <= 1'b0;
            samp_cnt <= samp_cnt;
        end
    end
    else begin
        samp_sig <= 1'b0;
        samp_cnt <= samp_cnt + 1'b1;
    end
end

always@( posedge sys_clk or negedge sys_rst )
begin
    if( !sys_rst )begin
        data_ch1 <= 16'd0;
        data_ch2 <= 16'd0;
        data_ch3 <= 16'd0;
        data_ch4 <= 16'd0;
    end
    else if( ( curr_state == READ_DATA ) && ( i2c_state == 4'd13 ) )begin
        case( mux_ch_reg )
            2'd1 : data_ch1 <= rece_data;
            2'd2 : data_ch2 <= rece_data;
            2'd3 : data_ch3 <= rece_data;
            2'd0 : begin
                data_ch4 <= CH_MOD_SEL ? rece_data : 16'd0;
                data_ch1 <= CH_MOD_SEL ? data_ch1  : rece_data;
            end 
            default : data_ch1 <= rece_data ; 
        endcase
    end
end

assign ad_ch1_o = data_ch1 ;
assign ad_ch2_o = data_ch2 ;
assign ad_ch3_o = data_ch3 ;
assign ad_ch4_o = data_ch4 ;

assign samp_sig_o  = samp_sig ;
assign i2c_error_o = i2c_error_r;
assign i2c_scl  = i2c_scl_r;
assign addr_o   = 1'b0;

endmodule


