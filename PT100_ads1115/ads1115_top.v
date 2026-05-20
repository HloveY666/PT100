module ads1115_top(
    input   wire  sys_clk   ,
    input   wire  sys_rst   ,
    input   wire  ale_rdy   ,
    output  wire  addr_o    ,
    output  wire  i2c_scl   ,
    inout   wire  i2c_sda   ,
    output  wire  i2c_error
);

// 采样率配置参数
localparam DATA_RATE_8SPS   = 3'b000 ; // 数据手册是8Hz   这里实际是5Hz为了好分频
localparam DATA_RATE_16SPS  = 3'b001 ; // 数据手册是16Hz  这里实际是10Hz为了好分频
localparam DATA_RATE_32SPS  = 3'b010 ; // 数据手册是32Hz  这里实际是25Hz为了好分频
localparam DATA_RATE_64SPS  = 3'b011 ; // 数据手册是64Hz  这里实际是50Hz为了好分频
localparam DATA_RATE_128SPS = 3'b100 ; // 数据手册是128Hz 这里实际是125Hz为了好分频
localparam DATA_RATE_250SPS = 3'b101 ; // 数据手册是250Hz 这里实际是250Hz为了好分频
localparam DATA_RATE_475SPS = 3'b110 ; // 数据手册是475Hz 这里实际是400Hz为了好分频
localparam DATA_RATE_860SPS = 3'b111 ; // 数据手册是860Hz 这里实际是800Hz为了好分频

// 输入范围配置参数
localparam FSR_GAIN0_6_144V = 3'b000 ;
localparam FSR_GAIN1_4_096V = 3'b001 ;
localparam FSR_GAIN2_2_048V = 3'b010 ;
localparam FSR_GAIN3_1_024V = 3'b011 ;
localparam FSR_GAIN4_0_512V = 3'b100 ;
localparam FSR_GAIN5_0_256V = 3'b101 ;
localparam FSR_GAIN6_0_256V = 3'b110 ;
localparam FSR_GAIN7_0_256V = 3'b111 ;

localparam clk_cnt = (( 50_000_000 / 500_000 ) / 2) - 1;

reg [5:0] clock_cnt ;
reg       clk_500kHz  ;

always@( posedge sys_clk or negedge sys_rst )
begin
    if( !sys_rst )begin
        clock_cnt  <= 6'd0;
        clk_500kHz <= 1'b0;
    end
    else if( clock_cnt == clk_cnt )begin
        clock_cnt  <= 6'd0;
        clk_500kHz <= ~clk_500kHz;
    end
    else begin
        clock_cnt  <= clock_cnt + 1'b1;
        clk_500kHz <= clk_500kHz;
    end
end

// ADS1115驱动
ads1115_drive #(
    .SLAVE_ADDR  ( 7'b1001000       ), //  地址输入
    .DATA_RATE   ( DATA_RATE_860SPS ), //  采样率范围判断
    .FSR_GAIN    ( FSR_GAIN0_6_144V ), //  输入范围判断
    .CH_MOD_SEL  ( 1'b0             ), //  1：多通道 0：单通道
    .DIF_SIG_SEL ( 1'b1             )  //  差分单端输入
)u_ads1115_drive (
    .sys_clk     ( clk_500kHz       ), // 500kHz输入
    .sys_rst     ( sys_rst          ),
    .ale_rdy     ( ale_rdy          ),
    .addr_o      ( addr_o           ),
    .i2c_scl     ( i2c_scl          ),
    .i2c_sda     ( i2c_sda          ),
    .ad_ch1_o    (                  ),
    .ad_ch2_o    (                  ),
    .ad_ch3_o    (                  ),
    .ad_ch4_o    (                  ),
    .i2c_error_o ( i2c_error        ),
    .samp_sig_o  (                  )
);

endmodule
