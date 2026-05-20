# generate_rom.py
# 生成 PT100 温度非线性校准的 Vivado COE 文件
# 支持 ADS128S102 (12-bit 单极性) 和 AD7606C (16-bit 双极性，仅正半轴)

# =============================================================================
# ADC 配置参数（根据需要修改）
# =============================================================================

# --- ADS128S102 (12-bit, 单极性 0~3.3V) ---
# ADC_BITS   = 12
# ADC_MODE   = "unipolar"
# V_FS       = 3.3      # 满量程电压 (V)

# --- AD7606C (16-bit, 双极性 +-5V，仅取正半轴) ---
ADC_BITS   = 16
ADC_MODE   = "bipolar"
V_FS       = 5.0       # 满量程电压 (V)，+-5V 量程时 V_FS=5.0

# =============================================================================
# 输出配置
# =============================================================================
OUTPUT_SCALE = 10000    # 温度放大倍数（定点格式：T * 10000）
FILENAME     = "pt100_exact_temp.coe"

# =============================================================================
# 公式推导（来自 PT100.md）
#
#   Step 3:  T = (1260000 * V_out) / (11000 - 231 * V_out)
#
#   ADC 到电压:
#     单极性: V_out = addr / 2^N * V_FS           (addr = 0 .. 4095)
#     双极性: V_out = addr / 2^(N-1) * V_FS        (addr = 0 .. 32767, 仅正半轴)
#
#   代入得:
#     T = (1260000 * V_FS * addr) / (11000 * max_code - 231 * V_FS * addr)
#
#   AD7606C 16-bit +-5V: max_code=32768
#     T = 6300000 * addr / (360448000 - 1155 * addr)
# =============================================================================

if ADC_MODE == "unipolar":
    NUM_ENTRIES = 1 << ADC_BITS             # 2^N (4096)
    max_code    = NUM_ENTRIES
else:
    NUM_ENTRIES = 1 << (ADC_BITS - 1)        # 2^(N-1) (32768), 仅正半轴
    max_code    = NUM_ENTRIES

NUM_A       = 1260000.0 * V_FS
DENOM_BASE  = 11000.0 * max_code
DENOM_COEFF = 231.0 * V_FS

# =============================================================================
# 生成 COE 文件
# =============================================================================
with open(FILENAME, "w") as f:
    f.write("memory_initialization_radix=10;\n")
    f.write("memory_initialization_vector=\n")

    for addr in range(NUM_ENTRIES):
        denominator = DENOM_BASE - DENOM_COEFF * addr

        if denominator == 0:
            T = 0.0
        else:
            T = (NUM_A * addr) / denominator

        T_scaled = int(round(T * OUTPUT_SCALE))

        if addr == NUM_ENTRIES - 1:
            f.write(f"{T_scaled};\n")
        else:
            f.write(f"{T_scaled},\n")

print(f"ADC: {ADC_BITS}-bit, {ADC_MODE}, V_FS={V_FS}V")
print(f"ROM entries: {NUM_ENTRIES}, output scale: x{OUTPUT_SCALE}")
print(f"Numerator:   T_num = {NUM_A} * addr")
print(f"Denominator: T_den = {DENOM_BASE} - {DENOM_COEFF} * addr")
print(f"Generated: {FILENAME}")
