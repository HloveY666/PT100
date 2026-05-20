# AD7606 PT100 温度采集系统 — 分析报告与改进方案

---

## 1. 背景与目标

### 1.1 现有项目对比

| 特性 | claude_3pt100 (参考基准) | claude_7606 (待改造) |
|------|--------------------------|----------------------|
| ADC 型号 | ADS128S102 | AD7606 |
| ADC 分辨率 | 12-bit | **16-bit** |
| ADC 接口 | SPI (4 线) | 并行 (16-bit 数据总线) |
| ADC 通道数 | 8 (只用 1 路) | 8 (只用 1 路) |
| 输入范围 | 0–3.3V (单端) | ±5V (差分/单端) |
| 平台 | XCZU3EG (Vivado) | Cyclone IV E (Quartus II) |
| 应用 | PT100 温度测量 | 电压采集 + 串口显示 |
| 输出方式 | 温度值 (×10000) 并行输出 | UART ASCII 文本 |
| 查表 ROM | 4096 × 32bit (16KB) | 无 |
| 均值滤波 | 64/128/256 点 | 无 |
| 温度校准 | offset + gain | 无 |

### 1.2 改造目标

将 AD7606 代码改造为与 claude_3pt100 相同的 PT100 温度采集框架，保留后者成熟的定时触发、均值滤波、ROM 查表、温度校准架构，仅替换 ADC 驱动层和 ROM 表内容。

---

## 2. 原有 AD7606 项目分析

### 2.1 文件结构

```
AD7606_UART_SEND/
├── AD7606_UART_SEND.qpf          # Quartus II 工程文件
├── AD7606_UART_SEND.qsf          # Quartus II 引脚/约束文件
├── output_files/
│   └── AD7606_UART_SEND.sof      # 编译生成的 SRAM 配置文件
└── rtl/
    ├── AD7606_UART_SEND.v        # 顶层模块
    ├── ad7606.v                  # AD7606 驱动模块 (FSM)
    ├── volt_cal.v                # 电压换算 + 二进制转 BCD
    ├── bcd.v                     # 16-bit 二进制 → 20-bit BCD
    ├── uart.v                    # UART 发送控制器 (组帧+调度)
    ├── uarttx.v                  # UART 发送物理层
    └── clkdiv.v                  # 时钟分频 (50MHz → 波特率时钟)
```

### 2.2 原系统架构

```
clk(50MHz) ──► ad7606 (FSM 并行读取 8 通道)
                    │
                    ▼ 16-bit × 8
              volt_cal (电压换算: ADC→mV→BCD)
                    │
                    ▼ BCD × 8 + 符号
               uart (组 ASCII 帧 + UART 发送)
                    │
                    ▼
               PC 串口显示
```

### 2.3 原有模块分析

#### ad7606.v — AD7606 驱动

- FSM 状态: IDLE → AD_CONV → Wait_1 → Wait_busy → READ_CH1~8 → READ_DONE → IDLE
- 上电复位: 计数器 0→65535，期间 ad_reset=1，之后释放
- IDLE 等待 20 周期 → 启动 CONVST
- CONVST 低脉冲 2 周期
- 等待 BUSY 下降沿
- 依次 8 通道并行读取 (cs=0, rd 脉冲 3 周期/通道)
- ad_os = 3'b000 (无过采样)
- **问题**: 没有 Conv_Go/Conv_Done 握手接口，外部无法控制转换时机

#### volt_cal.v — 电压换算

- 公式: `电压(mV) = ADC_code × 5000 / 32768`
- 处理有符号数，分离符号和幅度
- 8 路并行计算，每路实例化一个 BCD 模块
- **将在 PT100 方案中删除**，替换为 ROM 查表

#### bcd.v — 二进制转 BCD

- 16-bit 二进制 → 20-bit BCD (5 位十进制数)
- 查表 + BCD 加法校正算法，3 级流水线
- 输入端口 `hex` 声明为 `[16:0]` (17-bit)，实际仅使用 `[15:0]`
- **将在 PT100 方案中删除**

#### uart.v / uarttx.v / clkdiv.v — 串口发送

- 114 字节 ASCII 帧: `AD1:+X.XXXX V  AD2:+X.XXXX V  ...  \n\r`
- 波特率 ~9586 bps (50MHz / 326 / 16)
- 1 起始位 + 8 数据位 + 1 奇偶校验 + 1 停止位
- **问题**: `always @(clk)` 非标准写法，推断锁存器风险
- **将在 PT100 方案中全部删除**

---

## 3. 参考项目 claude_3pt100 架构分析

### 3.1 文件结构

