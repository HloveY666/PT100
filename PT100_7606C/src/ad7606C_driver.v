/////////////////////////////////////////////////////////////////////////////////
// Company       : 芯路恒科技
//                 http://xiaomeige.taobao.com
// Web           : http://www.corecourse.cn
//
// Create Date   :
// Module Name   : ad7606C_driver
// Description   : AD7606C驱动模块（优化版——仅CH1, 1MSPS）
//                 单通道模式，读CH1后直接跳回收尾，跳过CH2~CH8
//
// Dependencies  : AD7606C-16 BSTZ芯片
//                 16位ADC，使用100MHz时钟，单通道最大采样率1MSPS
// Revision:
// Revision 0.01 - File Created
// Revision 0.02 - Optimized for single-channel 1MSPS
/////////////////////////////////////////////////////////////////////////////////

module ad7606C_driver(
	// 系统
	trig,
	convst_o,
	Conv_Done,
	Conv,
	//
	Clk,
	Reset_n,
	Go,
	Speed_Set,
	ad7606_cs_n_o,
	ad7606_rd_n_o,
	ad7606_busy_i,
	ad7606_db_i,
	ad7606_os_o,
	ad7606_reset_o,
	ad7606_convst_o,

	data_flag,
	data_mult_ch,
	data1,
	data2,
	data3,
	data4,
	data5,
	data6,
	data7,
	data8
);


	input  wire 		 Clk;
	input  wire 		 Reset_n;
	output               trig;
	output                 convst_o;
	input  wire 		 Go;
	input [24:0]		 Speed_Set;

	output reg  		 Conv_Done;
	output reg  		 Conv;
	output reg         ad7606_cs_n_o;
	output reg         ad7606_rd_n_o;
	input  wire        ad7606_busy_i;
	input  wire [15:0] ad7606_db_i;
	output wire [2:0]  ad7606_os_o;
	output reg         ad7606_reset_o;

	output reg         ad7606_convst_o;
	output reg [7:0]   data_flag;
	output wire [15:0] data_mult_ch;	// 未使用，置0
	output reg [15:0]  data1;
	output wire [15:0] data2, data3, data4, data5, data6, data7, data8;	// 未使用

	assign ad7606_os_o = 0;		// 无过采样（1MSPS必须关闭）
	assign convst_o = ad7606_convst_o;
	assign data_mult_ch = 16'd0;	// 未使用
	assign data2 = 16'd0;
	assign data3 = 16'd0;
	assign data4 = 16'd0;
	assign data5 = 16'd0;
	assign data6 = 16'd0;
	assign data7 = 16'd0;
	assign data8 = 16'd0;

	reg [6:0]state;

	reg [1:0]ad7606_busy_r;
	always@(posedge Clk)
		ad7606_busy_r <= {ad7606_busy_r[0],ad7606_busy_i};

	// CH1数据有效标志（仅在State 6拉高）
	always@(posedge Clk or negedge Reset_n)
	if(!Reset_n)
		data_flag <= 0;
	else
		data_flag[0] <= state == 6;	// 仅CH1

	reg [24:0]cnt;
	always@(posedge Clk or negedge Reset_n)
	if(!Reset_n)
		cnt <= 0;
	else if(cnt >= Speed_Set)
		cnt <= 0;
	else
		cnt <= cnt + 1'b1;

	assign trig = cnt == Speed_Set;

always@(posedge Clk or negedge Reset_n)
	if(!Reset_n)begin
		state <= 0;
		ad7606_convst_o <= 1;
		Conv_Done <= 0;
		Conv <= 0;
		data1 <= 0;
		ad7606_rd_n_o <= 1;
		ad7606_reset_o <= 0;
	end
	else begin
		case(state)
			0:
				if(Go && trig)begin
					state <= state + 1'b1;
					ad7606_convst_o <= 0;
					ad7606_rd_n_o <= 1;
					ad7606_cs_n_o <= 1;
					Conv_Done <= 0;
					ad7606_reset_o <= 0;
				end
				else begin
					state <= state;
					ad7606_convst_o <= 1;
					ad7606_rd_n_o <= 1;
					ad7606_cs_n_o <= 1;
					ad7606_reset_o <= 0;
					Conv <= 1;
				end
			1: begin state <= state + 1'b1; ad7606_convst_o <= 1; end
			2: begin
				Conv <= 0;
				if(ad7606_busy_r==2'b10)begin
					state <= 4;
					ad7606_cs_n_o <= 0;
					ad7606_rd_n_o <= 0;
				end
				else
					state <= state;
			end
			3: state <= state + 1'b1;	// 死状态，保留兼容

			//========== CH1 读取（3拍）==========
			4: begin ad7606_rd_n_o <= 1; state <= state + 1'b1; end
			5: begin state <= state + 1'b1; end
			6: begin
				state <= 28;		// ★ 读完CH1后直接跳到收尾，跳过CH2~CH8
				ad7606_rd_n_o <= 0;
				data1 <= ad7606_db_i;
			end

			//====== CH2~CH8 状态已废弃，不可达 ======
			7:  begin ad7606_rd_n_o <= 1; state <= state + 1'b1; end
			8:  begin state <= state + 1'b1; end
			9:  begin state <= state + 1'b1; ad7606_rd_n_o <= 0; end
			10: begin ad7606_rd_n_o <= 1; state <= state + 1'b1; end
			11: begin state <= state + 1'b1; end
			12: begin state <= state + 1'b1; ad7606_rd_n_o <= 0; end
			13: begin ad7606_rd_n_o <= 1; state <= state + 1'b1; end
			14: begin state <= state + 1'b1; end
			15: begin state <= state + 1'b1; ad7606_rd_n_o <= 0; end
			16: begin ad7606_rd_n_o <= 1; state <= state + 1'b1; end
			17: begin state <= state + 1'b1; end
			18: begin state <= state + 1'b1; ad7606_rd_n_o <= 0; end
			19: begin ad7606_rd_n_o <= 1; state <= state + 1'b1; end
			20: begin state <= state + 1'b1; end
			21: begin state <= state + 1'b1; ad7606_rd_n_o <= 0; end
			22: begin ad7606_rd_n_o <= 1; state <= state + 1'b1; end
			23: begin state <= state + 1'b1; end
			24: begin state <= state + 1'b1; ad7606_rd_n_o <= 0; end
			25: begin ad7606_rd_n_o <= 1; state <= state + 1'b1; end
			26: begin state <= state + 1'b1; end
			27: begin state <= state + 1'b1; ad7606_reset_o <= 1; end

			//========== 收尾（9拍）==========
			28: begin state <= state + 1'b1; Conv_Done <= 1; end
			29: begin state <= state + 1'b1; Conv_Done <= 0; ad7606_cs_n_o <= 1'b1; end
			30: begin state <= state + 1'b1; end
			31: begin state <= state + 1'b1; end
			32: begin state <= state + 1'b1; end
			33: begin state <= state + 1'b1; ad7606_reset_o <= 0; end
			34: begin state <= state + 1'b1; end
			35: begin state <= state + 1'b1; end
			36: begin state <= 0; end
			default:
				begin
					state <= 0;
					ad7606_convst_o <= 1;
					Conv_Done <= 0;
					data1 <= 0;
					ad7606_rd_n_o <= 1;
					ad7606_reset_o <= 0;
				end
		endcase
	end

endmodule
