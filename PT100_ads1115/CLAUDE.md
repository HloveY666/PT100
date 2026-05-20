# ADS1115 + PT100 温度采集系统

## 硬件

- **板卡**: 正点原子 启明星 ZYNQ7020 (XC7Z020CLG400)
- **ADC 模块**: 凌智电子 ADS1115 模块 V1.0 (I2C, 16-bit, 4通道)
- **前端电路**: PT100 电桥测温电路 → ADS1115 AIN0 (单端, 通道0)

### 接线

| ADS1115 模块 | 开发板 |
|---|---|
| VCC (5V) | 5V 排针 |
| GND | GND 排针 |
| SCL | N17 (PL I/O, 可改) |
| SDA | P18 (PL I/O, 可改) |
| ADDR | GND → I2C 地址 0x48 |

- 模块自带 3.3V I2C 上拉电阻，无需外加
- PL 端所有 I/O 均为 LVCMOS33

## 系统架构

```
sys_clk(50MHz) → 分频(500kHz) → ads1115_drive (I2C)
                                     ↓
             samp_sig_o + ad_ch1_o[15:0] (500kHz域)
                                     ↓
              CDC: 2级同步 → sys_clk域
                                     ↓
              256点均值滤波 (AVG_SHIFT=8)
                                     ↓
             ROM查表: 32768×32bit (addr = avg_data[14:0])
                                     ↓
             温度校准: T_cal = T_raw × GAIN/10000 + OFFSET
                                     ↓
             ILA 观察 (6探针)
```

## 文件结构

```
D:/ads1115/
├── ads1115_drive.v                           # I2C 驱动 (I2C状态机, 16bit ADC)
├── ads1115_top.v                             # 原简易顶层 (已被替代)
├── top_pt100_ads1115_avg_offset.v            # ★ 当前顶层: 驱动+滤波+ROM+校准
├── ads1115_rom/
│   ├── generate_rom_ads1115.py               # ROM表生成脚本
│   └── pt100_exact_temp_ads1115.coe          # 温度查找表 (32768×32bit)
├── adc128s102/                               # ADC128S102方案 (参考设计)
│   ├── adc128s102.v
│   ├── top_pt100_adc_sample_avg_offset.v
│   ├── PT100.md                              # 温度公式推导
│   └── coe/
│       ├── generate_rom.py
│       └── pt100_exact_temp.coe
├── project_1/                                # Vivado 工程
│   └── project_1.srcs/
│       ├── sources_1/                        # 源文件
│       │   ├── ip/blk_mem_gen_0/             # ROM IP (32768×32bit)
│       │   └── ip/ila_0/                     # ILA IP (6探针)
│       └── constrs_1/
│           └── top_pt100_ads1115.xdc         # 引脚约束
└── CLAUDE.md                                 # 本文件
```

## 关键参数

### ADS1115 配置 (top_pt100_ads1115_avg_offset.v)
- SLAVE_ADDR = 7'h48 (ADDR→GND)
- DATA_RATE = 860SPS
- FSR_GAIN = ±6.144V
- 单通道模式 + 单端输入 (CH_MOD_SEL=0, DIF_SIG_SEL=1)

### 温度公式
```
Vout = Data / 32768 × 6.144
T    = (3780000 × Data) / (40960000 - 693 × Data)
```
温度值统一使用 ×10000 定点格式 (如 22.88°C → 228800)

### 引脚约束 (XDC)
| 端口 | 引脚 | 电平 |
|------|------|------|
| sys_clk | U18 | LVCMOS33 |
| sys_rst_n | N16 | LVCMOS33 |
| i2c_scl | N17 | LVCMOS33 |
| i2c_sda | P18 | LVCMOS33 |

## Vivado IP 配置

- **blk_mem_gen_0**: 单端口 ROM, 32bit×32768, 加载 pt100_exact_temp_ads1115.coe
- **ila_0**: 6探针, probe0(1b)/probe1(16b)/probe2(1b)/probe3(16b)/probe4(32b)/probe5(32b)

## ILA 调试

- 正常触发: probe2 (avg_update_pulse) 上升沿, 每320ms捕获一次
- 无源触发: 全部 Don't Care, Run Trigger Immediate
- probe3 对比理论值: Data=1061 → 22.88°C (228800)