```
claude_3pt100/
├── PT100.md                           # PT100 公式推导文档
├── coe/
│   ├── generate_rom.py                # ROM 表生成脚本
│   └── pt100_exact_temp.coe           # ROM 初始化文件 (4096×32bit)
├── project_1/
│   ├── project_1.xpr                  # Vivado 工程
│   └── project_1.srcs/
│       ├── sources_1/new/
│       │   ├── adc128s102.v           # ADS128S102 SPI 驱动
│       │   ├── top_pt100_adc_sampler_avg.v        # 不带校准的顶层
│       │   └── top_pt100_adc_sample_avg_offset.v  # 带校准的顶层
│       ├── constrs_1/new/
│       │   └── pt100.xdc              # 引脚 + 时钟约束
│       └── ip/
│           ├── blk_mem_gen_0/         # ROM IP (Block Memory Generator)
│           └── ila_0/                 # ILA 调试 IP
└── project_1.runs/                    # 综合/实现结果
```

### 3.2 目标架构 (需向此对齐)

```
sys_clk(100MHz diff) ──► IBUFDS ──► sys_clk (单端)
                                       │
                         ┌─────────────┼─────────────┐
                         │             │             │
                         ▼             ▼             ▼
                    定时器模块    ADC 驱动      ROM 查表
                   (timer_cnt)  (ad7606)    (blk_mem_gen)
                         │             │             │
                         │     Conv_Go/Conv_Done     │
                         │       握手接口             │
                         │             │             │
                         │             ▼             │
                         │      均值滤波 (64/128/256) │
                         │             │             │
                         │             ▼             │
                         │      valid_pt100_data     │
                         │        (12→16 bit)        │
                         │             │             │
                         │             └──────┬──────┘
                         │                    │
                         │                    ▼
                         │          温度校准 (offset/gain)
                         │                    │
                         │                    ▼
                         │         calib_temp_x10000
                         │            (输出端口)
                         │
                         └──── ILA 调试 ─────────────┘
```

### 3.3 PT100 核心公式

基于 PT100 电桥电路推导 (详见 `PT100.md`):

```
$$T = \frac{3780000 \cdot Data}{40960000 - 693 \cdot Data}$$
```

其中 `Data` 为 12-bit ADC 码值 (0–4095)，T 为温度值。ROM 表中存储 T×10000 定点值。

**电路结构回顾**:
- 电桥供电: 恒流源或分压
- 桥臂电阻: R1 = R2 = 2kΩ, R3 = 100Ω (固定), R4 = PT100 (100Ω @ 0°C)
- PT100 温度系数: α = 0.00385
- 差分放大器增益: ×20
- ADC 参考电压: 3.3V (ADS128S102)
- 输出电压范围: 0–2.5V (对应 0–300°C)

---

## 4. AD7606 替换 ADS128S102 的改进方案

### 4.1 核心改动概览

| 改动项 | 说明 | 优先级 |
|--------|------|--------|
| ① 重写 AD7606 驱动 | 按 ADS128S102 框架, 加入 Conv_Go/Conv_Done 握手 | **必须** |
| ② 删除 UART 相关代码 | uart.v, uarttx.v, clkdiv.v | **必须** |
| ③ 删除电压换算代码 | volt_cal.v, bcd.v | **必须** |
| ④ 新建顶层模块 | 仿照 top_pt100_adc_sample_avg_offset.v | **必须** |
| ⑤ 更新 ROM 表 | 16-bit 地址, 65536 深度, 新公式 | **必须** |
| ⑥ 更新 Python 脚本 | 16-bit 寻址, 新公式参数 | **必须** |
| ⑦ 更新 XDC 约束 | AD7606 并行接口时序和引脚 | **必须** |
| ⑧ 信号调理考虑 | 增益级以利用更多 ADC 量程 | **建议** |
| ⑨ 均值滤波位宽调整 | SUM_WIDTH = 16 + AVG_SHIFT | **配合** |

---

### 4.2 改动 ① — 重写 AD7606 驱动 (最核心)

**现有问题**:
- 原 `ad7606.v` 的 FSM 是自动循环的，没有外部触发机制
- 一次触发读取 8 个通道，但我们只需要 1 个
- 缺少 Conv_Go/Conv_Done 握手接口，无法融入定时 + 均值滤波框架

**改进方案**: 按照 `adc128s102.v` 的接口风格重写

```verilog
// 新 ad7606.v 接口
module ad7606 #(
    parameter CLOCK_FREQ = 100_000_000,   // 系统时钟
    parameter CONV_WAIT  = 5              // CONVST 后等 BUSY 的周期数
)(
    input  wire        Clk,
    input  wire        Reset_n,

    // 用户接口 (与 ADS128S102 驱动相同的握手协议)
    input  wire        Conv_Go,           // 启动转换 (单周期脉冲)
    output reg         Conv_Done,         // 转换完成
    output reg  [15:0] Data,              // 16-bit ADC 数据

    // AD7606 硬件接口
    output reg         ADC_CONVST,        // 转换启动 (低有效)
    input  wire        ADC_BUSY,          // 忙标志
    output reg         ADC_CS_N,          // 片选 (低有效)
    output reg         ADC_RD_N,          // 读信号 (低有效)
    input  wire [15:0] ADC_DB,            // 16-bit 并行数据总线
    output reg         ADC_RESET,         // 复位 (高有效)
    output wire [2:0]  ADC_OS             // 过采样选择
);
    assign ADC_OS = 3'b000;               // 无过采样

    // 上电复位计数器
    reg [15:0] por_cnt;
    // FSM 状态定义
    // ...
```

**FSM 设计 (单通道版)**:

```
IDLE ──(Conv_Go=1)──► AD_CONV ──(等2周期)──► WAIT_BUSY
  ▲                                              │
  │                                      (BUSY下降沿)
  │                                              │
  │                                              ▼
  │                                         READ_DATA
  │                                              │
  │                                   (cs=0, rd脉冲, 锁存数据)
  │                                              │
  └────────── READ_DONE ◀───────────────────────-┘
               Conv_Done=1
```

**关键时序参数** (100MHz 时钟, 10ns 周期):

| 阶段 | 周期数 | 时间 | AD7606 手册要求 |
|------|--------|------|-----------------|
| CONVST 低脉冲 | 3 | 30 ns | ≥ 25 ns |
| BUSY 等待 | ~40 | ~400 ns | 取决于采样率 |
| CS↓ → RD↓ | 1 | 10 ns | ≥ 0 ns |
| RD 低脉冲 | 3 | 30 ns | ≥ 25 ns |
| RD↑ → 数据锁存 | 2 | 20 ns | ≥ 5 ns (t_5) |
| 一次完整转换 | ~50 | ~500 ns | — |

**参考代码框架 (简化版)**:

```verilog
module ad7606 #(
    parameter CLOCK_FREQ  = 100_000_000,
    parameter POR_CYCLES  = 65535   // 上电复位周期
)(
    input  wire        Clk,
    input  wire        Reset_n,
    input  wire        Conv_Go,
    output reg         Conv_Done,
    output reg  [15:0] Data,
    output reg         ADC_CONVST,
    input  wire        ADC_BUSY,
    output reg         ADC_CS_N,
    output reg         ADC_RD_N,
    input  wire [15:0] ADC_DB,
    output reg         ADC_RESET,
    output wire [2:0]  ADC_OS
);
    assign ADC_OS = 3'b000;

    localparam IDLE      = 3'd0;
    localparam AD_CONV   = 3'd1;
    localparam WAIT_BUSY = 3'd2;
    localparam READ_DATA = 3'd3;
    localparam READ_DONE = 3'd4;

    reg [15:0] por_cnt;
    reg [2:0]  state, next_state;
    reg [7:0]  timer;

    // 上电复位
    always @(posedge Clk or negedge Reset_n) begin
        if (!Reset_n) begin
            por_cnt   <= 0;
            ADC_RESET <= 1'b1;
        end else if (por_cnt < POR_CYCLES) begin
            por_cnt   <= por_cnt + 1'b1;
            ADC_RESET <= 1'b1;
        end else begin
            ADC_RESET <= 1'b0;
        end
    end

    wire por_done = (por_cnt >= POR_CYCLES);

    // FSM
    always @(posedge Clk or negedge Reset_n) begin
        if (!Reset_n) begin
            state      <= IDLE;
            timer      <= 0;
            Conv_Done  <= 0;
            Data       <= 0;
            ADC_CONVST <= 1'b1;
            ADC_CS_N   <= 1'b1;
            ADC_RD_N   <= 1'b1;
        end else if (por_done) begin
            Conv_Done <= 0;
            case (state)
                IDLE: begin
                    ADC_CONVST <= 1'b1;
                    ADC_CS_N   <= 1'b1;
                    ADC_RD_N   <= 1'b1;
                    if (Conv_Go) begin
                        state      <= AD_CONV;
                        timer      <= 0;
                        ADC_CONVST <= 1'b0;
                    end
                end
                AD_CONV: begin
                    if (timer == 2) begin
                        ADC_CONVST <= 1'b1;
                        state      <= WAIT_BUSY;
                        timer      <= 0;
                    end else begin
                        timer <= timer + 1'b1;
                    end
                end
                WAIT_BUSY: begin
                    if (!ADC_BUSY) begin
                        state    <= READ_DATA;
                        ADC_CS_N <= 1'b0;
                        timer    <= 0;
                    end
                end
                READ_DATA: begin
                    if (timer == 0) begin
                        ADC_RD_N <= 1'b0;
                        timer    <= 1;
                    end else if (timer == 3) begin
                        ADC_RD_N <= 1'b1;
                        Data     <= ADC_DB;
                        timer    <= 0;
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
```

---

### 4.3 改动 ②③ — 删除不需要的模块

以下模块**全部删除**，不在 PT100 温度采集系统中使用:

| 模块 | 原因 |
|------|------|
| `uart.v` | PT100 系统通过并行端口输出温度值，不需要串口 |
| `uarttx.v` | 同上 |
| `clkdiv.v` | 不再需要波特率时钟 |
| `volt_cal.v` | 电压→温度转换改用 ROM 查表 |
| `bcd.v` | 不再需要 BCD 转换 |

保留的模块:
- `ad7606.v` — 需要重写 (见 4.2)
- `AD7606_UART_SEND.v` — 需要替换为新的顶层模块 (见 4.4)

---

### 4.4 改动 ④ — 新建顶层模块

仿照 `top_pt100_adc_sample_avg_offset.v` 结构，新建 `top_pt100_ad7606.v`:

```verilog
module top_pt100_ad7606 #(
    // 定时器: 100MHz / 100_000 = 1kHz 采样率
    parameter TIMER_MAX   = 32'd100_000,
    // 均值滤波点数: 6=64点, 7=128点, 8=256点
    parameter AVG_SHIFT   = 8,
    // 温度校准参数 (×10000 定点格式)
    parameter signed [31:0] CAL_OFFSET_X10000 = -32'sd7000,
    parameter        [31:0] CAL_GAIN_X10000   =  32'd10000
)(
    // 时钟和复位
    input  wire        sys_clk,         // 100MHz (或其他频率, 修改 TIMER_MAX 适配)
    input  wire        sys_rst_n,       // 低有效复位

    // AD7606 硬件接口
    output wire        adc_convst,
    input  wire        adc_busy,
    output wire        adc_cs_n,
    output wire        adc_rd_n,
    input  wire [15:0] adc_db,
    output wire        adc_reset,
    output wire [2:0]  adc_os,

    // 温度输出 (×10000, 供外部系统读取)
    output wire [31:0] calib_temp_x10000,
    output wire        temp_valid         // 温度值更新脉冲
);

    // ── 内部信号 ──
    reg  [31:0] timer_cnt;
    reg         adc_conv_go;
    wire        adc_conv_done;
    wire [15:0] adc_data;

    // 均值滤波
    localparam SUM_WIDTH = 16 + AVG_SHIFT;
    reg  [SUM_WIDTH-1:0] avg_sum;
    reg  [AVG_SHIFT-1:0] avg_cnt;
    wire [SUM_WIDTH-1:0] avg_sum_with_new;
    wire [SUM_WIDTH-1:0] avg_sum_rounded;
    wire [15:0]          avg_data_next;

    reg  [15:0] valid_pt100_data;
    reg         avg_update_pulse;

    // ROM 输出: 温度值 ×10000
    wire [31:0] exact_temp_x10000;

    assign avg_sum_with_new = avg_sum + {{(SUM_WIDTH-16){1'b0}}, adc_data};
    assign avg_sum_rounded  = avg_sum_with_new
                             + {{(SUM_WIDTH-AVG_SHIFT){1'b0}}, 1'b1, {(AVG_SHIFT-1){1'b0}}};
    assign avg_data_next    = avg_sum_rounded >> AVG_SHIFT;

    // ── 温度校准 (与 claude_3pt100 相同) ──
    wire signed [63:0] calib_intermediate;
    assign calib_intermediate = $signed({1'b0, exact_temp_x10000})
                              * $signed({1'b0, CAL_GAIN_X10000});
    assign calib_temp_x10000 = calib_intermediate / 32'sd10000 + CAL_OFFSET_X10000;
    assign temp_valid = avg_update_pulse;

    // ── 定时触发: TIMER_MAX 周期一次 ──
    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            timer_cnt   <= 0;
            adc_conv_go <= 0;
        end else begin
            if (timer_cnt >= (TIMER_MAX - 1)) begin
                timer_cnt   <= 0;
                adc_conv_go <= 1'b1;
            end else begin
                timer_cnt   <= timer_cnt + 1'b1;
                adc_conv_go <= 1'b0;
            end
        end
    end

    // ── AD7606 驱动 (新接口) ──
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

    // ── 均值滤波 (与 claude_3pt100 相同) ──
    always @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            avg_sum          <= 0;
            avg_cnt          <= 0;
            valid_pt100_data <= 0;
            avg_update_pulse <= 0;
        end else begin
            avg_update_pulse <= 0;
            if (adc_conv_done) begin
                if (avg_cnt == {AVG_SHIFT{1'b1}}) begin
                    valid_pt100_data <= avg_data_next;
                    avg_sum          <= 0;
                    avg_cnt          <= 0;
                    avg_update_pulse <= 1'b1;
                end else begin
                    avg_sum <= avg_sum_with_new;
                    avg_cnt <= avg_cnt + 1'b1;
                end
            end
        end
    end

    // ── ILA 调试 ──
    ila_0 u_ila (
        .clk    (sys_clk),
        .probe0 (avg_update_pulse),
        .probe1 (valid_pt100_data),
        .probe2 (exact_temp_x10000),
        .probe3 (calib_temp_x10000)
    );

    // ── PT100 温度查表 ROM (16-bit 地址) ──
    blk_mem_gen_0 u_pt100_rom (
        .clka   (sys_clk),
        .ena    (1'b1),
        .addra  (valid_pt100_data),
        .douta  (exact_temp_x10000)
    );

endmodule
```

---

### 4.5 改动 ⑤ — ROM 表更新 (最重要的数学改动)

#### 4.5.1 公式重新推导

**PT100 电桥输出公式** (与电路相关，与 ADC 无关):

```
$$T = \frac{1260000 \cdot V_{out}}{11000 - 231 \cdot V_{out}}$$
```

**ADS128S102**: Vout = 3.3 × Data_12 / 4096, 代入得:

```
$$T_{12bit} = \frac{3780000 \cdot Data}{40960000 - 693 \cdot Data}$$
```

**AD7606 (±5V 范围)**: Vout = 5.0 × Data_16 / 32768, 代入得:

```
$$T_{16bit} = \frac{6300000 \cdot Data}{360448000 - 1155 \cdot Data}$$
```

其中 Data 为 AD7606 的 **无符号幅度值** (0–32767)。

#### 4.5.2 验证计算

以 Vout = 0.25V 为例:

| ADC | 码值 | T 计算 | 结果 |
|-----|------|--------|------|
| ADS128S102 | 0.25/3.3×4096 ≈ 310 | 3780000×310/(40960000-693×310) | 28.76°C |
| AD7606 | 0.25/5.0×32768 ≈ 1638 | 6300000×1638/(360448000-1155×1638) | 28.78°C |

两者一致 (微差来自码值取整)。

#### 4.5.3 ROM 规模

| ADC | 地址位宽 | 深度 | 数据位宽 | ROM 大小 |
|-----|---------|------|---------|----------|
| ADS128S102 | 12-bit | 4,096 | 32-bit | 16 KB |
| AD7606 | 16-bit | 65,536 | 32-bit | 256 KB |

**256 KB = 32 KB 实际** (每地址 4 字节)。XCZU3EG 有大量 Block RAM (约 4.5Mb = 576KB)，256Kb = 256Kb = 32KB 完全可行。使用 8 个 BRAM36 即可实现。

**ROM 配置 (Vivado Block Memory Generator)**:
- Memory Type: Single Port ROM
- Port A Width: 32
- Port A Depth: 65536
- Enable: Always Enabled
- 加载 .coe 文件初始化

#### 4.5.4 对负 ADC 码值的处理

AD7606 ±5V 范围下，PT100 电桥输出电压始终 ≥ 0 (正常温度范围)，因此负码值不应出现。但为鲁棒性，对 `rom_addr` 做保护:

```verilog
// 如果 ADC 输出为负 (MSB=1, 即两补码), 钳位到 0
wire [15:0] rom_addr = adc_data[15] ? 16'd0 : adc_data;
```

或在 Python 脚本中，对超出合理范围的地址输出错误值:

```python
if data < 0 or data > 65535:
    T_scaled = 0xDEAD  # 错误标记
```

#### 4.5.5 动态范围考虑

AD7606 ±5V 量程下，PT100 电桥输出约 0–2.5V (0–300°C)，仅用到的 ADC 码值范围为 **0–16384** (满量程的 25%)。

**改进建议**: 在电桥差分放大器与 AD7606 之间增加 **×2 增益级**:
- 将 0–2.5V 放大到 0–5V
- 充分利用 AD7606 的 ±5V 量程
- 等效分辨率从 14-bit 提升到接近 16-bit
- 1 LSB ≈ 0.005°C (全量程下约 0.02°C)

**如果无增益级**: 有效码值 0–16384，1 LSB 的电压分辨率为 10V/65536 = 0.153mV，温度分辨率约 0.018°C。对于大多数 PT100 应用，这已足够。

---

### 4.6 改动 ⑥ — 更新 Python ROM 生成脚本

```python
# generate_rom_16bit.py
# 生成 AD7606 (16-bit) 的 PT100 温度非线性校准 COE 文件
#
# 公式: T = 6300000 * Data / (360448000 - 1155 * Data)
# 输出: T × 10000 (定点整数)

filename = "pt100_exact_temp_16bit.coe"
MAX_ADDR = 65536  # 2^16

with open(filename, "w") as f:
    f.write("memory_initialization_radix=10;\n")
    f.write("memory_initialization_vector=\n")

    for data in range(MAX_ADDR):
        # 对于 PT100 电桥，ADC 数据应为正值 (0 到 +32767)
        # 负值或无意义的大值，输出 0
        if data > 32767:
            T_scaled = 0
        else:
            denominator = 360448000 - 1155 * data
            if denominator <= 0:
                T_scaled = 0x7FFFFFFF  # 饱和到最大值 (表示超量程)
            else:
                T = (6300000.0 * data) / denominator
                T_scaled = int(round(T * 10000))

        if data == MAX_ADDR - 1:
            f.write(f"{T_scaled};\n")
        else:
            f.write(f"{T_scaled},\n")

print(f"成功生成 {filename}")
print(f"共 {MAX_ADDR} 个数据点")
print(f"内存占用: {MAX_ADDR * 32 / 8 / 1024:.0f} KB")
print(f"有效数据范围: 0 ~ 32767 (对应 0V ~ +5V)")
print(f"对应温度范围: 约 -200°C ~ +850°C")
```

**与原始 12-bit 脚本的区别**:

| 参数 | 12-bit (旧) | 16-bit (新) |
|------|------------|------------|
| 数据点数 | 4096 | 65536 |
| 公式分子系数 | 3780000 | 6300000 |
| 公式分母常数 | 40960000 | 360448000 |
| 公式分母系数 | 693 | 1155 |
| COE 文件名 | pt100_exact_temp.coe | pt100_exact_temp_16bit.coe |

---

### 4.7 改动 ⑦ — XDC 约束文件

新建 `pt100_ad7606.xdc`:

```tcl
# =========================================================================
# 时钟约束 (根据实际晶振频率修改)
# =========================================================================
create_clock -period 10.000 -name sys_clk [get_ports sys_clk]   # 100MHz
# 如果使用 50MHz:
# create_clock -period 20.000 -name sys_clk [get_ports sys_clk]

# =========================================================================
# AD7606 并行数据总线 (输入)
# AD7606 DB[15:0] → FPGA 输入, 3.3V LVCMOS
# 必须分配到 HR Bank (HR bank 支持 3.3V)
# =========================================================================
set_property IOSTANDARD LVCMOS33 [get_ports {adc_db[*]}]
set_property IOSTANDARD LVCMOS33 [get_ports adc_busy]

# =========================================================================
# AD7606 控制信号 (输出)
# =========================================================================
set_property IOSTANDARD LVCMOS33 [get_ports adc_convst]
set_property IOSTANDARD LVCMOS33 [get_ports adc_cs_n]
set_property IOSTANDARD LVCMOS33 [get_ports adc_rd_n]
set_property IOSTANDARD LVCMOS33 [get_ports adc_reset]
set_property IOSTANDARD LVCMOS33 [get_ports {adc_os[*]}]

# =========================================================================
# 复位信号
# =========================================================================
set_property IOSTANDARD LVCMOS33 [get_ports sys_rst_n]

# =========================================================================
# 引脚位置 (示例 — 根据实际硬件原理图修改! )
# =========================================================================
# set_property PACKAGE_PIN XX [get_ports sys_clk]
# set_property PACKAGE_PIN XX [get_ports sys_rst_n]
# set_property PACKAGE_PIN XX [get_ports {adc_db[0]}]
# ...

# =========================================================================
# 时序例外
# =========================================================================
# ADC 数据总线、BUSY 为异步输入，设置 false path 避免不合理时序约束
set_false_path -to [get_ports {adc_db[*] adc_busy}]

# =========================================================================
# 输出延迟约束 (AD7606 时序)
# AD7606 控制信号需满足建立/保持时间
# =========================================================================
# 各信号输出延迟 (根据实际 PCB 走线调整)
# set_output_delay -clock sys_clk -max 5.0 [get_ports {adc_convst adc_cs_n adc_rd_n adc_reset}]
# set_output_delay -clock sys_clk -min 1.0 [get_ports {adc_convst adc_cs_n adc_rd_n adc_reset}]
```

---

### 4.8 改动 ⑧ — 信号调理建议 (可选)

当前 AD7606 配置为 ±5V 范围，PT100 电桥输出约 0–2.5V。可选改进:

**方案 A: 增加增益级 (推荐)**
```
电桥输出 (0~2.5V) → ×2 放大器 → (0~5V) → AD7606 (±5V)
有效码值: 0 ~ 32767, 利用满量程
```

**方案 B: 不做改动 (简单)**
```
电桥输出 (0~2.5V) → AD7606 (±5V)
有效码值: 0 ~ 16384, 仅用 25% 量程
仍比 12-bit ADC 精度高 (14-bit 有效 vs 12-bit)
```

**方案 C: 配置 AD7606 为 ±2.5V 范围**
```
通过 RANGE 引脚将 AD7606 设为 ±2.5V 范围
电桥输出 (0~2.5V) 几乎用满正半量程
公式需重新推导 (将 Vref=2.5V 代入)
```

---

### 4.9 改动 ⑨ — 均值滤波位宽调整

原 12-bit 系统: `SUM_WIDTH = 12 + AVG_SHIFT`
新 16-bit 系统: `SUM_WIDTH = 16 + AVG_SHIFT`

| AVG_SHIFT | 点数 | SUM_WIDTH (12-bit) | SUM_WIDTH (16-bit) |
|-----------|------|--------------------|--------------------|
| 6 | 64 | 18 | 22 |
| 7 | 128 | 19 | 23 |
| 8 | 256 | 20 | 24 |

XCZU3EG 逻辑资源充足，位宽增加无影响。

---

## 5. 完整实施步骤

### 5.1 第一步: 整理文件

```
PT100_AD7606/
├── rtl/
│   ├── top_pt100_ad7606.v          # 新建顶层
│   ├── ad7606.v                    # 重写 (Conv_Go/Conv_Done 接口)
│   └── (删除 uart.v, uarttx.v, clkdiv.v, volt_cal.v, bcd.v)
├── coe/
│   ├── generate_rom_16bit.py       # 更新 Python 脚本
│   └── pt100_exact_temp_16bit.coe  # 生成的 ROM 文件
├── constrs/
│   └── pt100_ad7606.xdc            # 新约束文件
└── project_1/
    └── project_1.xpr               # Vivado 工程
```

### 5.2 第二步: 生成 ROM 表

```bash
cd coe/
python generate_rom_16bit.py
# 输出: pt100_exact_temp_16bit.coe (65536 行, ~2.5 MB 文件)
```

### 5.3 第三步: 创建 Vivado 工程

1. 创建 RTL Project, 选择 xczu3eg-sfvc784-1-i
2. 添加源文件: `ad7606.v`, `top_pt100_ad7606.v`
3. 添加约束文件: `pt100_ad7606.xdc`
4. 创建 Block Memory Generator IP:
   - Name: `blk_mem_gen_0`
   - Interface Type: Native
   - Memory Type: Single Port ROM
   - Port A Width: 32, Depth: 65536
   - Enable Port Type: Always Enabled
   - Memory Initialization: 加载 `pt100_exact_temp_16bit.coe`
5. 创建 ILA IP (可选):
   - Probe 数量: 4
   - Probe0 宽度: 1 (avg_update_pulse)
   - Probe1 宽度: 16 (valid_pt100_data)
   - Probe2 宽度: 32 (exact_temp_x10000)
   - Probe3 宽度: 32 (calib_temp_x10000)

### 5.4 第四步: 综合、实现、生成比特流

```
Run Synthesis → Run Implementation → Generate Bitstream
```

### 5.5 第五步: 上板调试

1. **验证 AD7606 复位**: ILA 观察 `adc_reset` 在 POR_CNT 后释放
2. **验证转换时序**: ILA 抓取 `adc_convst`, `adc_busy`, `adc_cs_n`, `adc_rd_n`, `adc_db`
3. **验证均值滤波**: 观察 `valid_pt100_data` 是否每个均值周期更新
4. **验证 ROM 查表**: 观察 `exact_temp_x10000` 输出值与预期是否一致
5. **验证温度精度**: 用标准电阻箱或已知温度源对比 `calib_temp_x10000` 输出

---

## 6. 信号调理与硬件配合

### 6.1 AD7606 配置

| 引脚 | 连接 | 说明 |
|------|------|------|
| RANGE | GND (或 VCC) | GND = ±5V; VCC = ±10V (推荐 GND 以匹配信号范围) |
| OS[2:0] | GND/GND/GND | 000 = 无过采样, 最大 200kSPS |
| CONVST A/B | 短接在一起 | 8 通道同步采样 |
| STBY | VCC | 正常工作模式 |
| REF SELECT | VCC (或 GND) | VCC = 外部参考; GND = 内部参考 (2.5V) |

### 6.2 电桥电路参数 (参考 claude_3pt100)

```
             VCC (3.3V or 5V)
              │
       ┌──────┴──────┐
       │             │
      2kΩ           2kΩ
       │             │
       ├── V- ──┐    ├── V+ ──┐
       │        │    │        │
     100Ω       │   PT100     │
       │        │    │        │
      GND       └────┼────────┘
                     │
              差分放大器 (Gain=20)
                     │
                     ▼
               Vout = 20×(V+ - V-)
                     │
                     ▼
               AD7606 输入
```

### 6.3 增益级设计 (可选)

```python
# 如果不加增益级，直接使用原电桥电路:
# Vout_max ≈ 2.5V (300°C)  → ADC code ≈ 16384 (仅用 25%)
# Vout_min ≈ 0V   (0°C)    → ADC code ≈ 0

# 建议增加同相放大器，增益 = 2:
# 运放: OPA2376 或同等精密运放
# Rf/Rg = 1 (增益 = 1 + Rf/Rg = 2)
# 输出: 0–5V → ADC code 0~32767 (用满正半量程)
```

---

## 7. 参考项目对比总结

### 7.1 12-bit → 16-bit 精度提升

| 参数 | ADS128S102 (12-bit) | AD7606 (16-bit) |
|------|---------------------|-----------------|
| 量化级数 | 4096 | 65536 (理论), 32768 (单极性) |
| 电压分辨率 (3.3V ref / ±5V range) | 0.806 mV/LSB | 0.153 mV/LSB |
| 温度分辨率 (电桥增益=20, 0.385Ω/°C) | ~0.08°C/LSB | ~0.015°C/LSB |
| **有效分辨率** (仅用正电压) | 12-bit | 15-bit (32768 级) |
| 噪声等效温度 (典型) | ~0.1°C RMS | ~0.02°C RMS |

### 7.2 最终模块对比

```
claude_3pt100 (ADS128S102)          claude_7606 改造后 (AD7606)
─────────────────────────           ─────────────────────────
top_pt100_adc_sample_avg_offset     top_pt100_ad7606
  ├── adc128s102 (SPI 驱动)    →     ├── ad7606 (并行驱动)
  ├── blk_mem_gen (4096×32)    →     ├── blk_mem_gen (65536×32)
  ├── 均值滤波 (12+AVG_SHIFT)   →     ├── 均值滤波 (16+AVG_SHIFT)
  ├── 温度校准 (offset+gain)         ├── 温度校准 (相同)
  └── ILA 调试                       └── ILA 调试
```

---

## 8. 附录

### 8.1 AD7606 并行读取时序图

```
CONVST:   ‾‾‾‾\________/‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾
                 ◀ 30ns ▶

BUSY:     ‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾\___________
                              (转换中 ~4μs)

CS:       ‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾\_________________/‾‾‾‾

RD:       ‾‾‾‾‾‾‾‾‾‾‾‾‾‾\_/‾\_/‾\_/‾‾‾‾‾‾‾‾
                           ◀30ns▶ (每读脉冲)

DB[15:0]: ===================<CH1>==============
                                   (16-bit 数据锁存于 RD↑)
```

### 8.2 关键 AD7606 手册时序参数

| 参数 | 符号 | 最小值 | 典型值 | 单位 |
|------|------|--------|--------|------|
| CONVST 低脉冲宽度 | t_1 | 25 | — | ns |
| CONVST↑ → BUSY↑ | t_2 | — | 40 | ns |
| BUSY↓ → CS↓ (建立) | t_3 | 0 | — | ns |
| CS↓ → RD↓ (建立) | t_4 | 0 | — | ns |
| RD 低脉冲宽度 | t_5 | 25 | — | ns |
| RD↑ → 数据有效 | t_6 | — | 15 | ns |
| RD↑ → RD↓ (间隔) | t_7 | 25 | — | ns |
| CS↑ → 总线高阻 | t_8 | — | 30 | ns |

### 8.3 原项目代码问题 (供参考)

| # | 问题 | 位置 | 影响 |
|---|------|------|------|
| 1 | `always @(clk)` 锁存器风格 | uart.v:36 | Vivado 综合警告, 功能可能异常 |
| 2 | `rst_n` 硬编码为 1 | AD7606_UART_SEND.v:64 | 无外部复位 |
| 3 | `bcd.v` hex 端口 [16:0] 未完全连接 | bcd.v:7 | 综合警告 |
| 4 | UART 缓冲区阻塞赋值 + 组合敏感列表 | uart.v:36-161 | 行为不确定 |
| 5 | 无 Conv_Go/Conv_Done 握手 | ad7606.v | 无法融入定时触发框架 |

**注**: 由于改造方案将 UART 相关全部删除并重写 AD7606 驱动, 以上问题 1-5 均不会带入新设计。
